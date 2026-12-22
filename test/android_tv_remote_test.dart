import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/theme/theme_preference.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';
import 'package:trusttunnel/feature/settings/settings/widgets/theme_settings_tile.dart';
import 'package:trusttunnel/widgets/inputs/custom_text_field.dart';

void main() {
  testWidgets('the remote opens a modal once and returns to the invoking control', (tester) async {
    final opener = FocusNode();
    final cancel = FocusNode();
    addTearDown(opener.dispose);
    addTearDown(cancel.dispose);
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => TvRemote(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TvButton(label: 'Other setting', onPressed: () {}),
                TvButton(
                  label: 'Open',
                  focusNode: opener,
                  onPressed: () {
                    opened++;
                    showTvDialog<void>(
                      context: context,
                      builder: (dialog) => AlertDialog(
                        actions: [
                          TvButton(
                            label: 'Cancel',
                            focusNode: cancel,
                            autofocus: true,
                            onPressed: () => Navigator.pop(dialog),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    opener.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(cancel.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(cancel.hasPrimaryFocus, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(opener.hasPrimaryFocus, isTrue);
  });

  testWidgets('OK opens the IME and dismissing it restores field navigation and the draft', (tester) async {
    final first = FocusNode();
    final last = FocusNode();
    final draft = TextEditingController();
    final theme = ValueNotifier(ThemeMode.light);
    addTearDown(first.dispose);
    addTearDown(last.dispose);
    addTearDown(draft.dispose);
    addTearDown(theme.dispose);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: theme,
        builder: (_, mode, _) => MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          builder: (_, child) => TvRemote(child: child!),
          home: Scaffold(
            body: Column(
              children: [
                TvButton(label: 'Previous', focusNode: first, onPressed: () {}),
                CustomTextField(controller: draft),
                TvButton(label: 'Next', focusNode: last, onPressed: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    first.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(first.hasPrimaryFocus, isFalse);
    expect(field.focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 120);
    tester.testTextInput.enterText('Draft');
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    expect(field.focusNode!.hasFocus, isFalse);
    expect(draft.text, 'Draft');
    final fieldStop = FocusManager.instance.primaryFocus;
    theme.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(fieldStop));
    expect(draft.text, 'Draft');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(last.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the TV theme picker follows arrows and restores focus after saving', (tester) async {
    SharedPreferences.setMockInitialValues({'android_theme_mode': 'light'});
    final preferences = await SharedPreferences.getInstance();
    final theme = ThemePreference(preferences);
    addTearDown(theme.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: theme,
        builder: (_, mode, _) => MaterialApp(
          localizationsDelegates: Localization.localizationDelegates,
          supportedLocales: Localization.supportedLocales,
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          builder: (_, child) => TvRemote(child: child!),
          home: Scaffold(body: ThemeSettingsTile(preference: theme)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final settingsFocus = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(SimpleDialog), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, isNot(same(settingsFocus)));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(SimpleDialog), findsNothing);
    expect(theme.value, ThemeMode.dark);
    expect(preferences.getString('android_theme_mode'), 'dark');
    expect(FocusManager.instance.primaryFocus, same(settingsFocus));
    expect(tester.takeException(), isNull);
  });
}
