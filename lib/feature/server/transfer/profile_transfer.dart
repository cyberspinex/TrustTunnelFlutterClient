import 'dart:collection';
import 'dart:convert';
import 'dart:io' show SecurityContext;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:toml/toml.dart';
import 'package:trusttunnel/common/error/model/enum/presentation_field_name.dart';
import 'package:trusttunnel/common/utils/server_endpoint_encoder.dart';
import 'package:trusttunnel/common/utils/tls_profile_encoder.dart';
import 'package:trusttunnel/common/utils/validation_utils.dart';
import 'package:trusttunnel/data/model/certificate.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/tls_authentication_type.dart';
import 'package:trusttunnel/data/model/vpn_protocol.dart';
import 'package:trusttunnel/feature/server/server_details/domain/service/server_details_service.dart';
import 'package:vpn_plugin/models/tls_profile.dart';
import 'package:vpn_plugin/platform_api.g.dart';

part 'client_import.dart';

/// Safe to map to localized messages. Never attach parser input or native errors.
enum TransferError implements Exception {
  tooLarge,
  malformed,
  unknownVersion,
  unsupported,
  invalidAddress,
  invalidProfile,
  invalidCertificate,
  addressChoiceRequired,
}

sealed class TransferResult {
  const TransferResult._();
}

/// Unpersisted. The TV must supply a local routing profile before insertion.
final class TransferPreview extends TransferResult {
  final ServerData server;

  const TransferPreview._(this.server) : super._();
}

/// Deliberately exposes no server until the user selects an address and
/// acknowledges that only this address will be kept.
final class TransferAddressChoice extends TransferResult {
  final List<String> addresses;
  final ServerData _profile;

  TransferAddressChoice._(this._profile, List<String> options) : addresses = List.unmodifiable(options), super._();

  TransferPreview confirm(String address, {required bool acknowledgedSingleAddress}) {
    if (!acknowledgedSingleAddress || !addresses.contains(address)) {
      throw TransferError.addressChoiceRequired;
    }
    return TransferPreview._(_profile.copyWith(ipAddress: address));
  }
}

/// One UTF-8 document, no persistence, clipboard, logging or VPN actions.
final class ProfileTransfer {
  static const extension = '.navqs';
  static const maxBytes = 256 * 1024;
  static const _version = 1;
  static const _format = 'navqs';
  final IDeepLink? _links;

  const ProfileTransfer({this._links});

  Uint8List encode(ServerData server) {
    try {
      final endpoint = const ServerEndpointEncoder().convert(server);
      // Explicit allowlist. Only the active TLS credential leaves the device.
      final data = <String, Object?>{
        'format': _format,
        'version': _version,
        'name': server.name,
        'addresses': [server.ipAddress],
        'hostname': server.domain,
        'has_ipv6': server.ipv6,
        'upstream_protocol': endpoint.upStreamProtocol.value,
        'dns_upstreams': server.dnsServers,
        'username': server.username,
        'password': server.password,
        'tls_profile': endpoint.tlsProfile.value,
        'custom_sni': server.customSni,
        'authentication': server.tlsAuthenticationType == TlsAuthenticationType.clientRandom ? 'prefix' : 'key',
        'client_random': server.tlsAuthenticationType == TlsAuthenticationType.clientRandom ? server.tlsPrefix : null,
        'client_random_auth_key': server.tlsAuthenticationType == TlsAuthenticationType.clientRandomAuthKey
            ? server.clientRandomAuthKey
            : null,
        'certificate': server.certificate?.data,
      };
      _readProfile(data, navqs: true);
      data['sha256'] = _checksum(data);
      final bytes = utf8.encode(jsonEncode(data));
      if (bytes.length > maxBytes) throw TransferError.tooLarge;
      return bytes;
    } on TransferError {
      rethrow;
    } catch (_) {
      throw TransferError.invalidProfile;
    }
  }

  Future<TransferResult> decode(Uint8List bytes) async {
    if (bytes.length > maxBytes) throw TransferError.tooLarge;
    try {
      final text = utf8.decode(bytes).trim();
      if (text.isEmpty || text.contains('\x00')) throw TransferError.malformed;
      if (text.startsWith('{')) return _readNavqs(text);
      if (text.startsWith('tt://')) {
        _checkLink(text);
        final toml = await (_links ?? IDeepLink()).decode(uri: text);
        return _readToml(toml);
      }
      return _readToml(text);
    } on TransferError {
      rethrow;
    } catch (_) {
      // FormatException, TOML and platform errors may contain credentials.
      throw TransferError.malformed;
    }
  }

  // Detect accidental corruption, not authenticity. The document is plaintext.
  String _checksum(Map<String, Object?> data) =>
      sha256.convert(utf8.encode(jsonEncode(SplayTreeMap<String, Object?>.of(data)))).toString();

  TransferResult _readNavqs(String text) {
    final keys = <String>{};
    final value = jsonDecode(
      text,
      reviver: (key, value) {
        // v1 is flat with two string lists. Reject duplicates before last-wins decoding.
        if (key is String && !keys.add(key)) throw TransferError.malformed;
        if (key != null && value is Map<Object?, Object?>) throw TransferError.malformed;
        return value;
      },
    );
    if (value is! Map<String, Object?> || value['format'] != _format) throw TransferError.malformed;
    if (value['version'] is! int || value['version'] != _version) throw TransferError.unknownVersion;
    final checksum = value.remove('sha256');
    if (checksum is! String || checksum != _checksum(value)) throw TransferError.malformed;
    return _readProfile(value, navqs: true);
  }
}

const _fields = {
  'name',
  'addresses',
  'hostname',
  'has_ipv6',
  'upstream_protocol',
  'dns_upstreams',
  'username',
  'password',
  'tls_profile',
  'custom_sni',
  'client_random',
  'client_random_auth_key',
  'certificate',
};

TransferResult _readProfile(Map<String, Object?> data, {required bool navqs}) {
  if (navqs) {
    const schema = {..._fields, 'format', 'version', 'authentication'};
    if (data.length != schema.length || !data.keys.every(schema.contains)) throw TransferError.unsupported;
  }
  final raw = data['addresses'];
  if (raw is! List<Object?> || raw.isEmpty || raw.any((a) => a is! String)) throw TransferError.invalidAddress;
  if (navqs && raw.length != 1) throw TransferError.invalidAddress;
  final addresses = raw.cast<String>();
  for (final address in addresses) {
    if (address.isEmpty ||
        _controls.hasMatch(address) ||
        _invalidUnicode.hasMatch(address) ||
        RegExp(r'\s').hasMatch(address) ||
        (address.startsWith('[') && !RegExp(r'^\[[0-9a-fA-F.]*:[0-9a-fA-F:.]*\]:[0-9]+$').hasMatch(address)) ||
        (':'.allMatches(address).length == 1 && !RegExp(r':[0-9]+$').hasMatch(address)) ||
        !ValidationUtils.validateServerAddress(address)) {
      throw TransferError.invalidAddress;
    }
  }

  final protocol = switch (data['upstream_protocol']) {
    'http2' => VpnProtocol.http2,
    'http3' => VpnProtocol.quic,
    _ => throw TransferError.unsupported,
  };
  final profile = TlsProfile.values.where((p) => p.value == data['tls_profile']).firstOrNull;
  if (profile == null) throw TransferError.unsupported;

  final prefix = data['client_random'] as String?;
  final key = data['client_random_auth_key'] as String?;
  final auth = switch (data['authentication']) {
    'prefix' when key == null => TlsAuthenticationType.clientRandom,
    'key' when prefix == null => TlsAuthenticationType.clientRandomAuthKey,
    _ => throw TransferError.unsupported,
  };
  final pem = data['certificate'] as String?;
  if (pem != null) _checkPem(pem);
  final dns = List<String>.unmodifiable((data['dns_upstreams'] as List<Object?>).cast<String>());
  final server = ServerData(
    name: data['name'] as String,
    ipAddress: addresses.length == 1 ? addresses.single : '',
    domain: data['hostname'] as String,
    username: data['username'] as String,
    password: data['password'] as String,
    vpnProtocol: protocol,
    dnsServers: dns,
    routingProfileId: '',
    ipv6: data['has_ipv6'] as bool,
    certificate: pem == null ? null : Certificate(name: 'certificate.pem', data: pem),
    tlsFingerprint: const TlsProfileDecoder().convert(profile),
    customSni: data['custom_sni'] as String?,
    tlsAuthenticationType: auth,
    tlsPrefix: prefix,
    clientRandomAuthKey: key,
  );
  for (final field in [
    server.name,
    server.username,
    server.password,
    server.domain,
    server.customSni,
    prefix,
    key,
    ...dns,
  ]) {
    if (field != null && (_controls.hasMatch(field) || _invalidUnicode.hasMatch(field))) {
      throw TransferError.invalidProfile;
    }
  }
  // Validate shared fields once, even for large lists. No address is chosen here.
  final errors = ServerDetailsServiceImpl().validateData(data: server);
  if (errors.any((e) => addresses.length == 1 || e.fieldName != PresentationFieldName.ipAddress)) {
    throw TransferError.invalidProfile;
  }
  return addresses.length == 1 ? TransferPreview._(server) : TransferAddressChoice._(server, addresses);
}

final _controls = RegExp(r'[\x00-\x1f\x7f]');
final _invalidUnicode = RegExp(r'[\uD800-\uDFFF]', unicode: true);

void _checkPem(String pem) {
  const start = '-----BEGIN CERTIFICATE-----';
  const end = '-----END CERTIFICATE-----';
  try {
    var offset = 0;
    var count = 0;
    while (offset < pem.length) {
      final begin = pem.indexOf(start, offset);
      if (begin < 0) break;
      if (pem.substring(offset, begin).trim().isNotEmpty) throw TransferError.invalidCertificate;
      final finish = pem.indexOf(end, begin + start.length);
      if (finish < 0) throw TransferError.invalidCertificate;
      final body = pem.substring(begin + start.length, finish).replaceAll(RegExp(r'\s'), '');
      if (body.isEmpty || base64Encode(base64Decode(body)) != body) throw TransferError.invalidCertificate;
      offset = finish + end.length;
      // Parse each X.509 block in a disposable context. Never change app trust.
      SecurityContext().setTrustedCertificatesBytes(utf8.encode(pem.substring(begin, offset)));
      count++;
    }
    if (count == 0 || pem.substring(offset).trim().isNotEmpty) throw TransferError.invalidCertificate;
  } catch (_) {
    throw TransferError.invalidCertificate;
  }
}
