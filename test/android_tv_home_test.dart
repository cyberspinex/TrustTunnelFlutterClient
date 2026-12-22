import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/error/model/presentation_exception.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/router/app_routes.dart';
import 'package:trusttunnel/common/theme/app_theme.dart';
import 'package:trusttunnel/data/model/routing_mode.dart';
import 'package:trusttunnel/data/model/routing_profile.dart';
import 'package:trusttunnel/data/model/routing_profile_data.dart';
import 'package:trusttunnel/data/model/server.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/feature/navigation/widgets/navigation_route_observer.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_home_screen.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_profile_import.dart';
import 'package:trusttunnel/feature/routing/routing_details/model/routing_profile_name.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope_controller.dart';
import 'package:trusttunnel/feature/server/servers/widget/tv_servers_screen.dart';
import 'package:trusttunnel/feature/server/transfer/profile_file_reader.dart';
import 'package:trusttunnel/feature/server/transfer/profile_import_store.dart';
import 'package:trusttunnel/feature/server/transfer/profile_preview.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope_controller.dart';

void main() {
  testWidgets('empty TV home reads a profile and waits for a new OK after choosing the default', (tester) async {
    final home = _Home(tester, realServers: true, importFiles: true);
    home.servers.items = [];
    await home.show();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.fileCalls, ['takeExternal', 'open']);
    expect(find.text('Check connection settings'), findsOneWidget);
    expect(home.servers.items, isEmpty);
    await home.confirmImport(select: true);
    expect(home.servers.selectedServer?.id, 'imported');
    expect(home.vpn.starts, isEmpty);
    expect(home.importer.primaryFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, ['imported']);
    await home.close();
  });

  testWidgets('TV list restores the file action on picker cancel, preview Back and keep current', (tester) async {
    final home = _Home(tester, realServers: true, importFiles: true)..connected();
    home.cancelPicker = true;
    await home.show();
    await home.focusFile();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.servers.items, hasLength(2));
    home.cancelPicker = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Check connection settings'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(home.servers.items, hasLength(2));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await home.confirmImport(select: false);
    expect(home.servers.selectedServer?.id, 'a');
    expect(find.widgetWithText(TvButton, 'Тест · 03'), findsOneWidget);
    expect(find.text('Save to file'), findsNothing);
    expect(home.vpn.stops, 0);
    expect(home.vpn.starts, isEmpty);
    home.cancelPicker = true;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.fileCalls.where((method) => method == 'open'), hasLength(4));
    await home.close();
  });

  testWidgets('importing from TV list changes the next server without restarting the active one', (tester) async {
    final home = _Home(tester, realServers: true, importFiles: true)..connected();
    await home.show();
    await home.focusFile();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await home.confirmImport(select: true);
    expect(find.byType(TvServersScreen), findsNothing);
    expect(home.importer.primaryFocus.hasPrimaryFocus, isTrue);
    expect(find.text('Server A'), findsOneWidget);
    expect(find.text('Next connection · Тест · 03'), findsOneWidget);
    expect(home.vpn.activeServerId, 'a');
    expect(home.vpn.stops, 0);
    expect(home.vpn.starts, isEmpty);
    await home.close();
  });

  testWidgets('cold VIEW reaches preview without opening picker or starting VPN', (tester) async {
    final home = _Home(tester, realServers: true, importFiles: true)..external = true;
    await home.show();
    expect(home.fileCalls, ['takeExternal']);
    expect(find.text('Check connection settings'), findsOneWidget);
    await home.confirmImport(select: true);
    expect(home.importer.primaryFocus.hasPrimaryFocus, isTrue);
    expect(home.servers.selectedServer?.id, 'imported');
    expect(home.vpn.starts, isEmpty);
    await home.close();
  });

  testWidgets('a launcher release does not connect, and one fresh OK submits exactly one start', (tester) async {
    final home = _Home(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await home.show();
    expect(tester.getSize(find.widgetWithText(TvButton, 'Connect')), const Size(440, 112));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, isEmpty);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, isEmpty);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, ['a']);
    await home.update({'stage': 'PERMISSION', 'connectionRevision': 2});
    expect(find.text('Waiting for Android VPN permission'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, ['a']);

    await home.update({'stage': 'IDLE', 'connectionRevision': 3, 'connectionError': 'permissionDenied'});
    expect(find.text('Android VPN permission was declined.'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, ['a', 'a']);
    await home.close();
  });

  testWidgets('arrow map uses the center menu and restores its focus on return', (tester) async {
    final home = _Home(tester);
    await home.show();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, 'App VPN'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(_focused(tester, 'Servers'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, 'Settings'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.sections, ['settings']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_focused(tester, 'Settings'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, ['a']);
    await home.close();
  });

  testWidgets('an invalid saved rule and another selected server cannot prevent stopping the active tunnel', (
    tester,
  ) async {
    final home = _Home(tester);
    home.servers.selectServer('b');
    home.vpn.state = VpnState.connected;
    home.vpn.activeServerId = 'a';
    home.status.addAll({
      'state': 'CONNECTED',
      'applied': _rules(['net.example.old']),
      'effective': ['net.example.old'],
      'rules': _rules(['net.example.new']),
      'validationError': 'empty',
    });
    await home.show();
    expect(find.text('Server A'), findsOneWidget);
    expect(find.text('Next connection · Server B'), findsOneWidget);
    expect(find.textContaining('Only selected apps use the VPN · 1'), findsOneWidget);
    expect(find.text('Changes saved for the next connection'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.stops, 1);
    expect(home.vpn.starts, isEmpty);
    await home.update({'stage': 'STOPPING', 'connectionRevision': 2});
    expect(find.text('Disconnecting…'), findsWidgets);
    await home.update({'stage': 'IDLE', 'connectionRevision': 3, 'connectionError': 'stopFailed'});
    expect(find.text('VPN connected'), findsOneWidget);
    expect(find.text('Could not stop the VPN. The session may still be active.'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.stops, 2);
    await home.close();
  });

  testWidgets('unknown state checks again and an empty effective selection opens App VPN', (tester) async {
    final home = _Home(tester);
    home.status['state'] = null;
    await home.show();
    expect(find.text('VPN status unknown'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.vpn.starts, isEmpty);
    await home.update({
      'state': 'DISCONNECTED',
      'validationError': 'empty',
      'rules': _rules(['net.example.removed']),
    });
    expect(find.text('Select at least one installed app before connecting.'), findsOneWidget);
    expect(find.widgetWithText(TvButton, 'Choose apps'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.sections, ['appVpn']);
    expect(home.vpn.starts, isEmpty);
    await home.close();
  });

  testWidgets('an unvalidated rule or zero installed allowed packages cannot start the TV tunnel', (tester) async {
    final home = _Home(tester);
    home.status['rules'] = _rules(['net.example.removed']);
    home.status['nextCount'] = null;
    await home.show();
    expect(find.widgetWithText(TvButton, 'Choose apps'), findsOneWidget);
    await home.update({'nextCount': 0});
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.vpn.starts, isEmpty);
    expect(home.sections, ['appVpn']);
    await home.close();
  });

  testWidgets('a clean installation calls the file entry point, while server selection never starts VPN', (
    tester,
  ) async {
    final home = _Home(tester, realServers: true);
    home.servers.items = [];
    await home.show();
    expect(find.widgetWithText(TvButton, 'Read from file'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.sections, ['file']);

    home.servers.items = [
      Server(
        id: 'a',
        serverData: const ServerData.empty(name: 'Server A'),
      ),
    ];
    home.servers.selectServer(null);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TvButton, 'Server A'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TvButton, 'Set as default'));
    await tester.pumpAndSettle();
    expect(home.servers.selectedServer?.id, 'a');
    expect(home.vpn.starts, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, ['a']);
    await home.close();
  });

  testWidgets('choosing B from the server list keeps A connected and focuses the home action', (tester) async {
    final home = _Home(tester, realServers: true)..connected();
    await home.show();
    await home.card('Server B');
    expect(find.textContaining('Current server · Server A'), findsOneWidget);
    expect(find.textContaining('Next connection · Server A'), findsOneWidget);
    await tester.tap(find.widgetWithText(TvButton, 'Set as default'));
    await tester.pumpAndSettle();
    expect(home.servers.selectedServer?.id, 'b');
    expect(home.vpn.starts, isEmpty);
    expect(home.vpn.stops, 0);
    expect(find.text('Server A'), findsOneWidget);
    expect(find.text('Next connection · Server B'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.stops, 1);
    await home.close();
  });

  testWidgets('confirmed switching waits for a successful stop and preserves the explicit default', (tester) async {
    final home = _Home(tester, realServers: true)..connected();
    await home.show();
    await home.card('Server B');
    await tester.tap(find.widgetWithText(TvButton, 'Switch to Server B'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Cancel')).autofocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.vpn.guardedStops, isEmpty);
    await tester.tap(find.widgetWithText(TvButton, 'Switch to Server B'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TvButton, 'Switch to Server B'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(home.vpn.guardedStops, ['a']);
    expect(home.vpn.starts, isEmpty);
    await home.update({'stage': 'STOPPING', 'connectionRevision': 2}, settle: false);
    expect(home.vpn.starts, isEmpty);
    home.vpn.setStateForTest(VpnState.disconnected);
    await home.update({'stage': 'IDLE', 'state': 'DISCONNECTED', 'connectionRevision': 3});
    expect(home.vpn.starts, ['b']);
    expect(home.servers.selectedServer?.id, 'a');
    await home.close();
  });

  testWidgets('the list exposes the file entry and copying a server leaves the tunnel and default alone', (
    tester,
  ) async {
    final home = _Home(tester, realServers: true)..connected();
    await home.show();
    await tester.tap(find.widgetWithText(TvButton, 'Servers'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TvButton, 'Read from file'));
    await tester.pumpAndSettle();
    expect(home.sections, ['file']);
    await tester.tap(find.widgetWithText(TvButton, 'Server A'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TvButton, 'Duplicate'));
    await tester.pumpAndSettle();
    expect(home.servers.duplicated, ['a']);
    expect(home.servers.selectedServer?.id, 'a');
    expect(home.vpn.guardedStops, isEmpty);
    expect(home.vpn.starts, isEmpty);
    expect(find.text('Server duplicated'), findsOneWidget);
    await home.close();
  });

  testWidgets('a failed switch stop never submits B and still shows the active server', (tester) async {
    final home = _Home(tester, realServers: true)..connected();
    await home.show();
    await home.card('Server B');
    await tester.tap(find.widgetWithText(TvButton, 'Switch to Server B'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TvButton, 'Switch to Server B'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await home.update({'connectionError': 'stopFailed', 'connectionRevision': 3});
    expect(home.vpn.guardedStops, ['a']);
    expect(home.vpn.starts, isEmpty);
    expect(find.textContaining('Current server · Server A'), findsOneWidget);
    expect(find.text('Could not stop the VPN. The session may still be active.'), findsWidgets);
    await home.close();
  });

  testWidgets('deletion requires an inactive server even if it becomes active during confirmation', (tester) async {
    final home = _Home(tester, realServers: true)..connected();
    await home.show();
    await home.card('Server A');
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Delete')).onPressed, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TvButton, 'Server B'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TvButton, 'Delete'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Cancel')).autofocus, isTrue);
    home.vpn.activeServerId = 'b';
    await home.update({'connectionRevision': 2}, settle: false);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TvButton, 'Delete')));
    await tester.pumpAndSettle();
    expect(home.servers.deleted, isEmpty);
    expect(home.vpn.guardedStops, isEmpty);
    expect(find.textContaining('Current server · Server B'), findsOneWidget);
    await home.close();
  });

  testWidgets('an unknown active server disables deleting profiles, and a stopped server can be deleted', (
    tester,
  ) async {
    final home = _Home(tester, realServers: true)..connected(id: null);
    await home.show();
    await home.card('Server A');
    expect(find.textContaining('Current server · Unknown server'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Delete')).onPressed, isNull);
    home.vpn.setStateForTest(VpnState.disconnected);
    await home.update({'stage': 'IDLE', 'state': 'DISCONNECTED', 'connectionRevision': 2});
    await tester.tap(find.widgetWithText(TvButton, 'Delete'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TvButton, 'Delete')));
    await tester.pumpAndSettle();
    expect(home.servers.deleted, ['a']);
    expect(home.servers.selectedServer, isNull);
    expect(find.widgetWithText(TvButton, 'Server B'), findsOneWidget);
    await home.close();
  });

  testWidgets('the VPN action and every menu entry fit on a compact TV with large text', (tester) async {
    final home = _Home(tester);
    home.servers.items = [
      Server(
        id: 'a',
        serverData: const ServerData.empty(
          name: 'A very long profile name that should retain its ending, Helsinki 02',
          selected: true,
        ),
      ),
    ];
    await home.show(size: const Size(640, 360), textScale: 1.3);
    final action = tester.getRect(find.widgetWithText(TvButton, 'Connect'));
    expect(action.width, 360);
    expect(action.height, greaterThanOrEqualTo(96));
    for (final section in ['Servers', 'App VPN', 'Settings']) {
      final rect = tester.getRect(find.widgetWithText(TvButton, section));
      expect(rect.top, greaterThanOrEqualTo(action.bottom));
      expect(rect.bottom, lessThanOrEqualTo(342));
    }
    expect(tester.takeException(), isNull);
    await home.close();
  });
}

bool _focused(WidgetTester tester, String label) =>
    tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label)).focusNode!.hasPrimaryFocus;

Map<String, Object?> _rules(List<String> packages) => {
  'enabled': packages.isNotEmpty,
  'bypass': false,
  'packages': packages,
};

class _Home {
  _Home(this.tester, {this.realServers = false, this.importFiles = false});

  final bool importFiles;
  bool cancelPicker = false;
  bool external = false;
  final fileCalls = <String>[];
  final routes = NavigationRouteObserver(onTopRouteChanged: (_) {});
  late final importer = TvProfileImport(
    routes,
    preview: (context, result) => showProfilePreview(context, result, store: _ImportStore(servers), servers: servers),
  );

  Future<void> readFile() async {
    if (!importFiles) {
      sections.add('file');
      return;
    }
    await importer.pick(nav.currentContext!);
  }

  Future<void> focusFile() async {
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    for (var i = 0; i < servers.items.length; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
  }

  Future<void> confirmImport({required bool select}) async {
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Server added'), findsOneWidget);
    await tester.tap(find.text(select ? 'Set as default' : 'Keep current settings'));
    await tester.pumpAndSettle();
  }

  final WidgetTester tester;
  final bool realServers;
  final vpn = _Vpn();
  final servers = _Servers();
  final errors = ChangeNotifier();
  final nav = GlobalKey<NavigatorState>();
  final sections = <String>[];
  final status = <String, Object?>{
    'state': 'DISCONNECTED',
    'stage': 'IDLE',
    'connectionRevision': 1,
    'rules': _rules([]),
    'nextCount': 0,
  };
  static const _events = 'trusttunnel/app_vpn_changes';

  void connected({String? id = 'a'}) {
    vpn.state = VpnState.connected;
    vpn.activeServerId = id;
    status.addAll({'state': 'CONNECTED', 'applied': _rules([]), 'effective': []});
  }

  Future<void> show({Size size = const Size(960, 540), double textScale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(servers.dispose);
    addTearDown(vpn.dispose);
    addTearDown(errors.dispose);
    addTearDown(importer.dispose);
    final messenger = tester.binding.defaultBinaryMessenger;
    if (importFiles) {
      messenger.setMockMethodCallHandler(ProfileFileReader.channel, (call) async {
        fileCalls.add(call.method);
        if (call.method == 'takeExternal' && !external) return {'status': 'none'};
        if (cancelPicker) return {'status': 'cancelled'};
        external = false;
        return {'status': 'read', 'bytes': File('test/fixtures/transfer/single.toml').readAsBytesSync()};
      });
    }
    messenger.setMockMethodCallHandler(const MethodChannel('trusttunnel/app_vpn'), (_) async => status);
    messenger.setMockMethodCallHandler(const MethodChannel(_events), (_) async => null);
    final home = TvLayout(
      child: TvHomeScreen(
        primaryFocus: importer.primaryFocus,
        vpn: vpn,
        servers: servers,
        operationErrors: errors,
        openServers: realServers ? _openRealServers : () => _open('servers'),
        openAppVpn: () => _open('appVpn'),
        openSettings: () => _open('settings'),
        readProfile: readFile,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: importFiles ? null : nav,
        theme: realServers ? AppTheme(Brightness.light).data : null,
        locale: const Locale('en'),
        localizationsDelegates: Localization.localizationDelegates,
        supportedLocales: Localization.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: importFiles
            ? Navigator(
                key: nav,
                observers: [routes],
                onGenerateInitialRoutes: (_, _) => [
                  MaterialPageRoute<void>(settings: AppRoutes.tvHome.settings, builder: (_) => home),
                ],
              )
            : home,
      ),
    );
    if (importFiles) importer.attach(nav.currentContext!);
    await tester.pumpAndSettle();
  }

  Future<void> _open(String section) async {
    sections.add(section);
    await nav.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => Scaffold(body: Text('Route: $section'))),
    );
  }

  Future<void> _openRealServers() async {
    await nav.currentState!.push<void>(
      MaterialPageRoute(
        settings: AppRoutes.servers.settings,
        builder: (_) => TvLayout(
          child: TvServersScreen(
            servers: servers,
            vpn: vpn,
            operationErrors: errors,
            readProfile: readFile,
          ),
        ),
      ),
    );
  }

  Future<void> card(String label) async {
    await tester.tap(find.widgetWithText(TvButton, 'Servers'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TvButton, label));
    await tester.pumpAndSettle();
  }

  Future<void> update(Map<String, Object?> values, {bool settle = true}) async {
    status.addAll(values);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _events,
      const StandardMethodCodec().encodeSuccessEnvelope('status'),
      null,
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Future<void> close() => tester.pumpWidget(const SizedBox());
}

class _Vpn extends ChangeNotifier implements VpnScopeController {
  final starts = <String>[];
  final guardedStops = <String>[];
  int stops = 0;
  @override
  String? activeServerId;
  @override
  VpnState state = VpnState.disconnected;
  @override
  bool get isExitProcessing => false;
  @override
  bool get isChangingSession => false;
  @override
  Listenable get configurationChanges => this;
  @override
  bool get isConfigurationLoading => false;
  @override
  bool canStartUsing(String serverId) => true;
  @override
  void connectToServer(
    String serverId, {
    bool isFromAutomaticLaunch = false,
    bool fallIntoRecovery = false,
    bool onlyIfIdle = false,
  }) {
    expect(onlyIfIdle, isTrue);
    starts.add(serverId);
  }

  @override
  void disconnect() => stops++;
  @override
  Future<bool> disconnectFromServer(String serverId, {bool retryFailedStop = false}) async {
    if (activeServerId != serverId) return false;
    guardedStops.add(serverId);
    return true;
  }

  void setStateForTest(VpnState value) {
    state = value;
    if (value == VpnState.disconnected) activeServerId = null;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Servers extends ChangeNotifier implements ServersScopeController {
  final deleted = <String>[];
  final duplicated = <String>[];
  List<Server> items = [
    Server(
      id: 'a',
      serverData: const ServerData.empty(name: 'Server A', selected: true),
    ),
    Server(
      id: 'b',
      serverData: const ServerData.empty(name: 'Server B'),
    ),
  ];
  @override
  List<Server> get servers => items;
  @override
  Server? get selectedServer => items.where((server) => server.serverData.selected).firstOrNull;
  @override
  PresentationException? get error => null;
  @override
  bool get loading => false;
  @override
  VoidCallback get fetchServers => () {
    final added = pending;
    if (added == null) return;
    items = [...items, added];
    pending = null;
    notifyListeners();
  };
  Server? pending;
  @override
  void Function({
    required String serverId,
    required String Function(String, int) numberedName,
    ValueChanged<Server>? onDuplicated,
    VoidCallback? onError,
  })
  get duplicateServer =>
      ({
        required serverId,
        required numberedName,
        onDuplicated,
        onError,
      }) {
        duplicated.add(serverId);
        final source = items.firstWhere((server) => server.id == serverId);
        final copy = source.copyWith(
          id: 'copy',
          serverData: source.serverData.copyWith(name: numberedName(source.serverData.name, 0), selected: false),
        );
        items = [...items, copy];
        notifyListeners();
        onDuplicated?.call(copy);
      };
  @override
  void selectServer(String? serverId, {VoidCallback? onSelected, VoidCallback? onError}) {
    items = [
      for (final server in items)
        server.copyWith(serverData: server.serverData.copyWith(selected: server.id == serverId)),
    ];
    notifyListeners();
    onSelected?.call();
  }

  @override
  Future<bool> deleteServer({required String serverId, required Future<bool> Function() canDelete}) async {
    if (!await canDelete()) return false;
    deleted.add(serverId);
    items = items.where((server) => server.id != serverId).toList();
    notifyListeners();
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ImportStore extends Fake implements ProfileImportStore {
  _ImportStore(this.listController);
  final _Servers listController;

  @override
  Future<List<RoutingProfile>> profiles() async => [
    RoutingProfile(
      id: '0',
      data: const RoutingProfileData(
        name: RoutingProfileName.defaultProfile(),
        defaultMode: RoutingMode.vpn,
        bypassRules: [],
        vpnRules: [],
      ),
    ),
  ];

  @override
  Future<ImportDecision> add(TransferPreview preview, RoutingProfile route, {String? confirmedCopy}) async {
    listController.pending = Server(
      id: 'imported',
      serverData: preview.server.copyWith(routingProfileId: route.id),
    );
    return const ImportedServer('imported');
  }
}
