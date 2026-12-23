import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adguard_logger/adguard_logger.dart';
import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trusttunnel/common/logging/app_logger.dart';
import 'package:trusttunnel/common/logging/enum/logging_level.dart';
import 'package:trusttunnel/common/logging/enum/logging_security_type.dart';
import 'package:trusttunnel/common/logging/extensions/vpn_logger_extension.dart';
import 'package:trusttunnel/common/logging/model/dns_diagnostics.dart';
import 'package:trusttunnel/common/logging/sanitizer/diagnostic_log_storage.dart';
import 'package:trusttunnel/common/logging/sanitizer/log_sanitizer.dart';
import 'package:trusttunnel/common/utils/vpn_config_builder.dart';
import 'package:trusttunnel/data/database/app_database.dart' show AppDatabase;
import 'package:trusttunnel/data/datasources/certificate_datasource.dart';
import 'package:trusttunnel/data/datasources/local_sources/app_state_logging_datasource_impl.dart';
import 'package:trusttunnel/data/datasources/local_sources/logging_settings_datasource_impl.dart';
import 'package:trusttunnel/data/datasources/local_sources/logs_local_source_impl.dart';
import 'package:trusttunnel/data/datasources/local_sources/routing_datasource_impl.dart';
import 'package:trusttunnel/data/datasources/local_sources/server_datasource_impl.dart';
import 'package:trusttunnel/data/datasources/local_sources/settings_datasource_impl.dart';
import 'package:trusttunnel/data/datasources/vpn_datasource.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/tls_authentication_type.dart';
import 'package:trusttunnel/data/model/vpn_configuration_log_level.dart';
import 'package:trusttunnel/data/model/vpn_logging_payload.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/data/repository/routing_repository.dart';
import 'package:trusttunnel/data/repository/server_repository.dart';
import 'package:trusttunnel/feature/server/transfer/profile_import_store.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';
import 'package:trusttunnel/feature/vpn/android/tile_profile.dart';
import 'package:vpn_plugin/deep_link_manager.dart';
import 'package:vpn_plugin/domain/configuration_codec.dart';
import 'package:vpn_plugin/models/logs/log_level.dart' as vpn;
import 'package:vpn_plugin/models/logs/log_record.dart' as vpn;
import 'package:vpn_plugin/vpn_plugin.dart';

class Links extends Fake implements DeepLinkManager {}

class Pick extends Fake implements CertificateDataSource {}

class Picker extends Fake implements FilePicker {}

class Vpn extends Fake implements VpnDataSource {
  @override
  Future<VpnState> requestState() async => VpnState.disconnected;
}

// Only boolean comparisons reach the test reporter, including on failure.
final _key = 'db7e' * 16;
final _prefix = 'bbcc' * 3;
final _mask = 'ffef' * 3;
final _password = 'PwdProbe' * 3;
final _token = 'DnsProbe' * 3;
final _path = 'PathProbe' * 3;
final _user = 'UserProbe' * 3;
final _host = 'privatehost' * 2;
final _fragment = 'FragmentProbe' * 3;
final _stamp = 'StampProbe' * 3;
final _pem = 'PemProbe' * 3;
final _link = 'LinkProbe' * 3;
const _ip = '192.0.2.53';
final _dns = 'https://dns.example.invalid/dns-query?token=$_token';
final _addresses = [
  'https://$_user:$_password@$_host.invalid/$_path?auth=$_token#$_fragment',
  'tls://$_host.invalid',
  'quic://$_host.invalid',
  'h3://$_host.invalid/$_path',
  'sdns://$_stamp',
  _ip,
  'https://[invalid/$_path',
];

void _check(String text, String source) {
  for (final entry in {
    'key': _key,
    'prefix': _prefix,
    'mask': _mask,
    'password': _password,
    'token': _token,
    'path': _path,
    'user': _user,
    'host': _host,
    'fragment': _fragment,
    'stamp': _stamp,
    'IP': _ip,
    'resolver': 'dns.example.invalid',
    'PEM': _pem,
    'link': _link,
  }.entries) {
    expect(text.contains(entry.value), isFalse, reason: '$source exposed ${entry.key}');
  }
}

ServerData _profile(bool key) => ServerData.empty(
  name: key ? 'test-A tt://$_link' : 'test-B',
  ipAddress: key ? '192.0.2.1:443' : '192.0.2.2:443',
  domain: 'test.invalid',
  username: 'sample',
  password: _password,
  dnsServers: [_dns],
  tlsAuthenticationType: key ? TlsAuthenticationType.clientRandomAuthKey : TlsAuthenticationType.clientRandom,
  clientRandomAuthKey: key ? _key : null,
  tlsPrefix: key ? null : '$_prefix/$_mask',
);

class _Plugin extends Fake implements VpnPlugin {
  @override
  Future<List<String>> fetchLogsPath() async => ['vpn.log', 'vpn.1.log', 'vpn.log.2', 'other.log'];
  @override
  Future<List<vpn.LogRecord>> exportLogsFor(List<String> paths) async => [
    for (final path in paths)
      vpn.LogRecord(
        dateTime: DateTime.utc(2026),
        level: vpn.LogLevel.fromString('[info]'),
        message: 'read $path upstream $_dns',
      ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('DNS diagnostics emit only transport labels, even for malformed input', () {
    final types = DnsDiagnostics.types(_addresses);
    expect(listEquals(types, ['https', 'tls', 'quic', 'h3', 'stamp', 'ip', 'unknown']), isTrue);
    _check(jsonEncode(types), 'DNS types');
  });

  for (final mode in LoggingSecurityType.values) {
    test('Android ${mode.name} DNS punctuation and credential boundaries', () {
      final sanitizer = LogSanitizer(securityType: mode);
      for (final message in [
        'dnsServer: https://example.invalid/a,b?x=$_token',
        'dnsUpstream=https://[2001:db8::1]/a)$_path',
        'dnsServers: [$_host.invalid, $_ip]',
        'client_random_auth_key = "$_key"',
        'client_random = "$_prefix/$_mask"',
        'tt://$_link',
        '-----BEGIN CERTIFICATE-----\n$_pem\n-----END CERTIFICATE-----',
        utf8.decode(const ProfileTransfer().encode(_profile(true))),
      ]) {
        final safe = sanitizer.sanitize<String>('record $message')!;
        expect(safe.startsWith('record '), isTrue);
        _check(safe, 'legacy message');
      }
    });

    for (final level in LoggingLevel.values) {
      test('Android ${mode.name} ${level.name} text and VPN payload', () async {
        final sanitizer = LogSanitizer(securityType: mode);
        final extension = VpnLoggerExtension();
        final logger = AppLogger(sanitizer: sanitizer, listenableLevel: level, extensions: [extension]);
        final records = logger.logStream.toList();
        final server = _profile(true).copyWith(dnsServers: _addresses);
        final payload = VpnLoggingServerPayload.fromModel(server).toJson();
        final raw = {
          'dns_upstreams': _addresses,
          'client_random_auth_key': _key,
          'clientRandom': '$_prefix/$_mask',
          'password': _password,
        };
        logger.logInfo('status $server', error: 'dnsServers: $_addresses');
        logger.logInfo('structured ${sanitizer.sanitize<Object>(raw)}');
        logger.logInfo('old ${jsonEncode(raw)}');
        logger.logInfo('uri ${_addresses.take(5).join(' ')} tt://$_link');
        logger.logInfo('pem -----BEGIN CERTIFICATE-----\n$_pem\n-----END CERTIFICATE-----');
        await runZoned(
          () => extension.runCommand('connect', () async {}, payloadBuilder: () => payload),
          zoneValues: {Logger.loggerKey: logger},
        );
        logger.destroy();
        final messages = (await records).map(const DataLoggerFormatter().format).join('\n');
        expect(messages.contains('status') && messages.contains('connect completed'), isTrue);
        expect(messages.contains('connect payload'), level == LoggingLevel.debug);
        _check(messages, 'log');
        _check(server.toString(), 'server');
        _check(jsonEncode(payload), 'payload');
        _check(jsonEncode(sanitizer.sanitize<Object>(raw)), 'map');
      });
    }
    for (final selected in [false, true]) {
      test(
        'Android ${mode.name} selected=$selected NAVQS and ZIP',
        () => runZoned(() async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          SharedPreferences.setMockInitialValues({});
          PackageInfo.setMockInitialValues(
            appName: 'test',
            packageName: 'test',
            version: '1',
            buildNumber: '1',
            buildSignature: '',
          );
          final prefs = await SharedPreferences.getInstance();
          final db = AppDatabase.inMemory(NativeDatabase.memory());
          final temp = await Directory.systemTemp.createTemp('navqs-logs-');
          try {
            final serversSource = ServerDataSourceImpl(database: db, deepLinkManager: Links());
            final routing = RoutingDataSourceImpl(database: db);
            final settings = SettingsDataSourceImpl(database: db);
            final store = ProfileImportStore(
              database: db,
              routing: RoutingRepositoryImpl(routingDataSource: routing),
              servers: ServerRepositoryImpl(serverDataSource: serversSource, certificateDataSource: Pick()),
            );
            final route = (await store.profiles()).single;
            const codec = ProfileTransfer();
            final originals = <String, ServerData>{};
            for (final key in [true, false]) {
              final source = _profile(key);
              final preview = await codec.decode(codec.encode(source)) as TransferPreview;
              final added = await store.add(preview, route) as ImportedServer;
              originals[added.id] = source.copyWith(routingProfileId: route.id);
            }
            expect(originals.length, 2);
            final id = originals.keys.first;
            if (selected) {
              await serversSource.setSelectedServerId(id: id);
              originals[id] = originals[id]!.copyWith(selected: true);
            }
            final excluded = await settings.getExcludedRoutes();
            String config(ServerData data) => const ConfigurationCodec().encode(
              buildVpnConfig(
                server: data,
                routingProfile: route.data,
                excludedRoutes: excluded,
                logLevel: VpnConfigurationLogLevel.error,
              ),
            );
            Future<void> checkProfiles() async {
              final rows = await serversSource.getAllServers();
              expect(rows.length, 2);
              for (final row in rows) {
                final original = originals[row.id]!;
                expect(row.serverData == original, isTrue, reason: 'SQLite profile');
                expect(
                  listEquals(codec.encode(row.serverData), codec.encode(original)),
                  isTrue,
                  reason: 'NAVQS v1 bytes',
                );
                expect(config(row.serverData) == config(original), isTrue, reason: 'connection parameters');
              }
              if (selected) {
                final tile = await readTileProfile(db, VpnConfigurationLogLevel.error);
                expect(tile['config'] == config(originals[id]!), isTrue, reason: 'tile configuration');
              }
            }

            await checkProfiles();
            final logSettings = LoggingSettingsDataSourceImpl(preferences: prefs);
            await logSettings.setSecurityType(mode);
            final app = AppStateLoggingDataSourceImpl(
              database: db,
              serverDataSource: serversSource,
              routingDataSource: routing,
              settingsDataSource: settings,
              vpnDataSource: Vpn(),
              loggingSettingsDataSource: logSettings,
            );
            final old = {
              'log_2026_12_23.log': 'current ServerData(dnsServers: [$_dns], selected: false)',
              'log_2026_12_23_1.log':
                  'rotation ${jsonEncode({'dnsUpStreams': _addresses, 'tlsPrefix': '$_prefix/$_mask', 'clientRandomAuthKey': _key})}',
            };
            for (final entry in old.entries) {
              await File('${temp.path}/${entry.key}').writeAsString(entry.value);
            }
            final meta = MetaDataController(
              temp.path,
              initialData: [
                for (final name in old.keys)
                  LogMetaData(id: name, creationDate: DateTime.now(), lengthInBytes: old[name]!.length),
              ],
            );
            final logs = LogsLocalSourceImpl(
              logAppender: FileLogAppender(
                filePath: '${temp.path}/log',
                logStorage: DiagnosticLogStorage(),
                metaDataController: meta,
              ),
              appStateLoggingDataSource: app,
              filePicker: Picker(),
              vpnPlugin: _Plugin(),
              sharedPreferences: prefs,
            );
            final snapshot = (await app.collectSnapshot()).toJson();
            final zip = ZipDecoder().decodeBytes((await logs.createArchive()).data);
            final files = {for (final f in zip) f.name: utf8.decode(f.content)};
            final state = files['app_state.log']!;
            final decoded = jsonDecode(state) as Map<String, Object?>;
            final servers = decoded['servers']! as Map<String, Object?>;
            expect(servers['count'], 2);
            expect(servers['selected'] != null, selected);
            expect(servers.containsKey('items'), mode == LoggingSecurityType.full);
            if (mode == LoggingSecurityType.full) {
              expect((servers['items']! as List<Object?>).length, 2);
              expect(
                state.contains('test-A') && state.contains('test-B') && state.contains('tlsAuthenticationType'),
                isTrue,
              );
            } else {
              expect(
                state.contains('ipAddress') ||
                    state.contains('dnsServers') ||
                    state.contains('dnsTypes') ||
                    state.contains('dnsCount'),
                isFalse,
              );
            }
            expect(files[old.keys.first]!.contains('current'), isTrue);
            expect(files[old.keys.last]!.contains('rotation'), isTrue);
            for (final path in ['vpn.log', 'vpn.log.2', 'vpn.1.log']) {
              expect(files['vpn.log']!.contains('read $path'), isTrue);
            }
            for (final entry in old.entries) {
              expect(await File('${temp.path}/${entry.key}').readAsString() == entry.value, isTrue);
            }
            await checkProfiles();
            _check(state, 'app_state.log');
            if (mode == LoggingSecurityType.full) {
              final items = (servers['items']! as List<Object?>).cast<Map<String, Object?>>();
              for (final item in [...items, if (selected) servers['selected']! as Map<String, Object?>]) {
                expect(item['dnsCount'] == 1 && jsonEncode(item['dnsTypes']) == '["https"]', isTrue);
                expect(item.containsKey('tlsPrefix') || item.containsKey('clientRandomAuthKey'), isFalse);
              }
            }
            _check(decoded.toString(), 'decoded state');
            _check(jsonEncode(snapshot), 'snapshot');
            for (final entry in files.entries) {
              _check(entry.value, entry.key);
            }
          } finally {
            await db.close();
            await temp.delete(recursive: true);
            debugDefaultTargetPlatformOverride = null;
          }
        }, zoneValues: {Logger.loggerKey: AppLogger()}),
      );
    }
  }
}
