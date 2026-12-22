import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/theme/app_theme.dart';
import 'package:trusttunnel/feature/server/transfer/profile_file_import.dart';
import 'package:trusttunnel/feature/server/transfer/profile_file_reader.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

final _channel = ProfileFileReader.channel;

Uint8List _fixture(String name) => File('test/fixtures/transfer/$name').readAsBytesSync();
Map<String, Object> _read(String name) => {'status': 'read', 'bytes': _fixture(name)};
Map<String, Object> _status(String status) => {'status': status};

Future<BuildContext> _mount(
  WidgetTester tester,
  ProfileFileImport flow,
  FocusNode focus,
  ProfileReadCallback callback,
) async {
  late BuildContext routeContext;
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme(Brightness.dark).data,
      localizationsDelegates: Localization.localizationDelegates,
      supportedLocales: Localization.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            routeContext = context;
            return Center(
              child: FilledButton(
                focusNode: focus,
                autofocus: true,
                onPressed: () => flow.pick(context, callback),
                child: const Text('Read profile'),
              ),
            );
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  focus.requestFocus();
  await tester.pumpAndSettle();
  return routeContext;
}

Future<void> _pressRead(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
}

Future<void> _notifyExternal(TestDefaultBinaryMessenger messenger) async {
  final done = Completer<void>();
  await messenger.handlePlatformMessage(
    _channel.name,
    const StandardMethodCodec().encodeMethodCall(const MethodCall('externalAvailable')),
    (_) => done.complete(),
  );
  await done.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    _channel.setMethodCallHandler(null);
  });

  test('reader passes NAVQS and multiple-address TOML to the same G2.2 decoder', () async {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.arguments, isNull);
      return call.method == 'open' ? _read('single.navqs') : _read('several.toml');
    });
    final first = await const ProfileFileReader().open() as ProfileReadReady;
    final server = (first.profile as TransferPreview).server;
    expect(server.routingProfileId, isEmpty);
    expect(server.selected, isFalse);
    expect(server.ipAddress, '[2001:db8::1]:8443');
    final second = await const ProfileFileReader().takeExternal() as ProfileReadReady;
    final choice = second.profile as TransferAddressChoice;
    expect(choice.addresses, ['192.0.2.18:443', '[2001:db8::8]:8443']);
  });

  test('size, damage, version, unsupported parameters and transport errors are safe', () async {
    for (final (bytes, expected) in [
      (Uint8List(ProfileTransfer.maxBytes + 1), ProfileReadStatus.tooLarge),
      (Uint8List.fromList([0xff]), ProfileReadStatus.invalid),
      (utf8.encode('{"format":"navqs","version":2}'), ProfileReadStatus.unknownVersion),
      (
        utf8.encode(
          utf8.decode(_fixture('single.toml')).replaceAll('skip_verification = false', 'skip_verification = true'),
        ),
        ProfileReadStatus.unsupported,
      ),
    ]) {
      messenger.setMockMethodCallHandler(_channel, (_) async => {'status': 'read', 'bytes': bytes});
      expect(await const ProfileFileReader().open(), expected);
    }
    messenger.setMockMethodCallHandler(_channel, (_) async => {'status': 'read'});
    expect(await const ProfileFileReader().open(), ProfileReadStatus.unreadable);
    messenger.setMockMethodCallHandler(_channel, (_) async {
      throw PlatformException(code: 'provider', message: 'do-not-display-fixture');
    });
    expect(await const ProfileFileReader().open(), ProfileReadStatus.unreadable);
  });

  test('native statuses remain distinct', () async {
    for (final status in [
      ProfileReadStatus.none,
      ProfileReadStatus.cancelled,
      ProfileReadStatus.denied,
      ProfileReadStatus.unavailable,
      ProfileReadStatus.tooLarge,
      ProfileReadStatus.busy,
      ProfileReadStatus.unreadable,
    ]) {
      messenger.setMockMethodCallHandler(_channel, (_) async => _status(status.name));
      expect(await const ProfileFileReader().open(), status);
    }
  });

  testWidgets('remote OK opens once and cancellation restores original focus', (tester) async {
    final flow = ProfileFileImport();
    final focus = FocusNode();
    addTearDown(flow.dispose);
    addTearDown(focus.dispose);
    final pending = Completer<Map<String, Object>>();
    var opened = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.method, 'open');
      opened++;
      return pending.future;
    });
    await _mount(tester, flow, focus, (_) async => fail('Cancelled file must not reach preview'));
    await _pressRead(tester);
    await _pressRead(tester);
    expect(opened, 1);
    expect(find.byType(AlertDialog), findsNothing);
    pending.complete(_status('cancelled'));
    await tester.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('error shows retry; confirmed second file reaches preview once', (tester) async {
    final flow = ProfileFileImport();
    final focus = FocusNode();
    addTearDown(flow.dispose);
    addTearDown(focus.dispose);
    var opened = 0;
    final previews = <TransferResult>[];
    messenger.setMockMethodCallHandler(
      _channel,
      (_) async => ++opened == 1 ? _status('denied') : _read('single.navqs'),
    );
    await _mount(tester, flow, focus, (profile) async => previews.add(profile));
    await _pressRead(tester);
    expect(find.text('Read access was not granted.'), findsOneWidget);
    expect(previews, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened, 2);
    expect(previews, hasLength(1));
    expect(previews.single, isA<TransferPreview>());
  });

  testWidgets('unavailable picker explains file-manager fallback and cancel restores focus', (tester) async {
    final flow = ProfileFileImport();
    final focus = FocusNode();
    addTearDown(flow.dispose);
    addTearDown(focus.dispose);
    messenger.setMockMethodCallHandler(_channel, (_) async => _status('unavailable'));
    await _mount(tester, flow, focus, (_) async => fail('No input'));
    await _pressRead(tester);
    expect(find.textContaining('file manager'), findsOneWidget);
    expect(find.textContaining('TV firmware'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('cold and warm external VIEW are delivered once; wait for previous preview', (tester) async {
    final flow = ProfileFileImport();
    final focus = FocusNode();
    addTearDown(flow.dispose);
    addTearDown(focus.dispose);
    final previews = <TransferResult>[];
    final previewPending = Completer<void>();
    String? nextExternal = 'single.navqs';
    var takeCalls = 0;
    var pickerCalls = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'open') {
        pickerCalls++;
        return _status('cancelled');
      }
      expectSync(call.method, 'takeExternal');
      takeCalls++;
      final file = nextExternal;
      nextExternal = null;
      return file == null ? _status('none') : _read(file);
    });
    Future<void> onRead(TransferResult profile) async {
      previews.add(profile);
      if (previews.length == 1) await previewPending.future;
    }

    final context = await _mount(tester, flow, focus, onRead);
    flow.attachExternal(context, onRead);
    await tester.pumpAndSettle();
    expect(previews, hasLength(1));
    expect(takeCalls, 1);
    await _pressRead(tester);
    expect(pickerCalls, 0);
    nextExternal = 'several.toml';
    unawaited(_notifyExternal(messenger));
    unawaited(_notifyExternal(messenger));
    await tester.pumpAndSettle();
    expect(takeCalls, 1);
    previewPending.complete();
    await tester.pumpAndSettle();
    expect(previews, hasLength(2));
    expect(previews.last, isA<TransferAddressChoice>());
    expect(takeCalls, 2);
    // Duplicate notification with an empty slot does not repeat the preview.
    unawaited(_notifyExternal(messenger));
    await tester.pumpAndSettle();
    expect(previews, hasLength(2));
    expect(takeCalls, 3);
  });

  testWidgets('external read denial allows selecting another document', (tester) async {
    final flow = ProfileFileImport();
    final focus = FocusNode();
    addTearDown(flow.dispose);
    addTearDown(focus.dispose);
    final previews = <TransferResult>[];
    var opened = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'takeExternal') return _status('denied');
      opened++;
      return _read('single.navqs');
    });
    Future<void> onRead(TransferResult profile) async => previews.add(profile);
    final context = await _mount(tester, flow, focus, onRead);
    flow.attachExternal(context, onRead);
    await tester.pumpAndSettle();
    expect(find.text('Read access was not granted.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Choose another file'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(previews, hasLength(1));
  });
}
