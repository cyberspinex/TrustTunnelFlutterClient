import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum StartupDeviceMode {
  standard,
  television,
  unknown;

  bool get isAndroidTv => this == television;
}

const _deviceModeChannel = MethodChannel('trusttunnel/device_mode');
const _deviceModeTimeout = Duration(seconds: 2);
const _deviceModeRetryDelay = Duration(milliseconds: 100);

/// Resolves the system device type before requesting an orientation.
/// The returned decision is also the source of the root navigation mode.
Future<StartupDeviceMode> prepareStartupDeviceMode() async {
  // Capture the same early metrics as F0 for the ordinary-device policy;
  // only issuing its request is deferred until the system mode is known.
  final standardOrientations = _standardOrientations();
  final mode = !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? await _resolveAndroidMode()
      : StartupDeviceMode.standard;

  final orientations = switch (mode) {
    StartupDeviceMode.television => const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ],
    // A missing system answer is not evidence that the device is a phone.
    // In degraded mode do not impose a possibly incorrect portrait lock.
    StartupDeviceMode.unknown => const <DeviceOrientation>[],
    StartupDeviceMode.standard => standardOrientations,
  };
  await SystemChrome.setPreferredOrientations(orientations);

  return mode;
}

Future<StartupDeviceMode> _resolveAndroidMode() async {
  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      final result = await _deviceModeChannel.invokeMethod<Object?>('isTelevision').timeout(_deviceModeTimeout);
      if (result is bool) {
        return result ? StartupDeviceMode.television : StartupDeviceMode.standard;
      }
    } on MissingPluginException {
      // The Activity channel may not yet be available.
    } on PlatformException {
      // Retry an unavailable system answer without inferring the device type.
    } on TimeoutException {
      // The old answer must not override a newer decision.
    }
    if (attempt == 0) await Future<void>.delayed(_deviceModeRetryDelay);
  }

  return StartupDeviceMode.unknown;
}

List<DeviceOrientation> _standardOrientations() {
  // Preserve the existing policy for phones, tablets, DeX and other platforms.
  final isWideScreen = PlatformDispatcher.instance.views.every(
    (view) => (view.physicalSize.shortestSide / view.devicePixelRatio) >= 600,
  );
  return [
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    if (isWideScreen) ...[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ],
  ];
}
