import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/error/model/presentation_exception.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/data/model/server.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_home_screen.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope_controller.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope_controller.dart';

void main() {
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

  testWidgets('a clean installation calls the file entry point, while server selection never starts VPN', (
    tester,
  ) async {
    final home = _Home(tester);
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
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(home.servers.selectedServer?.id, 'a');
    expect(home.vpn.starts, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(home.vpn.starts, ['a']);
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
  _Home(this.tester);

  final WidgetTester tester;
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

  Future<void> show({Size size = const Size(960, 540), double textScale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(servers.dispose);
    addTearDown(vpn.dispose);
    addTearDown(errors.dispose);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('trusttunnel/app_vpn'), (_) async => status);
    messenger.setMockMethodCallHandler(const MethodChannel(_events), (_) async => null);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        locale: const Locale('en'),
        localizationsDelegates: Localization.localizationDelegates,
        supportedLocales: Localization.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: TvLayout(
          child: TvHomeScreen(
            vpn: vpn,
            servers: servers,
            operationErrors: errors,
            openServers: () => _open('servers'),
            openAppVpn: () => _open('appVpn'),
            openSettings: () => _open('settings'),
            readProfile: () async => sections.add('file'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> _open(String section) async {
    sections.add(section);
    await nav.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => Scaffold(body: Text('Route: $section'))),
    );
  }

  Future<void> update(Map<String, Object?> values) async {
    status.addAll(values);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _events,
      const StandardMethodCodec().encodeSuccessEnvelope('status'),
      null,
    );
    await tester.pumpAndSettle();
  }

  Future<void> close() => tester.pumpWidget(const SizedBox());
}

class _Vpn extends ChangeNotifier implements VpnScopeController {
  final starts = <String>[];
  int stops = 0;
  @override
  String? activeServerId;
  @override
  VpnState state = VpnState.disconnected;
  @override
  bool get isExitProcessing => false;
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Servers extends ChangeNotifier implements ServersScopeController {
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
  void selectServer(String? serverId, {VoidCallback? onSelected, VoidCallback? onError}) {
    items = [
      for (final server in items)
        server.copyWith(serverData: server.serverData.copyWith(selected: server.id == serverId)),
    ];
    notifyListeners();
    onSelected?.call();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
