import 'package:trusttunnel/common/logging/enum/logging_security_type.dart';
import 'package:trusttunnel/common/logging/sanitizer/trust_tunnel_sensitive_data_sanitizer.dart';

class LogSanitizer {
  final TrustTunnelSensitiveDataSanitizer _sensitiveDataSanitizer;

  final LoggingSecurityType _securityType;

  const LogSanitizer({
    this._sensitiveDataSanitizer = const TrustTunnelSensitiveDataSanitizer(),
    this._securityType = LoggingSecurityType.stripped,
  });

  /// Apply the rules shared by both modes to free text in diagnostic copies.
  /// The caller still decides which fields may be included in stripped mode.
  static String maskSecrets(String text) =>
      const LogSanitizer(securityType: LoggingSecurityType.full).sanitize<String>(text)!;

  T? sanitize<T extends Object>(T? value) => _sensitiveDataSanitizer.sanitizePayload(value, _securityType);

  Object? sanitizeError(Object? value) {
    if (value == null) {
      return null;
    }

    return sanitize(value.toString());
  }

  StackTrace? sanitizeStackTrace(StackTrace? stackTrace) {
    if (stackTrace == null) {
      return null;
    }

    return StackTrace.fromString(sanitize(stackTrace.toString()) ?? '');
  }
}
