part of 'profile_transfer.dart';

/// Parse the client's `[endpoint]` before any lossy defaults in ConfigurationCodec.
/// Global routing and listener settings are never applied to the TV.
TransferResult _readToml(String text) {
  final document = TomlDocument.parse(text).toMap();
  const top = {
    'endpoint',
    'listener',
    'loglevel',
    'vpn_mode',
    'killswitch_enabled',
    'killswitch_allow_ports',
    'post_quantum_group_enabled',
    'exclusions',
    'exclusions_tcp_early_ack_enabled',
    'exclusions_preresolve_enabled',
    'exclusions_preresolve_max_queries',
    'exclusions_scannable_ports',
  };
  final endpoint = document['endpoint'];
  if (endpoint is! Map<String, Object?>) throw TransferError.malformed;
  const allowed = {..._fields, 'skip_verification', 'anti_dpi', 'upstream_fallback_protocol'};
  if (!document.keys.every(top.contains) ||
      !endpoint.keys.every(allowed.contains) ||
      (endpoint['skip_verification'] ?? false) != false ||
      (endpoint['anti_dpi'] ?? false) != false ||
      (endpoint['upstream_fallback_protocol'] ?? '') != '') {
    throw TransferError.unsupported;
  }
  final prefix = endpoint['client_random'] as String?;
  final key = endpoint['client_random_auth_key'] as String?;
  final name = endpoint['name'] as String?;
  final hasKey = key != null && key.isNotEmpty;
  if (hasKey && prefix != null && prefix.isNotEmpty) throw TransferError.unsupported;
  return _readProfile({
    ...endpoint,
    'name': name == null || name.trim().isEmpty ? endpoint['hostname'] : name,
    'has_ipv6': endpoint['has_ipv6'] ?? true,
    'dns_upstreams': endpoint['dns_upstreams'] ?? const <String>[],
    'tls_profile': endpoint['tls_profile'] ?? 'chrome',
    'upstream_protocol': endpoint['upstream_protocol'] ?? 'http2',
    'authentication': hasKey ? 'key' : 'prefix',
    'client_random': hasKey ? null : prefix,
    'client_random_auth_key': hasKey ? key : null,
    'certificate': endpoint['certificate'] == '' ? null : endpoint['certificate'],
  }, navqs: false);
}

/// The Android SDK intentionally ignores unknown TLV tags and omits subscription
/// URLs in its TOML output. Reject those and repeated scalar fields up front.
/// Keep actual decoding (including DER conversion) in the existing SDK.
void _checkLink(String uri) {
  final payload = uri.substring(uri.startsWith('tt://?') ? 6 : 5);
  if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(payload)) throw TransferError.malformed;
  final bytes = base64Url.decode(base64Url.normalize(payload));
  if (base64Url.encode(bytes).replaceAll('=', '') != payload) throw TransferError.malformed;
  var offset = 0;
  // QUIC variable-length integer used in the TrustTunnel link format.
  int readInt() {
    if (offset >= bytes.length) throw TransferError.malformed;
    final first = bytes[offset++];
    final size = 1 << (first >> 6);
    if (offset + size - 1 > bytes.length) throw TransferError.malformed;
    var n = first & 0x3f;
    for (var i = 1; i < size; i++) {
      n = (n << 8) | bytes[offset++];
    }
    return n;
  }

  final seen = <int>{};
  while (offset < bytes.length) {
    final tag = readInt();
    final length = readInt();
    if (length > bytes.length - offset) throw TransferError.malformed;
    if (tag == 0x0e || tag > 0x0f) throw TransferError.unsupported;
    if (tag != 0x02 && !seen.add(tag)) throw TransferError.malformed;
    final end = offset + length;
    if (tag == 0x00) {
      final version = readInt();
      if (offset != end) throw TransferError.malformed;
      if (version != 1 && version != 2) throw TransferError.unknownVersion;
    }
    if (tag == 0x02 && length == 0) throw TransferError.invalidAddress;
    offset = end;
  }
}
