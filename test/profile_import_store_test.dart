import 'dart:async';
import 'dart:io';

import 'package:adguard_logger/adguard_logger.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/logging/app_logger.dart';
import 'package:trusttunnel/data/database/app_database.dart' show AppDatabase;
import 'package:trusttunnel/data/datasources/certificate_datasource.dart';
import 'package:trusttunnel/data/datasources/local_sources/routing_datasource_impl.dart';
import 'package:trusttunnel/data/datasources/local_sources/server_datasource_impl.dart';
import 'package:trusttunnel/data/repository/routing_repository.dart';
import 'package:trusttunnel/data/repository/server_repository.dart';
import 'package:trusttunnel/feature/server/transfer/profile_import_store.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';
import 'package:vpn_plugin/deep_link_manager.dart';

class _Links extends Fake implements DeepLinkManager {}

class _Picker extends Fake implements CertificateDataSource {}

ProfileImportStore _store(AppDatabase db) => ProfileImportStore(
  database: db,
  routing: RoutingRepositoryImpl(routingDataSource: RoutingDataSourceImpl(database: db)),
  servers: ServerRepositoryImpl(
    serverDataSource: ServerDataSourceImpl(database: db, deepLinkManager: _Links()),
    certificateDataSource: _Picker(),
  ),
);

Future<TransferPreview> _fixture() async => await const ProfileTransfer().decode(
  File('test/fixtures/transfer/single.navqs').readAsBytesSync(),
) as TransferPreview;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<void> check(Future<void> Function(ProfileImportStore) test) => runZoned(() async {
    final db = AppDatabase.inMemory(NativeDatabase.memory());
    try {
      await test(_store(db));
    } finally {
      await db.close();
    }
  }, zoneValues: {Logger.loggerKey: AppLogger()});

  test(
    'local database survives removal of input file and restart, without selection',
    () => runZoned(() async {
      final dir = Directory.systemTemp.createTempSync('navqs-test-');
      final dbFile = File('${dir.path}/tv.sqlite');
      final input = File('test/fixtures/transfer/single.navqs').copySync('${dir.path}/in.navqs');
      final preview = await const ProfileTransfer().decode(input.readAsBytesSync()) as TransferPreview;
      var db = AppDatabase.inMemory(NativeDatabase(dbFile));
      try {
        final store = _store(db);
        final route = (await store.profiles()).single;
        expect(await store.servers.getAllServers(), isEmpty);
        final result = await store.add(preview, route) as ImportedServer;
        input.deleteSync();
        await db.close();
        db = AppDatabase.inMemory(NativeDatabase(dbFile));
        final saved = (await _store(db).servers.getAllServers()).single;
        expect(saved.id, result.id);
        expect(saved.serverData.selected, isFalse);
        expect(saved.serverData.routingProfileId, route.id);
        expect(saved.serverData.dnsServers, ['tls://dns.example.invalid', '192.0.2.3:53']);
        expect(saved.serverData.certificate?.data == preview.server.certificate?.data, isTrue);
        expect(
          saved.serverData ==
              preview.server.copyWith(routingProfileId: route.id, dnsServers: preview.server.normalizedDnsServers),
          isTrue,
        );
      } finally {
        await db.close();
        dir.deleteSync(recursive: true);
      }
    }, zoneValues: {Logger.loggerKey: AppLogger()}),
  );

  test(
    'name and endpoint collisions, stale copy confirmation and preservation of default',
    () => check((store) async {
      final route = (await store.profiles()).single;
      final p = await _fixture();
      final data = p.server.copyWith(dnsServers: [], routingProfileId: route.id);
      final old = await store.servers.addNewServer(request: data.copyWith(name: 'Other'));
      await store.servers.setSelectedServerId(id: old.id);
      final proposal = await store.add(p, route) as ConfirmCopy;
      expect(proposal.name, '${data.name} (2)');
      expect(await store.servers.getAllServers(), hasLength(1));
      await store.servers.addNewServer(request: data.copyWith(name: proposal.name));
      final next = await store.add(p, route, confirmedCopy: proposal.name) as ConfirmCopy;
      expect(next.name, '${data.name} (3)');
      expect(await store.servers.getAllServers(), hasLength(2));
      await store.add(p, route, confirmedCopy: next.name);
      final rows = await store.servers.getAllServers();
      expect(rows, hasLength(3));
      expect(rows.last.serverData.name, next.name);
      expect(rows.singleWhere((s) => s.serverData.selected).id, old.id);
      expect(rows.first.serverData.name, 'Other');
    }),
  );

  test(
    'same name alone, case and whitespace insensitive, never overwrites',
    () => check((store) async {
      final route = (await store.profiles()).single;
      final p = await _fixture();
      await store.servers.addNewServer(
        request: p.server.copyWith(
          name: ' ${p.server.name.toUpperCase()} ',
          ipAddress: '192.0.2.8:443',
          dnsServers: [],
          routingProfileId: route.id,
        ),
      );
      expect(await store.add(p, route), isA<ConfirmCopy>());
      expect((await store.servers.getAllServers()).single.serverData.ipAddress, '192.0.2.8:443');
    }),
  );

  test(
    'changed route and failed DNS write leave no partial server',
    () => check((store) async {
      final route = (await store.profiles()).single;
      final p = await _fixture();
      expect(await store.add(p, route.copyWith(id: '404')), isA<RoutesChanged>());
      await store.database.customStatement(
        "CREATE TRIGGER reject_dns BEFORE INSERT ON dns_servers BEGIN SELECT RAISE(ABORT, 'fixture'); END",
      );
      await expectLater(store.add(p, route), throwsA(anything));
      expect(await store.servers.getAllServers(), isEmpty);
      expect(await store.database.select(store.database.dnsServers).get(), isEmpty);
      expect(await store.database.select(store.database.certificateTable).get(), isEmpty);
    }),
  );
}
