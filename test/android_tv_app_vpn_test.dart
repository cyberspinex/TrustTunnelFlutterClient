import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/theme/app_theme.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';
import 'package:trusttunnel/feature/routing/app_vpn/app_vpn_platform.dart';
import 'package:trusttunnel/feature/routing/app_vpn/app_vpn_screen.dart';

const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _right = LogicalKeyboardKey.arrowRight;
const _left = LogicalKeyboardKey.arrowLeft;
const _ok = LogicalKeyboardKey.select;

void main() {
  testWidgets('Mode shows equal-count replacement, cancel is safe, one confirmation submits one revision', (
    tester,
  ) async {
    final screen = _Screen(tester)..selected = ['org.beta'];
    await screen.show();
    await screen.keys([_left, _up, _ok, _down, _down, _ok]);
    expect(find.text('+ org.beta'), findsOneWidget);
    expect(find.text('− org.alpha'), findsOneWidget);
    await screen.keys([_ok]);
    await screen.keys([_down, _down, _down, _down, _down, _ok]);
    expect(find.textContaining('briefly interrupts'), findsOneWidget);
    await screen.keys([_ok]);
    expect(screen.reconnects, isEmpty);
    await screen.keys([_ok, _down, _ok]);
    expect(screen.reconnects, ['0']);
    expect(find.text('Applying rules…'), findsOneWidget);
    expect(find.text('Reconnect now'), findsOneWidget);
    await screen.refresh();
    expect(screen.reconnects, ['0']);
    screen.applied = ['org.beta'];
    screen.appliedRevision = '0';
    await screen.refresh();
    expect(find.text('Applying rules…'), findsNothing);
    expect(find.text('Reconnect now'), findsNothing);
  });

  testWidgets('mode-only changes are shown and a pending apply cannot be repeated', (tester) async {
    final screen = _Screen(tester)
      ..selected = ['org.alpha']
      ..bypass = true;
    await screen.show();
    await screen.openReconnect();
    expect(find.textContaining('Only selected apps use the VPN'), findsWidgets);
    expect(find.textContaining('Selected apps bypass the VPN'), findsWidgets);
    expect(find.text('Packages added · 1'), findsNothing);
    expect(find.text('Packages removed · 1'), findsNothing);
    await screen.keys([_down, _ok]);
    expect(screen.reconnectButton.onPressed, isNull);
    expect(screen.reconnects, ['0']);
    screen.appliedBypass = true;
    screen.appliedRevision = '0';
    await screen.refresh();
    expect(find.text('Reconnect now'), findsNothing);
  });

  testWidgets('a timeout keeps the old applied rule and allows a status refresh without resubmitting', (tester) async {
    final screen = _Screen(tester)..selected = ['org.beta'];
    await screen.show();
    await screen.openReconnect();
    await screen.keys([_down, _ok]);
    expect(screen.reconnectButton.onPressed, isNull);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.text('Applying rules…'), findsNothing);
    expect(find.textContaining('not confirmed'), findsOneWidget);
    await screen.press('Refresh status');
    expect(screen.reconnects, ['0']);
    expect(screen.reconnectButton.onPressed, isNotNull);
  });

  testWidgets('a failed write cannot overwrite another editor on Retry', (tester) async {
    final screen = _Screen(tester)..saveError = 'write';
    await screen.show();
    await screen.keys([_ok]);
    screen.saveError = null;
    screen.writes++;
    screen.selected = ['org.beta'];
    await screen.press('Retry');
    expect(screen.selected, ['org.beta']);
    expect(screen.writes, 1);
    expect(find.textContaining('selection changed'), findsOneWidget);
  });

  testWidgets('a session or rule change during confirmation prevents reconnect', (tester) async {
    final screen = _Screen(tester)..selected = ['org.beta'];
    await screen.show();
    await screen.openReconnect();
    screen.session++;
    await screen.keys([_down, _ok]);
    expect(screen.reconnects, isEmpty);
    expect(find.textContaining('VPN status changed'), findsOneWidget);
    await screen.openReconnect();
    screen.writes++;
    await screen.keys([_down, _ok]);
    expect(screen.reconnects, isEmpty);
    expect(find.textContaining('selection changed'), findsOneWidget);
  });

  testWidgets('missing apps block include, permit empty bypass and validation runs again on confirmation', (
    tester,
  ) async {
    final screen = _Screen(tester)
      ..selected = ['org.removed']
      ..nextCount = 0;
    await screen.show();
    expect(screen.reconnectButton.onPressed, isNull);
    expect(find.textContaining('at least one installed'), findsOneWidget);
    screen.bypass = true;
    screen.writes++;
    await screen.refresh();
    expect(screen.reconnectButton.onPressed, isNotNull);
    expect(find.textContaining('No installed exceptions'), findsOneWidget);
    await screen.openReconnect();
    screen.validationError = 'group';
    await screen.keys([_down, _ok]);
    expect(screen.reconnects, isEmpty);
    expect(screen.reconnectButton.onPressed, isNull);
  });

  testWidgets('write failure keeps the confirmed selection and Retry uses the same revision', (tester) async {
    final screen = _Screen(tester)
      ..selected = ['org.alpha']
      ..saveError = 'write';
    await screen.show();
    await screen.keys([_ok]);
    expect(find.textContaining('Could not save'), findsOneWidget);
    expect(tester.widget<TvButton>(find.widgetWithText(TvButton, 'Alpha')).checkState, TvCheckState.checked);
    screen.saveError = null;
    await screen.press('Retry');
    expect(screen.writes, 1);
    expect(screen.selected, isEmpty);
    expect(screen.reconnects, isEmpty);
    expect(find.textContaining('Could not save'), findsNothing);
  });

  testWidgets('conflicting save reloads the winning rule, never retries over it', (tester) async {
    final screen = _Screen(tester)..saveError = 'changed';
    await screen.show();
    await screen.keys([_ok]);
    expect(find.textContaining('selection changed'), findsOneWidget);
    expect(tester.widget<TvButton>(find.widgetWithText(TvButton, 'Beta')).checkState, TvCheckState.checked);
    expect(find.text('Retry'), findsNothing);
    expect(screen.reconnects, isEmpty);
  });

  testWidgets('unknown applied rules, storage error and a failed reconnect never claim success', (tester) async {
    final screen = _Screen(tester)
      ..applied = null
      ..selected = ['org.beta'];
    await screen.show();
    expect(find.textContaining('rule unknown'), findsOneWidget);
    expect(find.text('Reconnect now'), findsNothing);
    expect(find.textContaining('outside the tunnel'), findsOneWidget);
    screen.storageError = 'version';
    await screen.press('Refresh status');
    expect(find.text('Retry'), findsOneWidget);
    expect(screen.writes, 0);
    screen.storageError = null;
    screen.applied = ['org.alpha'];
    await screen.press('Retry');
    screen.reconnectError = 'operation';
    await screen.openReconnect();
    await screen.keys([_down, _ok]);
    expect(screen.reconnects, ['0']);
    expect(find.textContaining('operation', findRichText: true), findsWidgets);
    expect(find.text('Reconnect now'), findsOneWidget);
    expect(find.text('Applying rules…'), findsNothing);
  });

  testWidgets('one OK saves the focused package, preserves position on refresh and never reconnects', (tester) async {
    final screen = _Screen(tester);
    await screen.show();
    expect(screen.focused, 'org.alpha');
    await screen.keys([_down, _ok]);
    expect(screen.selected, ['org.beta']);
    expect(screen.focused, 'org.beta');
    screen.catalog.insert(0, _app('Aardvark', 'org.a', 5));
    await screen.refresh();
    await screen.keys([_ok]);
    expect(screen.selected, isEmpty);
    expect(screen.focused, 'org.beta');
    expect(screen.writes, 2);
    expect(screen.requests, 2);
  });

  testWidgets('off starts on Mode and changing mode requires OK and retains packages', (tester) async {
    final screen = _Screen(tester)
      ..enabled = false
      ..selected = ['org.beta'];
    await screen.show();
    await screen.keys([_ok, _down, _down]);
    expect(screen.writes, 0);
    await screen.keys([_ok]);
    expect(screen.enabled, isTrue);
    expect(screen.bypass, isTrue);
    expect(screen.selected, ['org.beta']);
    await screen.keys([_ok, _up, _up, _ok]);
    expect(screen.enabled, isFalse);
    expect(screen.selected, ['org.beta']);
  });

  testWidgets('selected filter removes missing packages and advances, then returns to All', (tester) async {
    final screen = _Screen(tester)..selected = ['org.alpha', 'org.beta', 'removed.package'];
    await screen.show();
    await screen.keys([_left, _down, _ok, _right, _ok]);
    expect(screen.focused, 'org.beta');
    expect(find.text('removed.package'), findsOneWidget);
    await screen.keys([_down, _ok]);
    expect(screen.focused, 'org.beta');
    await screen.keys([_ok]);
    expect(screen.selected, isEmpty);
    expect(tester.widget<TvButton>(find.widgetWithText(TvButton, 'All')).focusNode!.hasFocus, isTrue);
  });

  testWidgets('local search finds packages and labels, clears on Back and shows system apps', (tester) async {
    final screen = _Screen(tester);
    await screen.show(scale: 1.3);
    await screen.keys([_left, _down, _down, _ok, _right]);
    expect(screen.focused, 'org.beta');
    await screen.keys([_left, _down]);
    expect(tester.testTextInput.isVisible, isFalse);
    await screen.keys([_ok]);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(find.byType(TextField), 'absent');
    await tester.pumpAndSettle();
    expect(find.text('Clear'), findsOneWidget);
    expect(find.text('Beta'), findsNothing);
    await tester.enterText(find.byType(TextField), 'eTA');
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'ORG.B');
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await screen.keys([_ok]);
    expect(screen.selected, ['org.beta']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Clear'), findsNothing);
    expect(screen.requests, 1);
  });

  testWidgets('partial UID selection requires opening membership and one explicit group decision', (tester) async {
    final screen = _Screen(tester)..selected = ['org.extra'];
    screen.catalog.add(_app('Other label', 'org.extra', 1));
    await screen.show();
    expect(tester.widget<TvButton>(find.widgetWithText(TvButton, 'Alpha')).checkState, TvCheckState.partial);
    await screen.keys([_ok]);
    expect(find.text('org.extra'), findsOneWidget);
    expect(find.text('org.alpha'), findsOneWidget);
    expect(screen.writes, 0);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(screen.writes, 0);
    await screen.keys([_ok]);
    await screen.keys([_down, _down, _ok]);
    expect(screen.selected, unorderedEquals(['org.alpha', 'org.extra']));
    expect(screen.writes, 1);
  });

  testWidgets('a UID membership change while reviewing the group cancels the write', (tester) async {
    final screen = _Screen(tester);
    screen.catalog.add(_app('Extra', 'org.extra', 1));
    await screen.show();
    await screen.keys([_ok]);
    screen.catalog.add(_app('New member', 'org.new', 1));
    await screen.refresh();
    await screen.keys([_down, _ok]);
    expect(screen.writes, 0);
    expect(screen.selected, isEmpty);
    expect(find.textContaining('selection changed'), findsOneWidget);
  });

  testWidgets('a missing label falls back to the package and selection survives a failed refresh', (tester) async {
    final screen = _Screen(tester);
    screen.catalog.add(_app('', 'org.unlabelled', 7));
    await screen.show(initial: 'org.unlabelled');
    expect(screen.focused, 'org.unlabelled');
    await screen.keys([_ok]);
    expect(screen.selected, ['org.unlabelled']);
    screen.fail = true;
    await screen.refresh();
    screen.fail = false;
    await screen.keys([_ok]);
    expect(screen.focused, 'org.unlabelled');
    expect(screen.writes, 1);
    expect(screen.requests, 3);
  });

  testWidgets('a zero-result search can be cleared with the remote without a catalog reload', (tester) async {
    final screen = _Screen(tester);
    await screen.show();
    await screen.keys([_left, _down, _down, _down, _ok]);
    await tester.enterText(find.byType(TextField), 'absent');
    await tester.pumpAndSettle();
    await screen.keys([LogicalKeyboardKey.escape, _down, _ok]);
    expect(find.text('Clear'), findsNothing);
    expect(find.text('Alpha'), findsOneWidget);
    expect(screen.requests, 1);
  });

  testWidgets('letter jump, deep return and remembered package work with a virtual list', (tester) async {
    final screen = _Screen(tester);
    screen.catalog.addAll([
      for (int i = 0; i < 200; i++) _app('Beta $i', 'org.item$i', 20 + i),
      _app('Zulu', 'org.last', 300),
    ]);
    await screen.show(initial: 'org.item150');
    expect(screen.focused, 'org.item150');
    expect(find.text('Beta 150'), findsOneWidget);
    await screen.keys([_right]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(screen.focused, 'org.item150');
    await screen.keys([_right, _right, _ok, _left, _right, _ok]);
    expect(screen.selected, ['org.last']);
    expect(find.text('Zulu'), findsOneWidget);
  });

  testWidgets('Russian TV layout supports long names and group controls at 130% on a compact screen', (tester) async {
    final screen = _Screen(tester)..selected = ['org.extra'];
    screen.catalog.add(_app('Системное приложение с длинным названием', 'org.extra', 1));
    await screen.show(scale: 1.3, size: const Size(640, 360), locale: const Locale('ru'));
    await screen.keys([_ok, _down, _down, _ok]);
    expect(screen.selected, unorderedEquals(['org.alpha', 'org.extra']));
    await screen.keys([_left, _up, _ok]);
    expect(find.text('Выключено'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(screen.writes, 1);
  });

  testWidgets('a failed catalog can be retried without losing saved rules', (tester) async {
    final screen = _Screen(tester)
      ..fail = true
      ..selected = ['org.beta'];
    await screen.show();
    screen.fail = false;
    await screen.keys([_ok]);
    expect(screen.requests, 2);
    expect(screen.selected, ['org.beta']);
    expect(screen.writes, 0);
    expect(screen.focused, 'org.alpha');
  });
}

Map<String, Object> _app(String label, String package, int uid, {bool system = false}) => {
  'label': label,
  'package': package,
  'uid': uid,
  'system': system,
};

class _Screen {
  _Screen(this.tester);
  final WidgetTester tester;
  final catalog = [_app('Alpha', 'org.alpha', 1), _app('Beta', 'org.beta', 2, system: true)];
  List<String> selected = [];
  String? focused;
  bool enabled = true;
  bool bypass = false;
  bool fail = false;
  int requests = 0;
  int writes = 0;
  int session = 1;
  int? nextCount;
  String? validationError;
  String? saveError;
  String? storageError;
  String? reconnectError;
  String appliedRevision = 'old';
  bool appliedBypass = false;
  List<String>? applied = ['org.alpha'];
  final reconnects = <String>[];

  TvButton get reconnectButton => tester.widget<TvButton>(find.widgetWithText(TvButton, 'Reconnect now'));

  Future<void> press(String label) async {
    final button = find.widgetWithText(TvButton, label);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Future<void> openReconnect() => press('Reconnect now');

  Future<void> show({
    double scale = 1,
    String? initial,
    Size size = const Size(960, 540),
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('trusttunnel/app_vpn_changes'), (_) async => null);
    messenger.setMockMethodCallHandler(AppVpnPlatform.methods, (call) async {
      switch (call.method) {
        case 'tvStatus':
          expect((call.arguments as Map<Object?, Object?>)['validateNext'], isTrue);
          return {
            'stage': 'IDLE',
            'connectionRevision': session,
            'nextCount': nextCount ?? selected.length,
            'validationError': validationError,
            'storageError': storageError,
            'rules': storageError != null
                ? null
                : {'enabled': enabled, 'bypass': bypass, 'packages': selected, 'revision': '$writes'},
            'state': 'CONNECTED',
            'applied': applied == null
                ? null
                : {
                    'enabled': true,
                    'bypass': appliedBypass,
                    'packages': applied,
                    'revision': appliedRevision,
                  },
            'effective': applied,
          };
        case 'catalog':
          requests++;
          if (fail) throw PlatformException(code: 'operation');
          return catalog;
        case 'reconnect':
          reconnects.add((call.arguments as Map<Object?, Object?>)['revision'] as String);
          if (reconnectError != null) throw PlatformException(code: reconnectError!);
          return null;
        case 'save':
          if (saveError == 'changed') {
            selected = ['org.beta'];
            writes++;
          }
          if (saveError != null) throw PlatformException(code: saveError!);
          final args = call.arguments as Map<Object?, Object?>;
          expect(args['revision'], '$writes');
          selected = List<String>.from(args['packages'] as List<Object?>);
          enabled = args['enabled'] as bool;
          bypass = args['bypass'] as bool;
          writes++;
          return null;
        default:
          throw StateError('Unexpected command: ${call.method}');
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme(Brightness.dark).data,
        locale: locale,
        localizationsDelegates: Localization.localizationDelegates,
        supportedLocales: Localization.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: TvRemote(child: child!),
        ),
        home: TvLayout(
          child: AppVpnScreen(initialPackage: initial, onPackageFocused: (p) => focused = p),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> keys(List<LogicalKeyboardKey> keys) async {
    for (final key in keys) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
  }

  Future<void> refresh() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  }
}
