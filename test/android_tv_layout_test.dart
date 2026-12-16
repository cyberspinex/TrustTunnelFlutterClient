import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';

void main() {
  const layoutKey = ValueKey('tvLayoutContent');
  const actionKey = ValueKey('vpnAction');
  const appRowKey = ValueKey('appRow');

  for (final (physicalSize, pixelRatio, compact) in [
    (const Size(1280, 720), 4 / 3, false),
    (const Size(1920, 1080), 2.0, false),
    (const Size(1280, 720), 2.0, true),
  ]) {
    for (final scale in [1.0, 1.3]) {
      for (final mode in ThemeMode.values) {
        testWidgets('$physicalSize at DPR $pixelRatio, text $scale, theme $mode', (tester) async {
          tester.view.physicalSize = physicalSize;
          tester.view.devicePixelRatio = pixelRatio;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _app(
              mode: mode,
              scale: scale,
              padding: const EdgeInsets.fromLTRB(12, 8, 24, 16),
              child: Scaffold(
                key: layoutKey,
                body: ListView(
                  children: [
                    Center(
                      child: TvButton(key: actionKey, label: 'Подключиться', primary: true, onPressed: () {}),
                    ),
                    const TvStatus(label: 'Сеть доступна', icon: Icons.check_circle_outline),
                    TvButton(
                      key: appRowKey,
                      label: 'Приложение с длинным названием в списке',
                      detail: 'net.example.long.package.identifier.for.television',
                      checkState: TvCheckState.checked,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          );

          final size = physicalSize / pixelRatio;
          final bounds = tester.getRect(find.byKey(layoutKey));
          expect(bounds.left, closeTo(size.width * .05 + 12, 0.01));
          expect(bounds.top, closeTo(size.height * .05 + 8, 0.01));
          expect(size.width - bounds.right, closeTo(size.width * .05 + 24, 0.01));
          expect(size.height - bounds.bottom, closeTo(size.height * .05 + 16, 0.01));

          final button = tester.getSize(find.byKey(actionKey));
          expect(button.width, closeTo(compact ? 360 : 440, 0.01));
          expect(button.height, greaterThanOrEqualTo(compact ? 96 : 112));
          expect(tester.getSize(find.byKey(appRowKey)).height, greaterThanOrEqualTo(64));
          expect(find.byIcon(Icons.check_box), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('a long title retains its distinguishing ending and full accessibility label', (tester) async {
    const name = 'Очень длинное название подключения для конференций между офисами \u2014 Хельсинки-02';
    await tester.pumpWidget(
      _app(
        scale: 1.3,
        child: const Center(child: SizedBox(width: 350, child: TvConnectionTitle(name))),
      ),
    );
    final text = tester.widget<Text>(find.descendant(of: find.byType(TvConnectionTitle), matching: find.byType(Text)));
    expect(text.data, contains('…'));
    expect(text.data, endsWith('-02'));
    expect(text.semanticsLabel, name);
    expect(text.maxLines, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('focus, selection, partial selection and unavailability have distinct cues', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final mode = ValueNotifier(ThemeMode.light);
    addTearDown(mode.dispose);
    var activations = 0;
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: mode,
        builder: (_, mode, _) => _app(
          mode: mode,
          child: Column(
            children: [
              TvButton(
                label: 'Servers',
                focusNode: focus,
                selected: true,
                onPressed: () => activations++,
              ),
              TvButton(
                label: 'Shared UID',
                checkState: TvCheckState.partial,
                onPressed: () {},
              ),
              const TvButton(label: 'Unavailable', onPressed: null),
            ],
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    final control = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Servers'));
    final style = control.style!;
    expect(style.side!.resolve({WidgetState.focused})!.width, 3);
    expect(style.side!.resolve({WidgetState.focused})!.color, isNot(Colors.transparent));
    expect(style.side!.resolve({})!.color, Colors.transparent);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(find.byIcon(Icons.indeterminate_check_box), findsOneWidget);
    expect(find.byIcon(Icons.block_outlined), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Unavailable')).onPressed, isNull);
    await tester.tap(find.text('Unavailable'));
    expect(activations, 0);
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(activations, 1);
    mode.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
  });
}

Widget _app({
  required Widget child,
  ThemeMode mode = ThemeMode.light,
  double scale = 1,
  EdgeInsets padding = EdgeInsets.zero,
}) => MaterialApp(
  theme: ThemeData.light(),
  darkTheme: ThemeData.dark(),
  themeMode: mode,
  home: TvLayout(child: child),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), padding: padding),
    child: child!,
  ),
);
