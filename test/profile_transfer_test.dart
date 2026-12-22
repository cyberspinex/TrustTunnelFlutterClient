import 'dart:collection';
import 'dart:convert';
import 'dart:io' show File;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/models/value_data.dart';
import 'package:trusttunnel/common/utils/server_endpoint_encoder.dart';
import 'package:trusttunnel/data/model/certificate.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/tls_authentication_type.dart';
import 'package:trusttunnel/data/model/tls_fingerprint.dart';
import 'package:trusttunnel/data/model/vpn_protocol.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';
import 'package:vpn_plugin/domain/configuration_codec.dart';
import 'package:vpn_plugin/models/configuration.dart';
import 'package:vpn_plugin/models/socks.dart';
import 'package:vpn_plugin/models/tun.dart';
import 'package:vpn_plugin/models/vpn_mode.dart';
import 'package:vpn_plugin/platform_api.g.dart';

const codec = ProfileTransfer();
const source = ServerData(
  name: 'Тест · 04',
  ipAddress: '192.0.2.18:443',
  domain: 'vpn.example.invalid',
  username: 'пример',
  password: r'тест+/?#%=&"\123 ',
  customSni: 'front.example.invalid',
  vpnProtocol: VpnProtocol.http2,
  tlsPrefix: 'aabb/ff0f',
  dnsServers: ['192.0.2.3:53', '[2001:db8::1]:53', 'tls://dns.example.invalid', '192.0.2.3:53'],
  routingProfileId: 'local-id',
  selected: true,
  ipv6: true,
);

Uint8List fixture(String name) => File('test/fixtures/transfer/$name').readAsBytesSync();
String sample(String name) => utf8.decode(fixture(name));
Future<ServerData> read(Uint8List bytes) async => (await codec.decode(bytes) as TransferPreview).server;

// Use the actual Android SDK's captured output for each synthetic link.
class _Links extends Fake implements IDeepLink {
  int calls = 0;
  @override
  Future<String> decode({required String uri}) async {
    calls++;
    if (uri == sample('single.txt').trim()) return sample('single.toml');
    if (uri == sample('several.txt').trim()) return sample('several_decoded.toml');
    throw FormatException('sensitive native error', uri);
  }
}

Uint8List edited(Map<String, Object?> changes) {
  final values = jsonDecode(sample('single.navqs')) as Map<String, Object?>;
  values
    ..remove('sha256')
    ..addAll(changes);
  final digest = sha256.convert(utf8.encode(jsonEncode(SplayTreeMap<String, Object?>.of(values))));
  return utf8.encode(jsonEncode({...values, 'sha256': digest.toString()}));
}

void main() {
  for (final fp in TlsFingerprint.values) {
    test('v1: exact fields, DNS order and active credentials for $fp', () async {
      final original = source.copyWith(tlsFingerprint: fp);
      final result = await read(codec.encode(original));
      expect(result == original.copyWith(routingProfileId: '', selected: false), isTrue);
      expect(result.name, original.name);
      expect(result.dnsServers, original.dnsServers);
      expect(original.selected, isTrue);
    });
  }

  test('v1 preserves IPv6 port, QUIC, mask and PEM including CRLF', () async {
    final s = await read(fixture('single.navqs'));
    expect(s.ipAddress, '[2001:db8::1]:8443');
    expect(s.ipv6, isFalse);
    expect(s.vpnProtocol, VpnProtocol.quic);
    expect(s.tlsFingerprint, TlsFingerprint.safari);
    expect(s.tlsPrefix == 'aabb/ff0f', isTrue);
    expect(s.certificate!.data.contains('\r\n'), isTrue);
    expect(await read(codec.encode(s)) == s, isTrue);
    final chain = s.copyWith(
      certificate: ValueData(Certificate(name: 'certificate.pem', data: s.certificate!.data * 2)),
    );
    expect(await read(codec.encode(chain)) == chain, isTrue);
  });

  test('key mode survives even when empty, inactive credentials and local data stay behind', () async {
    for (final key in ['ab12' * 16, '', null]) {
      final s = source.copyWith(
        tlsAuthenticationType: TlsAuthenticationType.clientRandomAuthKey,
        clientRandomAuthKey: ValueData(key),
      );
      final bytes = codec.encode(s);
      final json = utf8.decode(bytes);
      for (final forbidden in [
        'routingProfileId',
        'local-id',
        'selected',
        'app_vpn',
        'exclusions',
        'theme',
        'history',
        'aabb/ff0f',
      ]) {
        expect(json.contains(forbidden), isFalse);
      }
      final b = await read(bytes);
      expect(b.tlsAuthenticationType, TlsAuthenticationType.clientRandomAuthKey);
      expect(b.clientRandomAuthKey == key, isTrue);
      expect(b.tlsPrefix, isNull);
      expect(b.selected, isFalse);
      expect(b.routingProfileId, isEmpty);
    }
    final inactive = source.copyWith(clientRandomAuthKey: const ValueData('deadbeef'));
    expect(utf8.decode(codec.encode(inactive)).contains('deadbeef'), isFalse);
  });

  test('size limit counts UTF-8 bytes, inclusive on both paths', () async {
    final remaining = ProfileTransfer.maxBytes - codec.encode(source).length;
    final exact = source.copyWith(password: source.password + 'x' * remaining);
    final bytes = codec.encode(exact);
    expect(bytes.length, ProfileTransfer.maxBytes);
    expect((await read(bytes)).password == exact.password, isTrue);
    expect(() => codec.encode(exact.copyWith(password: '${exact.password}я')), throwsA(TransferError.tooLarge));
    await expectLater(codec.decode(Uint8List(ProfileTransfer.maxBytes + 1)), throwsA(TransferError.tooLarge));
  });

  test('unknown version, malformed UTF-8, duplicate keys, accidental damage, trailing input', () async {
    await expectLater(codec.decode(edited({'version': 2})), throwsA(TransferError.unknownVersion));
    final json = sample('single.navqs');
    for (final bytes in [
      Uint8List(0),
      Uint8List.fromList([0xff]),
      utf8.encode(json.replaceFirst('Тест', 'тест')),
      utf8.encode(json.replaceFirst('{', '{"version":1,')),
      utf8.encode('$json{}'),
      utf8.encode(json.substring(0, 100)),
    ]) {
      await expectLater(codec.decode(bytes), throwsA(TransferError.malformed));
    }
  });

  test('even with recalculated checksum, reject extra fields, invalid types, TLS, DNS and corrupt PEM', () async {
    for (final fields in <Map<String, Object?>>[
      {'selected': true},
      {'version': 1.0},
      {'has_ipv6': 1},
      {
        'dns_upstreams': ['not a dns'],
      },
      {'authentication': 'future'},
      {'client_random_auth_key': 'aabb'},
      {'client_random': 'aabb/ff'},
      {'tls_profile': 'future'},
      {'upstream_protocol': 'http4'},
      {'password': ''},
      {'hostname': ''},
      {'name': 'bad\u0000name'},
      {'certificate': '-----BEGIN CERTIFICATE-----\nAQID\n-----END CERTIFICATE-----'},
      {'certificate': 'bad'},
      {'username': '\ud800'},
    ]) {
      await expectLater(codec.decode(edited(fields)), throwsA(isA<TransferError>()));
    }
  });

  test('no empty or invalid address on export or import, no multi-address v1', () async {
    for (final addr in [
      '',
      ' ',
      '[2001:db8::1]:0',
      '192.0.2.1:65536',
      'a b',
      '192.0.2.1:+443',
      '[::1]:',
      '[192.0.2.1]:443',
      '192.0.2.1\x00',
    ]) {
      expect(() => codec.encode(source.copyWith(ipAddress: addr)), throwsA(TransferError.invalidAddress));
      await expectLater(
        codec.decode(
          edited({
            'addresses': [addr],
          }),
        ),
        throwsA(TransferError.invalidAddress),
      );
    }
    for (final list in [
      [],
      ['192.0.2.18:443', '192.0.2.19:443'],
    ]) {
      await expectLater(codec.decode(edited({'addresses': list})), throwsA(TransferError.invalidAddress));
    }
  });

  test('full client TOML with multiline PEM, escapes and local exclusions', () async {
    final original = await read(fixture('single.navqs'));
    final endpoint = const ServerEndpointEncoder(exclusions: ['ignored.invalid']).convert(
      original.copyWith(password: source.password),
    );
    final document = const ConfigurationCodec().encode(
      Configuration(
        vpnMode: VpnMode.general,
        endpoint: endpoint,
        tun: const Tun(),
        socks: const Socks(),
      ),
    );
    final result = await read(utf8.encode(document));
    expect(result.password == source.password, isTrue);
    expect(result.certificate?.data == original.certificate?.data, isTrue);
    expect(result.tlsPrefix == original.tlsPrefix, isTrue);
    expect(result.tlsFingerprint, original.tlsFingerprint);
    expect(result.dnsServers, original.dnsServers);
    expect(utf8.decode(codec.encode(result)).contains('ignored.invalid'), isFalse);
  });

  test('minimal TOML, BOM and UTF-8 name fallback use endpoint defaults', () async {
    const text =
        '\ufeff[endpoint]\nhostname="vpn.example.invalid"\naddresses=["vpn.example.invalid:8443"]\nusername="demo"\npassword="example-only"';
    final b = await read(utf8.encode(text));
    expect(b.name, b.domain);
    expect(b.vpnProtocol, VpnProtocol.http2);
    expect(b.tlsFingerprint, TlsFingerprint.chrome);
    expect(b.ipv6, isTrue);
    expect(b.dnsServers, isEmpty);
  });

  test('address without explicit port stays unchanged for the client default', () async {
    for (final address in ['192.0.2.1', '2001:db8::1', 'vpn.example.invalid']) {
      final result = await read(codec.encode(source.copyWith(ipAddress: address)));
      expect(result.ipAddress, address);
    }
  });

  test('one native link and the corresponding client TOML agree', () async {
    final links = _Links();
    final imported = await ProfileTransfer(links: links).decode(fixture('single.txt')) as TransferPreview;
    expect(links.calls, 1);
    expect(imported.server == await read(fixture('single.toml')), isTrue);
    expect(imported.server.name, 'Тест · 03');
    expect(imported.server.ipAddress, '192.0.2.18:443');
    expect(imported.server.ipv6, isFalse);
    expect(imported.server.vpnProtocol, VpnProtocol.http2);
  });

  for (final name in ['several.txt', 'several.toml']) {
    test('$name requires choice and explicit single-address acknowledgement', () async {
      final choice = await ProfileTransfer(links: _Links()).decode(fixture(name)) as TransferAddressChoice;
      expect(choice.addresses, ['192.0.2.18:443', '[2001:db8::8]:8443']);
      expect(() => choice.addresses.clear(), throwsUnsupportedError);
      expect(
        () => choice.confirm(choice.addresses.last, acknowledgedSingleAddress: false),
        throwsA(TransferError.addressChoiceRequired),
      );
      expect(
        () => choice.confirm('192.0.2.33:443', acknowledgedSingleAddress: true),
        throwsA(TransferError.addressChoiceRequired),
      );
      final b = choice.confirm(choice.addresses.last, acknowledgedSingleAddress: true).server;
      expect(b.ipAddress, '[2001:db8::8]:8443');
      expect(b.tlsAuthenticationType, TlsAuthenticationType.clientRandomAuthKey);
      expect(b.clientRandomAuthKey == 'aabbccdd', isTrue);
      expect(b.vpnProtocol, VpnProtocol.quic);
      expect(b.tlsFingerprint, name.endsWith('.txt') ? TlsFingerprint.chrome : TlsFingerprint.firefox);
      expect(utf8.decode(codec.encode(b)).contains('ignored.invalid'), isFalse);
    });
  }

  test('strict TOML before fallbacks, including every candidate address', () async {
    final original = sample('single.toml');
    for (final extra in ['unknown = "x"', '[endpoint]', 'not a setting', 'password = "duplicate"', 'bad = [']) {
      await expectLater(codec.decode(utf8.encode('$original\n$extra')), throwsA(isA<TransferError>()));
    }
    for (final change in [
      'tls_profile = "unknown"',
      'upstream_protocol = "auto"',
      'anti_dpi = true',
      'skip_verification = true',
      'upstream_fallback_protocol = "http2"',
      'client_random_auth_key = "aabb"',
      'addresses = []',
      'addresses = ["192.0.2.18:443", ""]',
      'has_ipv6 = "true"',
    ]) {
      final key = change.split(' ').first;
      final data = original.split('\n').where((s) => !s.startsWith('$key =')).join('\n');
      await expectLater(codec.decode(utf8.encode('$data\n$change')), throwsA(isA<TransferError>()));
    }
  });

  test(
    'reject malformed or multiple links, subscriptions, duplicate tags and unsupported versions before SDK',
    () async {
      final links = _Links();
      final parser = ProfileTransfer(links: links);
      final single = sample('single.txt').trim();
      final data = base64Url.decode(base64Url.normalize(single.split('?').last));
      for (final suffix in [
        [14, 0],
        [16, 0],
        [1, 1, 65],
        [2, 0],
        [2, 4, 0],
        [0x40],
      ]) {
        final payload = base64Url.encode([...data, ...suffix]).replaceAll('=', '');
        await expectLater(parser.decode(utf8.encode('tt://?$payload')), throwsA(isA<TransferError>()));
      }
      for (final text in ['tt://', 'tt://?!!', '$single\n$single', 'tt://?AAED']) {
        await expectLater(parser.decode(utf8.encode(text)), throwsA(isA<TransferError>()));
      }
      expect(links.calls, 0);
      await expectLater(parser.decode(utf8.encode('tt://AQFB')), throwsA(TransferError.malformed));
      expect(links.calls, 1);
    },
  );
}
