import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/logging/enum/logging_level.dart';
import 'package:trusttunnel/common/logging/enum/logging_security_type.dart';
import 'package:trusttunnel/common/theme/app_theme.dart';
import 'package:trusttunnel/common/theme/theme_preference.dart';
import 'package:trusttunnel/data/model/certificate.dart';
import 'package:trusttunnel/data/model/routing_mode.dart';
import 'package:trusttunnel/data/model/routing_profile.dart';
import 'package:trusttunnel/data/model/routing_profile_data.dart';
import 'package:trusttunnel/data/model/server.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/vpn_configuration_log_level.dart';
import 'package:trusttunnel/data/model/vpn_log.dart';
import 'package:trusttunnel/data/model/vpn_protocol.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/data/repository/auto_connect_on_launch_settings_repository.dart';
import 'package:trusttunnel/data/repository/logging_settings_repository.dart';
import 'package:trusttunnel/data/repository/routing_repository.dart';
import 'package:trusttunnel/data/repository/server_repository.dart';
import 'package:trusttunnel/data/repository/settings_repository.dart';
import 'package:trusttunnel/data/repository/vpn_repository.dart';
import 'package:trusttunnel/di/model/dependency_factory.dart';
import 'package:trusttunnel/di/model/repository_factory.dart';
import 'package:trusttunnel/di/model/startup_device_mode.dart';
import 'package:trusttunnel/di/widgets/dependency_scope.dart';
import 'package:trusttunnel/feature/app/app.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';
import 'package:trusttunnel/feature/routing/routing/widgets/scope/routing_scope.dart';
import 'package:trusttunnel/feature/routing/routing_details/model/routing_profile_name.dart';
import 'package:trusttunnel/feature/routing/routing_details/widgets/routing_details_screen_app_bar_action.dart';
import 'package:trusttunnel/feature/server/server_details/widgets/server_details_popup.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope.dart';
import 'package:trusttunnel/feature/settings/app_logging/widgets/scope/app_logging_scope.dart';
import 'package:trusttunnel/feature/settings/excluded_routes/widgets/scope/excluded_routes_scope.dart';
import 'package:trusttunnel/feature/settings/settings/widgets/theme_settings_tile.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope.dart';
import 'package:trusttunnel/widgets/inputs/custom_text_field.dart';

class _Dependencies extends Fake implements DependencyFactory {
  _Dependencies(SharedPreferences prefs) : themePreference = ThemePreference(prefs);
  @override
  final ThemePreference themePreference;
  @override
  final lightThemeData = AppTheme(Brightness.light).data;
  @override
  final darkThemeData = AppTheme(Brightness.dark).data;
  @override
  Future<void> close() async {}
}

// The real scopes and VPN controller read a local profile and routing rules.
// Only storage and the native VPN transport are substituted.
class _Repositories extends Fake
    implements
        RepositoryFactory,
        ServerRepository,
        RoutingRepository,
        LoggingSettingsRepository,
        SettingsRepository,
        AutoConnectOnLaunchSettingsRepository {
  _Repositories({ServerData? profile})
    : servers = [
        Server(
          id: '1',
          serverData: profile ?? const ServerData.empty(name: 'Local fixture', selected: true, routingProfileId: '2'),
        ),
      ];

  final List<Server> servers;
  final writes = <String>[];

  @override
  ServerRepository get serverRepository => this;
  @override
  RoutingRepository get routingRepository => this;
  @override
  LoggingSettingsRepository get loggingSettingsRepository => this;
  @override
  SettingsRepository get settingsRepository => this;
  @override
  AutoConnectOnLaunchSettingsRepository get autoConnectOnLaunchSettingsRepository => this;
  @override
  Future<List<Server>> getAllServers() async => [...servers];
  @override
  Future<Server?> getServerById({required String id}) async => servers.where((server) => server.id == id).firstOrNull;
  @override
  Future<bool> replaceServerIfUnchanged({
    required String id,
    required ServerData expected,
    required ServerData request,
  }) async {
    final index = servers.indexWhere((server) => server.id == id);
    if (index < 0 || servers[index].serverData.copyWith(selected: expected.selected) != expected) return false;
    writes.add('replace');
    final previous = servers[index];
    servers[index] = previous.copyWith(serverData: request.copyWith(selected: previous.serverData.selected));
    return true;
  }

  @override
  Future<Server> addNewServer({required ServerData request}) async {
    writes.add('copy');
    final server = Server(id: '${servers.length + 1}', serverData: request.copyWith(selected: false));
    servers.add(server);
    return server;
  }

  @override
  Future<Certificate?> pickCertificate() async => const Certificate(name: 'fixture.pem', data: 'test certificate');
  @override
  Future<List<RoutingProfile>> getAllProfiles() async => [
    RoutingProfile(
      id: '2',
      data: RoutingProfileData(
        name: RoutingProfileName.custom('Local rules'),
        defaultMode: RoutingMode.vpn,
        bypassRules: const [],
        vpnRules: const [],
      ),
    ),
  ];
  @override
  Future<List<String>> getExcludedRoutes() async => [];
  @override
  Future<LoggingLevel> getLoggingLevel() async => LoggingLevel.defaultLevel;
  @override
  Future<LoggingSecurityType> getSecurityType() async => LoggingSecurityType.stripped;
}

class _NativeVpn extends Fake implements VpnRepository {
  final commands = <String>[];
  final states = StreamController<VpnState>.broadcast();
  VpnState state = VpnState.disconnected;
  String? savedServerId;
  @override
  Future<String?> getSavedVpnProfileServerId() async => savedServerId;
  @override
  Future<void> saveVpnProfileServerId(String serverId) async {
    savedServerId = serverId;
  }

  @override
  Future<Stream<VpnState>> listenToStates() async => states.stream;
  @override
  Future<Stream<VpnLog>> listenToLogs() async => const Stream.empty();
  @override
  Future<VpnState> requestState() async => state;
  @override
  Future<void> start({
    required Server server,
    required RoutingProfile routingProfile,
    required List<String> excludedRoutes,
    required VpnConfigurationLogLevel logLevel,
    bool fallIntoRecovery = false,
  }) async {
    commands.add('start');
    states.add(state = VpnState.connected);
  }

  @override
  Future<void> stop() async {
    commands.add('stop');
    savedServerId = null;
    states.add(state = VpnState.disconnected);
  }

  @override
  Future<void> updateConfiguration({
    required Server server,
    required RoutingProfile routingProfile,
    required List<String> excludedRoutes,
    required VpnConfigurationLogLevel logLevel,
  }) async => commands.add('update');
  @override
  Future<void> deleteConfiguration() async => commands.add('delete');
}

const _field = ValueKey('editable field');

class _Screen extends StatelessWidget {
  const _Screen();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ListView(
      children: [
        ThemeSettingsTile(preference: context.dependencyFactory.themePreference),
        TextButton(
          child: const Text('Edit profile'),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const _Editor())),
        ),
      ],
    ),
  );
}

class _Editor extends StatefulWidget {
  const _Editor();

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  String normalizedValue = 'unsaved profile';

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    body: Column(
      children: [
        CustomTextField(
          key: _field,
          value: normalizedValue,
          maxLines: 3,
          onChanged: (text) {
            final trimmed = text.trim();
            if (normalizedValue != trimmed) setState(() => normalizedValue = trimmed);
          },
        ),
        RoutingDetailsScreenAppBarAction(
          profileName: 'Test profile',
          pickedRoutingMode: RoutingMode.vpn,
          onClearRulesPressed: (_) {},
          onDefaultModePicked: (_, _) {},
        ),
        TextButton(
          child: const Text('Show dialog'),
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(title: Text('Still open')),
          ),
        ),
      ],
    ),
  );
}

class _TvEditorEntry extends StatelessWidget {
  const _TvEditorEntry();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: TextButton(
      onPressed: () async {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => const TvLayout(child: ServerDetailsPopUp(serverId: '1')),
          ),
        );
        if (context.mounted) ServersScope.controllerOf(context, listen: false).fetchServers();
      },
      child: const Text('Open TV editor'),
    ),
  );
}

class _TvEditTest {
  _TvEditTest(this.tester);

  static const initial = ServerData.empty(
    name: 'Local fixture',
    ipAddress: '2001:db8::1',
    domain: 'server.example',
    username: ' test user ',
    password: ' test secret ',
    customSni: 'sni.example',
    dnsServers: ['1.1.1.1', '', '1.1.1.1'],
    clientRandomAuthKey: 'aa55',
    certificate: Certificate(name: 'original.pem', data: 'original certificate'),
    routingProfileId: '2',
    selected: true,
  );

  final WidgetTester tester;
  final repository = _Repositories(profile: initial);
  final native = _NativeVpn();
  int revision = 1;
  int replacementChecks = 0;
  String? rulesError;

  Future<void> start({required bool active}) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('trusttunnel/app_vpn'), (method) async {
      if (method.arguments != null) replacementChecks++;
      return {
        'stage': 'IDLE',
        'state': native.state == VpnState.connected ? 'CONNECTED' : 'DISCONNECTED',
        'connectionRevision': revision,
        'validationError': rulesError,
        'rules': {'enabled': false, 'bypass': false, 'packages': <String>[]},
        'nextCount': 0,
      };
    });
    SharedPreferences.setMockInitialValues({});
    final deps = _Dependencies(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      DependencyScope(
        dependenciesFactory: deps,
        repositoryFactory: repository,
        child: AppLoggingScope(
          child: RoutingScope(
            child: ExcludedRoutesScope(
              child: ServersScope(
                child: VpnScope(
                  vpnRepository: native,
                  appWindowControllerProvider: () => throw UnsupportedError('Android'),
                  child: const App(isAndroidTv: true, home: _TvEditorEntry()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (active) {
      VpnScope.vpnControllerOf(tester.element(find.byType(_TvEditorEntry)), listen: false).connectToServer('1');
      await tester.pumpAndSettle();
      expect(native.state, VpnState.connected);
    }
    native.commands.clear();
    await tester.tap(find.text('Open TV editor'));
    await tester.pumpAndSettle();
  }

  Future<void> tapButton(String label, {bool inDialog = false}) async {
    final button = find.widgetWithText(TvButton, label);
    final target = inDialog ? find.descendant(of: find.byType(AlertDialog), matching: button) : button.first;
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> enter(String label, String value) async {
    await tapButton(label);
    final field = find.byType(TextField);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, value);
    await tester.pumpAndSettle();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await native.states.close();
  }
}

void main() {
  for (final isTv in [true, false]) {
    testWidgets('A1 lifecycle retains mode and sends no extra VPN command: TV=$isTv', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      final messenger = tester.binding.defaultBinaryMessenger;
      const modeChannel = MethodChannel('trusttunnel/device_mode');
      final requests = <Object?>[];
      var modeQueries = 0;
      messenger.setMockMethodCallHandler(modeChannel, (call) async {
        expect(call.method, 'isTelevision');
        modeQueries++;
        return isTv;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') requests.add(call.arguments);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(modeChannel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        tester.platformDispatcher.clearPlatformBrightnessTestValue();
      });
      final mode = await prepareStartupDeviceMode();
      final expected = isTv
          ? ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']
          : ['DeviceOrientation.portraitUp', 'DeviceOrientation.portraitDown'];
      expect(mode.isAndroidTv, isTv);
      expect(requests, [expected]);

      SharedPreferences.setMockInitialValues({});
      final deps = _Dependencies(await SharedPreferences.getInstance());
      final nativeVpn = _NativeVpn();
      await tester.pumpWidget(
        DependencyScope(
          dependenciesFactory: deps,
          repositoryFactory: _Repositories(),
          child: AppLoggingScope(
            child: RoutingScope(
              child: ExcludedRoutesScope(
                child: ServersScope(
                  child: VpnScope(
                    vpnRepository: nativeVpn,
                    appWindowControllerProvider: () => throw UnsupportedError('Android'),
                    child: App(isAndroidTv: mode.isAndroidTv, home: const _Screen()),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final appState = tester.state(find.byType(App));
      final home = tester.element(find.byType(_Screen));
      final vpn = VpnScope.vpnControllerOf(home, listen: false);
      expect(find.byType(TvRemote), isTv ? findsOneWidget : findsNothing);
      final initialCommands = List.of(nativeVpn.commands);
      expect(initialCommands.where((command) => command == 'start' || command == 'stop'), isEmpty);

      // Simulated system UI (picker, Home) and return. Flutter's own widget
      // test binding supplies lifecycle/metrics, not a real Android window.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.view.physicalSize = const Size(540, 960);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(1280, 720);
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 120);
      await tester.pumpAndSettle();
      tester.view.resetViewInsets();
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(App)), same(appState));
      expect(VpnScope.vpnControllerOf(home, listen: false), same(vpn));
      expect(find.byType(TvRemote), isTv ? findsOneWidget : findsNothing);
      expect(modeQueries, 1);
      expect(requests, [expected]);
      expect(nativeVpn.commands, initialCommands);

      await tester.pumpWidget(const SizedBox());
      await nativeVpn.states.close();
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  for (final width in [390.0, 1024.0]) {
    testWidgets('Android theme, navigation, and VPN stay independent at width $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dispatcher = tester.platformDispatcher;
      dispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      SharedPreferences.setMockInitialValues({});
      final deps = _Dependencies(await SharedPreferences.getInstance());
      final nativeVpn = _NativeVpn();
      await tester.pumpWidget(
        DependencyScope(
          dependenciesFactory: deps,
          repositoryFactory: _Repositories(),
          child: AppLoggingScope(
            child: RoutingScope(
              child: ExcludedRoutesScope(
                child: ServersScope(
                  child: VpnScope(
                    vpnRepository: nativeVpn,
                    appWindowControllerProvider: () => throw UnsupportedError('Android'),
                    child: const App(home: _Screen()),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final home = tester.element(find.byType(_Screen));
      final vpn = VpnScope.vpnControllerOf(home, listen: false);
      final startup = List.of(nativeVpn.commands);
      Future<void> choose(String label) async {
        await tester.tap(find.byType(ThemeSettingsTile));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(RadioListTile<ThemeMode>, label));
        await tester.pumpAndSettle();
      }

      await choose('Dark');
      expect(Theme.of(home).brightness, Brightness.dark);
      expect(nativeVpn.commands, startup);
      expect(vpn.state, VpnState.disconnected);
      vpn.connectToServer('1');
      await tester.pumpAndSettle();
      expect(nativeVpn.commands.last, 'start');
      expect(vpn.state, VpnState.connected);
      final connected = List.of(nativeVpn.commands);
      await choose('Light');
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(Theme.of(home).brightness, Brightness.light);
      await choose('System');
      expect(Theme.of(home).brightness, Brightness.dark);
      await tester.tap(find.text('Edit profile'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(_field), 'unsaved profile\n');
      await tester.tap(find.text('Show dialog'));
      await tester.pumpAndSettle();
      dispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(find.text('Still open'))).brightness, Brightness.light);
      Navigator.of(tester.element(find.text('Still open'))).pop();
      await tester.pumpAndSettle();
      expect(find.text('unsaved profile\n'), findsOneWidget);
      await tester.tap(find.byType(RoutingDetailsScreenAppBarAction));
      await tester.pumpAndSettle();
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      final deleteLabel = find.text('Delete all rules');
      final deleteText = tester.widget<Text>(deleteLabel);
      expect(deleteText.style!.color, tester.element(deleteLabel).colors.error);
      Navigator.of(tester.element(deleteLabel)).pop();
      await tester.pumpAndSettle();
      expect(vpn.state, VpnState.connected);
      expect(vpn.activeServerId, '1');
      expect(nativeVpn.commands, connected);
      expect(VpnScope.vpnControllerOf(home, listen: false), same(vpn));
      vpn.disconnect();
      await tester.pumpAndSettle();
      expect(nativeVpn.commands.last, 'stop');
      expect(vpn.state, VpnState.disconnected);
      await tester.pumpWidget(const SizedBox());
      await nativeVpn.states.close();
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('the TV editor separates the IPv6 endpoint and focuses an invalid port', (tester) async {
    final harness = _TvEditTest(tester);
    await harness.start(active: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await harness.enter('Port', '70000');
    await harness.tapButton('Save');
    expect(harness.repository.writes, isEmpty);
    expect(find.text('Enter a port from 1 to 65535.'), findsWidgets);
    expect(
      tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Port')).focusNode!.hasPrimaryFocus,
      isTrue,
    );
    await harness.enter('Port', '8443');
    await harness.tapButton('Save');
    expect(harness.repository.writes, ['replace']);
    expect(harness.repository.servers.single.serverData, _TvEditTest.initial.copyWith(ipAddress: '[2001:db8::1]:8443'));
    expect(harness.native.commands.where((command) => command == 'start' || command == 'stop'), isEmpty);
    await harness.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('confirming the active TV edit saves once and submits one native restart', (tester) async {
    final harness = _TvEditTest(tester);
    await harness.start(active: true);
    await harness.enter('Port', '8443');
    await harness.tapButton('Save');
    expect(harness.repository.writes, isEmpty);
    final cancel = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(OutlinedButton, 'Cancel'),
    );
    expect(tester.widget<OutlinedButton>(cancel).autofocus, isTrue);
    await harness.tapButton('Save and reconnect', inDialog: true);
    expect(harness.replacementChecks, 1);
    expect(harness.repository.writes, ['replace']);
    expect(harness.native.commands.where((command) => command == 'start' || command == 'stop'), ['stop', 'start']);
    expect(harness.native.state, VpnState.connected);
    await harness.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('the active edit is rechecked and saving a copy preserves the session and original', (tester) async {
    final harness = _TvEditTest(tester);
    await harness.start(active: true);
    await harness.enter('Port', '8443');
    await harness.tapButton('Save');
    await harness.tapButton('Cancel', inDialog: true);
    expect(harness.repository.writes, isEmpty);
    expect(harness.native.commands, isEmpty);
    await harness.tapButton('Save');
    harness.revision++;
    await harness.tapButton('Save and reconnect', inDialog: true);
    expect(find.text('The VPN status changed. Check it and try again.'), findsOneWidget);
    expect(harness.repository.writes, isEmpty);
    expect(harness.native.commands, isEmpty);
    harness.rulesError = 'empty';
    await harness.tapButton('Save');
    await harness.tapButton('Save and reconnect', inDialog: true);
    expect(find.text('Select at least one installed app before connecting.'), findsOneWidget);
    expect(harness.repository.writes, isEmpty);
    expect(harness.native.commands, isEmpty);
    await harness.tapButton('Save');
    await harness.tapButton('Save a copy', inDialog: true);
    expect(harness.repository.writes, ['copy']);
    final servers = harness.repository.servers;
    expect(servers.first.serverData, _TvEditTest.initial);
    expect(servers.last.serverData.selected, isFalse);
    expect(servers.last.serverData.name, isNot(servers.first.serverData.name));
    expect(servers.last.serverData.ipAddress, '[2001:db8::1]:8443');
    expect(harness.native.commands, isEmpty);
    await harness.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('the TV editor masks credentials and supports certificate replacement', (tester) async {
    final harness = _TvEditTest(tester);
    await harness.start(active: false);
    await harness.tapButton('Protocol');
    await harness.tapButton('QUIC');
    await harness.tapButton('Advanced');
    await harness.tapButton('Password');
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await harness.tapButton('Client Random, hex sequence');
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await harness.tapButton('Self-signed certificate, PEM file');
    await harness.tapButton('Choose certificate file');
    await harness.tapButton('Save');
    expect(harness.repository.writes, ['replace']);
    expect(harness.repository.servers.single.serverData.certificate?.name, 'fixture.pem');
    expect(harness.repository.servers.single.serverData.vpnProtocol, VpnProtocol.quic);
    expect(harness.repository.servers.single.serverData.password, _TvEditTest.initial.password);
    await harness.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('the TV editor does not overwrite a concurrent change to the original profile', (tester) async {
    final harness = _TvEditTest(tester);
    await harness.start(active: true);
    await harness.enter('Port', '8443');
    await harness.tapButton('Save');
    final external = _TvEditTest.initial.copyWith(domain: 'updated.example');
    harness.repository.servers[0] = harness.repository.servers.first.copyWith(serverData: external);
    await harness.tapButton('Save and reconnect', inDialog: true);
    expect(find.text('This profile changed or was removed. Reopen it before replacing it.'), findsOneWidget);
    expect(harness.repository.servers.single.serverData, external);
    expect(harness.repository.writes, isEmpty);
    expect(harness.native.commands, isEmpty);
    await harness.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
