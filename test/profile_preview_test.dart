import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/theme/app_theme.dart';
import 'package:trusttunnel/data/model/routing_mode.dart';
import 'package:trusttunnel/data/model/routing_profile.dart';
import 'package:trusttunnel/data/model/routing_profile_data.dart';
import 'package:trusttunnel/feature/routing/routing_details/model/routing_profile_name.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope_controller.dart';
import 'package:trusttunnel/feature/server/transfer/profile_import_store.dart';
import 'package:trusttunnel/feature/server/transfer/profile_preview.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

final _main = RoutingProfile(
  id: '0',
  data: const RoutingProfileData(
    name: RoutingProfileName.defaultProfile(),
    defaultMode: RoutingMode.vpn,
    bypassRules: [],
    vpnRules: [],
  ),
);
final _other = RoutingProfile(
  id: '12',
  data: _main.data.copyWith(name: RoutingProfileName.custom('Office')),
);

class _Store extends Fake implements ProfileImportStore {
  List<RoutingProfile> options = [_main];
  final writes = <(String, String, String?)>[];
  bool duplicate = false;
  bool fail = false;
  Completer<ImportDecision>? blocked;

  @override
  Future<List<RoutingProfile>> profiles() async => options;

  @override
  Future<ImportDecision> add(TransferPreview preview, RoutingProfile route, {String? confirmedCopy}) async {
    if (duplicate && confirmedCopy == null) return const ConfirmCopy('Office (2)');
    if (fail) throw StateError('sensitive backend details');
    writes.add((preview.server.ipAddress, route.id, confirmedCopy));
    return blocked?.future ?? const ImportedServer('42');
  }
}

class _Servers extends Fake implements ServersScopeController {
  int fetches = 0;
  bool fail = false;
  final choices = <String?>[];
  @override
  void Function() get fetchServers => () {
    fetches++;
  };
  @override
  void selectServer(String? serverId, {VoidCallback? onSelected, VoidCallback? onError}) {
    choices.add(serverId);
    (fail ? onError : onSelected)?.call();
  }
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final finder = find.text(label);
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  const ok = LogicalKeyboardKey.enter;
  const down = LogicalKeyboardKey.arrowDown;
  const right = LogicalKeyboardKey.arrowRight;
  const left = LogicalKeyboardKey.arrowLeft;
  late _Store store;
  late _Servers servers;
  bool? selected;
  setUp(() {
    store = _Store();
    servers = _Servers();
    selected = null;
  });

  Future<void> start(
    WidgetTester tester, {
    String file = 'single.navqs',
    String lang = 'en',
    Size size = const Size(1280, 720),
    double scale = 1,
    Brightness brightness = Brightness.dark,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final input = await const ProfileTransfer().decode(File('test/fixtures/transfer/$file').readAsBytesSync());
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme(brightness).data,
        locale: Locale(lang),
        localizationsDelegates: Localization.localizationDelegates,
        supportedLocales: Localization.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                selected = await showProfilePreview(context, input, store: store, servers: servers);
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await _tap(tester, 'Open');
  }

  testWidgets('remote navigation, safe details and cancellation without writes', (tester) async {
    await start(tester);
    expect(find.text('Тест · 01'), findsOneWidget);
    expect(find.text('vpn.example.invalid'), findsOneWidget);
    expect(find.text('QUIC'), findsOneWidget);
    expect(find.textContaining('Repeated DNS'), findsOneWidget);
    await _key(tester, down);
    await _key(tester, ok);
    expect(find.text('IPv6 · No'), findsOneWidget);
    expect(find.text('SNI · front.example.invalid'), findsOneWidget);
    expect(find.text('Certificate · Yes'), findsOneWidget);
    expect(find.text('TLS authentication · Client Random'), findsOneWidget);
    await _key(tester, down);
    expect(find.text('tls://dns.example.invalid'), findsOneWidget);
    for (final secret in ['aabb', 'demo', 'example-only', 'BEGIN CERTIFICATE']) {
      expect(find.textContaining(secret), findsNothing);
    }
    await _key(tester, ok);
    await _key(tester, down);
    await _key(tester, right);
    await _key(tester, ok);
    expect(selected, isFalse);
    expect(store.writes, isEmpty);
    expect(servers.choices, isEmpty);
  });

  testWidgets('multiple routes require OK, Back at preview cancels', (tester) async {
    store.options = [_main, _other];
    await start(tester);
    expect(find.text('Choose a profile'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Add')).onPressed, isNull);
    await _key(tester, ok);
    await _key(tester, down);
    await _key(tester, ok);
    expect(find.text('Office'), findsOneWidget);
    expect(store.writes, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(selected, isFalse);
    expect(store.writes, isEmpty);
  });

  testWidgets('choose one address, bind local profile, separate explicit default', (tester) async {
    store.options = [_main, _other];
    await start(tester, file: 'several.toml');
    expect(find.textContaining('Only this address'), findsOneWidget);
    await _key(tester, down);
    await _key(tester, ok);
    expect(find.text('[2001:db8::8]:8443'), findsOneWidget);
    expect(find.text('192.0.2.18:443'), findsNothing);
    await _key(tester, ok);
    await _key(tester, down);
    await _key(tester, ok);
    await _key(tester, down);
    await _key(tester, down);
    await _key(tester, right);
    await _key(tester, left);
    await _key(tester, ok);
    expect(store.writes, [('[2001:db8::8]:8443', '12', null)]);
    expect(servers.fetches, 1);
    expect(servers.choices, isEmpty);
    expect(find.textContaining('plain text'), findsOneWidget);
    await _key(tester, right);
    await _key(tester, ok);
    expect(servers.choices, ['42']);
    expect(selected, isTrue);
  });

  testWidgets('double OK and Back during write cannot duplicate or accidentally select', (tester) async {
    store.blocked = Completer<ImportDecision>();
    await start(tester);
    await _key(tester, down);
    await _key(tester, down);
    await tester.sendKeyEvent(ok);
    await tester.pump();
    await tester.sendKeyEvent(ok);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(store.writes, hasLength(1));
    expect(selected, isNull);
    store.blocked!.complete(const ImportedServer('42'));
    await tester.pumpAndSettle();
    expect(find.text('Server added'), findsOneWidget);
    await _key(tester, ok);
    expect(selected, isFalse);
    expect(servers.choices, isEmpty);
    expect(store.writes, hasLength(1));
  });

  testWidgets('duplicate defaults to cancel, copy needs explicit approval', (tester) async {
    store.duplicate = true;
    await start(tester);
    await _tap(tester, 'Add');
    expect(find.text('Office (2)'), findsOneWidget);
    await _key(tester, ok);
    expect(store.writes, isEmpty);
    await _tap(tester, 'Add');
    await _tap(tester, 'Add a copy');
    expect(store.writes.single.$3, 'Office (2)');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(selected, isFalse);
    expect(servers.choices, isEmpty);
    expect(store.writes, hasLength(1));
  });

  testWidgets('missing routes, write failure, selection failure and retry', (tester) async {
    store.options = [];
    await start(tester);
    expect(find.textContaining('Routing profiles are unavailable'), findsOneWidget);
    store.options = [_main];
    await _tap(tester, 'Try again');
    store.fail = true;
    await _tap(tester, 'Add');
    expect(find.textContaining('Could not add'), findsOneWidget);
    expect(find.textContaining('sensitive'), findsNothing);
    store.fail = false;
    await _tap(tester, 'Add');
    servers.fail = true;
    await _tap(tester, 'Set as default');
    expect(find.textContaining('Check the default'), findsOneWidget);
    servers.fail = false;
    await _tap(tester, 'Set as default');
    expect(selected, isTrue);
    expect(store.writes, hasLength(1));
    expect(servers.choices, ['42', '42']);
  });

  testWidgets('identical routing labels are distinguishable and require an explicit choice', (tester) async {
    store.options = [
      _main,
      _other.copyWith(data: _other.data.copyWith(name: RoutingProfileName.custom('Default profile'))),
    ];
    await start(tester, size: const Size(960, 540));
    await _key(tester, ok);
    expect(find.text('#0 · Default profile'), findsOneWidget);
    expect(find.text('#12 · Default profile'), findsOneWidget);
    await _key(tester, down);
    await _key(tester, ok);
    await _key(tester, down);
    await _key(tester, down);
    await _key(tester, ok);
    expect(store.writes.single.$2, '12');
    await _key(tester, ok);
    expect(servers.choices, isEmpty);
  });

  testWidgets('cancelling address selection never opens preview or writes', (tester) async {
    await start(tester, file: 'several.toml');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(selected, isFalse);
    expect(store.writes, isEmpty);
    expect(find.text('Check connection settings'), findsNothing);
  });

  testWidgets('Russian compact layout with larger text and light theme', (tester) async {
    await start(tester, lang: 'ru', size: const Size(800, 450), scale: 1.3, brightness: Brightness.light);
    expect(find.text('Проверьте подключение'), findsOneWidget);
    await _key(tester, down);
    await _key(tester, down);
    await _key(tester, ok);
    expect(find.text('Сервер добавлен'), findsOneWidget);
    await _key(tester, ok);
    expect(selected, isFalse);
  });
}
