import 'dart:io';

/// A closed vocabulary. Never use a resolver address (even its host) as a label.
abstract final class DnsDiagnostics {
  static const defaultState = 'Default: AdGuard DNS Non-filtering';
  static const customState = 'Custom';

  static String state(Iterable<String> servers) => servers.isEmpty ? defaultState : customState;

  /// Only full snapshots include the number and transport of the resolvers.
  static List<String> types(Iterable<String> servers) => List.unmodifiable(servers.map(_type));

  static String _type(String address) {
    if (InternetAddress.tryParse(address) != null) return 'ip';
    final uri = Uri.tryParse(address);
    if (uri == null || uri.host.isEmpty) return 'unknown';
    return switch (uri.scheme) {
      'https' => 'https',
      'http' => 'http',
      'h3' => 'h3',
      'tls' => 'tls',
      'quic' => 'quic',
      'sdns' => 'stamp',
      _ => 'unknown',
    };
  }
}
