import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/di/model/startup_device_mode.dart';

const _modeChannel = MethodChannel('trusttunnel/device_mode');
const _landscape = ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'];

void main() {
  for (final firstFailure in ['null', 'missing', 'platform', 'invalid', 'timeout']) {
    testWidgets('A1 retries $firstFailure before locking orientation', (tester) async {
      tester.view.physicalSize = Size.zero;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      final requests = <Object?>[];
      final lateReply = Completer<Object?>();
      var attempts = 0;
      messenger.setMockMethodCallHandler(_modeChannel, (call) async {
        expect(call.method, 'isTelevision');
        calls.add('mode');
        if (++attempts > 1) return true;
        switch (firstFailure) {
          case 'null':
            return null;
          case 'missing':
            throw MissingPluginException();
          case 'platform':
            throw PlatformException(code: 'fixture_unavailable');
          case 'invalid':
            return 'not a boolean';
          case 'timeout':
            return lateReply.future;
        }
        throw StateError('Unknown fixture');
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          calls.add('orientation');
          requests.add(call.arguments);
        }

        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_modeChannel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        if (!lateReply.isCompleted) lateReply.complete(null);
      });

      final startup = prepareStartupDeviceMode();
      await tester.pump();
      expect(calls, ['mode']);
      expect(requests, isEmpty);
      if (firstFailure == 'timeout') {
        await tester.pump(const Duration(seconds: 2));
      }
      await tester.pump(const Duration(milliseconds: 100));
      expect(await startup, StartupDeviceMode.television);
      expect(calls, ['mode', 'mode', 'orientation']);
      expect(requests, [_landscape]);
      if (firstFailure == 'timeout') {
        lateReply.complete(false);
        await tester.pump();
        expect(requests, [_landscape]); // The abandoned answer cannot overwrite the decision.
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('A1 recovered false remains ordinary Android at wide DeX metrics', (tester) async {
    tester.view.physicalSize = const Size(1920, 1200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    var attempts = 0;
    final requests = <Object?>[];
    messenger.setMockMethodCallHandler(_modeChannel, (call) async => ++attempts == 1 ? null : false);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') requests.add(call.arguments);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_modeChannel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final startup = prepareStartupDeviceMode();
    await tester.pump();
    expect(requests, isEmpty);
    await tester.pump(const Duration(milliseconds: 100));
    expect(await startup, StartupDeviceMode.standard);
    expect(attempts, 2);
    expect(requests, [
      ['DeviceOrientation.portraitUp', 'DeviceOrientation.portraitDown', ..._landscape],
    ]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('A1 ordinary Android preserves the F0 initial metric snapshot during mode resolution', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    final reply = Completer<bool>();
    final requests = <Object?>[];
    messenger.setMockMethodCallHandler(_modeChannel, (call) async => reply.future);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') requests.add(call.arguments);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_modeChannel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      if (!reply.isCompleted) reply.complete(false);
    });
    final startup = prepareStartupDeviceMode();
    await tester.pump();
    expect(requests, isEmpty);
    tester.view.physicalSize = const Size(1280, 720);
    reply.complete(false);
    await tester.pump();
    expect(await startup, StartupDeviceMode.standard);
    expect(requests, [
      ['DeviceOrientation.portraitUp', 'DeviceOrientation.portraitDown'],
    ]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final isMissing in [true, false]) {
    testWidgets('A1 persistent unavailable mode: missing=$isMissing', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      final requests = <Object?>[];
      messenger.setMockMethodCallHandler(_modeChannel, (call) async {
        calls.add('mode');
        if (isMissing) throw MissingPluginException();
        return null;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          calls.add('orientation');
          requests.add(call.arguments);
        }

        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_modeChannel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final startup = prepareStartupDeviceMode();
      await tester.pump();
      expect(requests, isEmpty);
      await tester.pump(const Duration(milliseconds: 100));
      final mode = await startup;
      expect(mode, StartupDeviceMode.unknown);
      expect(mode.isAndroidTv, isFalse);
      expect(calls, ['mode', 'mode', 'orientation']);
      expect(requests, hasLength(1));
      expect(requests.single, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
