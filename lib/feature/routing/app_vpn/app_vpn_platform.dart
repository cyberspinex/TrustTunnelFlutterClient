import 'package:flutter/services.dart';

abstract final class AppVpnPlatform {
  static const methods = MethodChannel('trusttunnel/app_vpn');

  // The Android channel has one event sink per engine, including when a route
  // with the editor is stacked over the Android TV home screen.
  static final changes = const EventChannel('trusttunnel/app_vpn_changes').receiveBroadcastStream();
}
