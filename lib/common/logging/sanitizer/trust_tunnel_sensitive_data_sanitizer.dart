import 'dart:collection';

import 'package:trusttunnel/common/logging/enum/logging_security_type.dart';
import 'package:trusttunnel/common/logging/model/dns_diagnostics.dart';
import 'package:trusttunnel/common/logging/sanitizer/text_scanner/sensitive_value_scanner.dart';

/// Sanitizes log payloads and free-form text before they are written or exported.
class TrustTunnelSensitiveDataSanitizer {
  static const mask = '*****';
  static const _emptyState = 'empty';
  static const _filledState = 'filled';

  /// Rules that are masked in all logging modes.
  static const Set<String> _alwaysMaskedKeys = {
    'password',
    'clientRandomAuthKey',
    'client_random_auth_key',
    'pass',
    'subscription',
    'subscriptionUrl',
    'subscription_url',
    'deepLink',
    'deeplink',
    'configurationLink',
    'configuration_link',
    'addServerLink',
    'add_server_link',
    'clientRandom',
    'client_random',
    'tlsPrefix',
    'tls_prefix',
    'certificate',
    'pem',
  };

  /// Rules that are additionally masked in stripped logging mode.
  static const Set<String> _strippedMaskedKeys = {
    'address',
    'serverAddress',
    'server_address',
    'ipAddress',
    'ip_address',
    'hostName',
    'hostname',
    'domain',
    'certificateDomain',
    'certificate_domain',
    'customSni',
    'custom_sni',
    'username',
    'userName',
    'login',
    'bypassRules',
    'bypass_rules',
    'vpnRules',
    'vpn_rules',
    'queryLog',
    'query_log',
    'source',
    'destination',
  };

  /// Rules whose values are reduced to an empty/filled placeholder in stripped logging mode.
  static const Set<String> _strippedPresenceKeys = {
    'excludedRoutes',
    'excluded_routes',
    'initialExcludedRoutes',
    'initial_excluded_routes',
  };

  /// Covers model, transfer and native configuration spellings in both modes.
  static const Set<String> _dnsStateKeys = {
    'dnsServers',
    'dns_servers',
    'dnsUpStreams',
    'dnsServer',
    'dnsUpstream',
  };

  static final _alwaysMatcher = _SensitiveKeyMatcher(_alwaysMaskedKeys);
  static final _strippedMatcher = _SensitiveKeyMatcher(_strippedMaskedKeys);
  static final _presenceMatcher = _SensitiveKeyMatcher(_strippedPresenceKeys);
  static final _dnsMatcher = _SensitiveKeyMatcher(_dnsStateKeys);
  static final _pem = RegExp(r'-----BEGIN [^-]+-----[\s\S]*?(?:-----END [^-]+-----|$)', caseSensitive: false);

  // Bare resolver URLs also occur in plugin errors without a field name.
  static final _links = RegExp(r'(?:tt|trusttunnel|https?|tls|quic|h3|sdns)://\S+', caseSensitive: false);
  static final _unquotedDnsList = RegExp(r'\[[ \t]*[^\s"\]]');
  static final _lineBreak = RegExp(r'[\r\n]');

  const TrustTunnelSensitiveDataSanitizer();

  /// Sanitizes structured log data while preserving maps and lists for encoding.
  T? sanitizePayload<T extends Object>(T? value, LoggingSecurityType securityType) =>
      _sanitizePayload(value, securityType, _keyMatchersFor(securityType), HashSet<Object>.identity());

  /// Sanitizes text fragments by masking sensitive key-values and link patterns.
  String _sanitizeText(String value, LoggingSecurityType securityType) {
    final dnsSafe = _sanitizeKeyValues(
      value.replaceAll(_pem, mask),
      _dnsMatcher,
      replacement: _textDnsStatePlaceholder,
    );
    final alwaysSanitized = _sanitizeKeyValues(
      dnsSafe,
      _alwaysMatcher,
    ).replaceAll(_links, mask);
    if (securityType == LoggingSecurityType.full) return alwaysSanitized;

    final presenceSanitized = _sanitizeKeyValues(
      alwaysSanitized,
      _presenceMatcher,
      replacement: _textPresencePlaceholder,
    );
    return _sanitizeKeyValues(presenceSanitized, _strippedMatcher);
  }

  T? _sanitizePayload<T extends Object>(
    T? value,
    LoggingSecurityType securityType,
    List<_SensitiveKeyMatcher> keyMatchers,
    Set<Object> visited,
  ) => (switch (value) {
    null || num() || bool() || DateTime() => value,
    String() => _sanitizeText(value, securityType),
    Uri() => _sanitizeText(value.toString(), securityType),
    Object() => _sanitizeTrackedPayload(
      value,
      securityType,
      keyMatchers,
      visited,
    ),
  }) as T?;

  Object? _sanitizeTrackedPayload(
    Object value,
    LoggingSecurityType securityType,
    List<_SensitiveKeyMatcher> keyMatchers,
    Set<Object> visited,
  ) {
    if (!visited.add(value)) {
      return '<cycle>';
    }

    final sanitizedValue = switch (value) {
      Map<Object?, Object?>() => _sanitizeMap(
        value,
        securityType,
        keyMatchers,
        visited,
      ),
      Iterable<Object?>() =>
        value
            .map(
              (item) => _sanitizePayload(
                item,
                securityType,
                keyMatchers,
                visited,
              ),
            )
            .toList(),
      _ => _sanitizeText(value.toString(), securityType),
    };

    return sanitizedValue;
  }

  Map<String, Object?> _sanitizeMap(
    Map<Object?, Object?> value,
    LoggingSecurityType securityType,
    List<_SensitiveKeyMatcher> keyMatchers,
    Set<Object> visited,
  ) {
    final result = <String, Object?>{};

    for (final MapEntry(:key, :value) in value.entries) {
      final stringKey = key.toString();
      if (securityType == LoggingSecurityType.stripped && _presenceMatcher.matches(stringKey)) {
        result[stringKey] = _presencePlaceholder(value);
      } else if (_dnsMatcher.matches(stringKey)) {
        result[stringKey] = _dnsStatePlaceholder(value);
      } else if (_masksKey(stringKey, keyMatchers)) {
        result[stringKey] = mask;
      } else {
        result[stringKey] = _sanitizePayload(
          value,
          securityType,
          keyMatchers,
          visited,
        );
      }
    }

    return result;
  }

  String _sanitizeKeyValues(
    String value,
    _SensitiveKeyMatcher keyMatcher, {
    String Function(String value)? replacement,
  }) {
    final result = StringBuffer();
    final scanner = SensitiveValueScanner(value, nextKeyPattern: keyMatcher.pattern);
    var offset = 0;

    for (final match in keyMatcher.pattern.allMatches(value)) {
      if (match.start < offset) {
        continue;
      }

      final valueStart = match.end;
      // Commas and parentheses in an unquoted resolver path are URI data,
      // not necessarily the boundary of the field being masked.
      final valueEnd =
          (keyMatcher == _dnsMatcher ? _legacyDnsEnd(value, valueStart) : null) ??
          _links.matchAsPrefix(value, valueStart)?.end ??
          scanner.valueEndFrom(valueStart);

      result
        ..write(value.substring(offset, match.start))
        ..write(match.group(0))
        ..write(replacement?.call(value.substring(valueStart, valueEnd)) ?? mask);
      offset = valueEnd > valueStart ? valueEnd : valueStart;
    }

    if (offset == 0) return value;
    result.write(value.substring(offset));

    return result.toString();
  }

  // Legacy ServerData printed an unquoted list. A URI can contain even
  // "], " and the stripped writer could leave its suffix after "Custom".
  // Neither form has a reliable field delimiter. These records are single
  // lines, so discard the rest of this line without consuming the next one.
  // Quoted JSON arrays and empty lists retain the normal collection scanner.
  int? _legacyDnsEnd(String text, int start) {
    if (!text.startsWith(_unquotedDnsList, start) && !text.startsWith(DnsDiagnostics.customState, start)) {
      return null;
    }
    final end = text.indexOf(_lineBreak, start);
    return end < 0 ? text.length : end;
  }

  List<_SensitiveKeyMatcher> _keyMatchersFor(LoggingSecurityType securityType) => [
    _alwaysMatcher,
    if (securityType == LoggingSecurityType.stripped) _strippedMatcher,
  ];

  bool _masksKey(String key, Iterable<_SensitiveKeyMatcher> keyMatchers) =>
      keyMatchers.any((matcher) => matcher.matches(key));

  String _presencePlaceholder(Object? value) => switch (value) {
    null => _emptyState,
    String() when value.isEmpty => _emptyState,
    Iterable<Object?>() when value.isEmpty => _emptyState,
    Map<Object?, Object?>() when value.isEmpty => _emptyState,
    _ => _filledState,
  };

  String _dnsStatePlaceholder(Object? value) => switch (value) {
    null => DnsDiagnostics.defaultState,
    String() when value.isEmpty || value == DnsDiagnostics.defaultState => DnsDiagnostics.defaultState,
    Iterable<Object?>() when value.isEmpty => DnsDiagnostics.defaultState,
    _ => DnsDiagnostics.customState,
  };

  String _textPresencePlaceholder(String value) {
    final trimmed = value.trim();

    return trimmed.isEmpty ||
            trimmed == 'null' ||
            trimmed == _emptyState ||
            trimmed == '[]' ||
            trimmed == '{}' ||
            trimmed == "''" ||
            trimmed == '""'
        ? _emptyState
        : _filledState;
  }

  String _textDnsStatePlaceholder(String value) {
    final trimmed = value.trim();

    return trimmed.isEmpty || trimmed == 'null' || trimmed == '[]' || trimmed == DnsDiagnostics.defaultState
        ? DnsDiagnostics.defaultState
        : DnsDiagnostics.customState;
  }
}

/// Matches sensitive keys in maps and in serialized `key: value` text.
final class _SensitiveKeyMatcher {
  final RegExp pattern;
  final Set<String> _normalizedKeys;

  _SensitiveKeyMatcher(Set<String> keys)
    : _normalizedKeys = keys.map(_normalizeKey).toSet(),
      pattern = _buildKeyPattern(keys);

  static String _normalizeKey(String key) => key.replaceAll(RegExp('[^a-zA-Z0-9]'), '').toLowerCase();

  static RegExp _buildKeyPattern(Set<String> keys) {
    final patterns = keys.map(_normalizeKey).toSet().map((key) => key.split('').map(RegExp.escape).join(r'[\s_.-]*'));

    return RegExp(
      '(^|[^a-zA-Z0-9])["\\\']?(?:${patterns.join('|')})["\\\']?\\s*[:=]\\s*',
      caseSensitive: false,
      multiLine: true,
    );
  }

  bool matches(String key) => _normalizedKeys.contains(_normalizeKey(key));
}
