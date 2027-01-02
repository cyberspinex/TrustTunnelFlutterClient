import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/di/model/initialization_helper.dart';

const _modeChannel = MethodChannel('trusttunnel/device_mode');
const _stopCode = 'NAVQS_TEST_STOP_AFTER_ORIENTATION';
const _portrait = ['DeviceOrientation.portraitUp', 'DeviceOrientation.portraitDown'];
const _landscape = ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'];

void main() {
  // This file deliberately imports only APIs already present in F0.
  // Run the same test on F0 (negative control) and on the candidate.
  for (final isTv in [true, false]) {
    for (final shortest in [0, 360, 540, 599, 600, 601]) {
      for (final dpr in [1.0, 2.0]) {
        testWidgets(
          'A1 real init: TV=$isTv, shortest=$shortest, DPR=$dpr',
          (tester) async {
            tester.view.devicePixelRatio = dpr;
            tester.view.physicalSize = shortest == 0 ? Size.zero : Size((shortest + 420) * dpr, shortest * dpr);
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final messenger = tester.binding.defaultBinaryMessenger;
            final calls = <String>[];
            final requests = <Object?>[];
            messenger.setMockMethodCallHandler(_modeChannel, (call) async {
              expect(call.method, 'isTelevision');
              calls.add('mode');
              return isTv;
            });
            messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method != 'SystemChrome.setPreferredOrientations') return null;
              calls.add('orientation');
              requests.add(call.arguments);
              // Stop at the system boundary before storage, database or VPN
              // initialization. This is the actual init() path, not a call to a
              // policy helper. The expected error is a test-only sentinel.
              throw PlatformException(code: _stopCode);
            });
            addTearDown(() {
              messenger.setMockMethodCallHandler(_modeChannel, null);
              messenger.setMockMethodCallHandler(SystemChannels.platform, null);
            });

            try {
              await expectLater(
                const InitializationHelperIo().init(),
                throwsA(isA<PlatformException>().having((e) => e.code, 'code', _stopCode)),
              );
              final expected = isTv
                  ? _landscape
                  : shortest >= 600
                  ? [..._portrait, ..._landscape]
                  : _portrait;
              expect(requests, [expected]);
              expect(calls, ['mode', 'orientation']);
            } finally {
              FlutterNativeSplash.remove();
            }
          },
          variant: TargetPlatformVariant.only(TargetPlatform.android),
        );
      }
    }
  }
}
