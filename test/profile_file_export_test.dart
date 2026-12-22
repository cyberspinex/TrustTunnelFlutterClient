import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/theme/app_theme.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/feature/server/servers/widget/servers_card_menu_button.dart';
import 'package:trusttunnel/feature/server/transfer/profile_file_export.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

const _channel = MethodChannel('trusttunnel/profile_document');
const _server = ServerData.empty(
  name: 'Synthetic profile',
  ipAddress: '192.0.2.1:443',
  domain: 'vpn.example.invalid',
  username: 'test',
  password: 'synthetic-only',
  routingProfileId: 'local',
  selected: true,
);

Future<void> _open(WidgetTester tester, ProfileFileExport export, {ServerData server = _server}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme(Brightness.light).data,
      localizationsDelegates: Localization.localizationDelegates,
      supportedLocales: Localization.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: Builder(
          builder: (context) => ServersCardMenuButton(
            onCopyLink: () => fail('Unexpected clipboard action'),
            onDuplicate: () => fail('Unexpected profile change'),
            onShare: () => fail('Unexpected sharing action'),
            onSaveToFile: () => export.save(context, server),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byType(PopupMenuButton<ServersCardMenuButtonAction>));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Save to file'));
  await tester.pumpAndSettle();
}

Future<void> _confirm(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pumpAndSettle();
}

Finder _message(String value) => find.text(value, findRichText: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  testWidgets('Cancel warning does not invoke Android', (tester) async {
    var calls = 0;
    messenger.setMockMethodCallHandler(_channel, (_) async {
      calls++;
      return 'saved';
    });
    await _open(tester, ProfileFileExport());
    expect(find.textContaining('plain text'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(calls, 0);
  });

  testWidgets('Save waits for Android close result and sends the selected snapshot only once', (tester) async {
    final export = ProfileFileExport();
    final pending = Completer<String>();
    final arguments = <Uint8List>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.method, 'save');
      arguments.add(Uint8List.fromList(call.arguments as Uint8List));
      return pending.future;
    });
    await _open(tester, export);
    await _confirm(tester);
    expect(arguments, hasLength(1));
    expect(_message('File saved.'), findsNothing);
    final imported = await const ProfileTransfer().decode(arguments.single) as TransferPreview;
    expect(imported.server == _server.copyWith(routingProfileId: '', selected: false), isTrue);
    expect(_server.routingProfileId, 'local');
    expect(_server.selected, isTrue);

    // Reopen the menu while the first operation is in flight.
    await tester.tap(find.byType(PopupMenuButton<ServersCardMenuButtonAction>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save to file'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(arguments, hasLength(1));
    pending.complete('saved');
    await tester.pumpAndSettle();
    expect(_message('File saved.'), findsOneWidget);
  });

  for (final (status, message) in [
    ('cancelled', null),
    ('unavailable', 'The system document picker is unavailable.'),
    ('possiblyIncomplete', 'Could not save the file. It may be incomplete.'),
    ('invalid', 'Cannot export this profile. Check its settings and file size.'),
    ('unknown', 'Could not save the file. It may be incomplete.'),
  ]) {
    testWidgets('Android outcome $status', (tester) async {
      var calls = 0;
      messenger.setMockMethodCallHandler(_channel, (_) async {
        calls++;
        return status;
      });
      final export = ProfileFileExport();
      await _open(tester, export);
      await _confirm(tester);
      expect(calls, 1);
      expect(_message('File saved.'), findsNothing);
      if (message != null) {
        expect(_message(message), findsOneWidget);
      } else {
        expect(find.byType(SnackBar), findsNothing);
      }

      // Each completed attempt releases the operation guard.
      await tester.tap(find.byType(PopupMenuButton<ServersCardMenuButtonAction>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save to file'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    });
  }

  testWidgets('Platform errors are redacted; partial file warning is shown', (tester) async {
    messenger.setMockMethodCallHandler(_channel, (_) async {
      throw PlatformException(code: 'provider', message: _server.password);
    });
    await _open(tester, ProfileFileExport());
    await _confirm(tester);
    expect(_message(_server.password), findsNothing);
    expect(_message('Could not save the file. It may be incomplete.'), findsOneWidget);
  });

  testWidgets('Invalid profile is refused before opening picker', (tester) async {
    var calls = 0;
    messenger.setMockMethodCallHandler(_channel, (_) async {
      calls++;
      return 'saved';
    });
    await _open(tester, ProfileFileExport(), server: _server.copyWith(ipAddress: ''));
    await _confirm(tester);
    expect(calls, 0);
    expect(_message('Cannot export this profile. Check its settings and file size.'), findsOneWidget);
  });

  testWidgets('Existing menu without Android export callback has no file action', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme(Brightness.dark).data,
        localizationsDelegates: Localization.localizationDelegates,
        supportedLocales: Localization.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: ServersCardMenuButton(onCopyLink: () {}, onDuplicate: () {}),
        ),
      ),
    );
    await tester.tap(find.byType(PopupMenuButton<ServersCardMenuButtonAction>));
    await tester.pumpAndSettle();
    expect(find.text('Save to file'), findsNothing);
    expect(find.text('Duplicate'), findsOneWidget);
  });
}
