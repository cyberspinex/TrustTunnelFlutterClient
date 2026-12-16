package com.adguard.trusttunnel

import android.app.UiModeManager
import android.content.pm.PackageManager
import android.content.res.Configuration
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        deviceModeChannel(flutterEngine).setMethodCallHandler { call, result ->
            when (call.method) {
                "isTelevision" -> {
                    val uiMode = getSystemService(UiModeManager::class.java)?.currentModeType
                    val hasLeanback = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
                    result.success(uiMode == Configuration.UI_MODE_TYPE_TELEVISION || hasLeanback)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        deviceModeChannel(flutterEngine).setMethodCallHandler(null)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun deviceModeChannel(engine: FlutterEngine) =
        MethodChannel(engine.dartExecutor.binaryMessenger, "trusttunnel/device_mode")
}
