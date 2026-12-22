package com.adguard.trusttunnel

import android.app.Activity
import android.app.UiModeManager
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// One device-mode decision for navigation, import and export.
internal fun Activity.isNavqsTelevision(): Boolean =
    getSystemService(UiModeManager::class.java)?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)

class MainActivity : FlutterActivity() {
    private var deviceModeChannel: MethodChannel? = null
    private var profileDocumentChannel: ProfileDocumentChannel? = null
    private var profileDocumentReadChannel: ProfileDocumentReadChannel? = null
    private var deferredProfileDocument: ExternalProfileDocument? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        ExternalProfileDocument.capture(intent)?.let {
            deferredProfileDocument = it
            // Do not pass a content URI to Flutter's router or app_links.
            setIntent(Intent(Intent.ACTION_MAIN))
        }
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        val document = ExternalProfileDocument.capture(intent)
        if (document == null) {
            super.onNewIntent(intent)
            return
        }
        val sanitized = Intent(Intent.ACTION_MAIN)
        setIntent(sanitized)
        super.onNewIntent(sanitized)
        val reader = profileDocumentReadChannel
        if (reader == null) {
            deferredProfileDocument = document
        } else {
            reader.offerExternal(document)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        deviceModeChannel = MethodChannel(messenger, "trusttunnel/device_mode").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTelevision" -> result.success(isNavqsTelevision())
                    else -> result.notImplemented()
                }
            }
        }
        profileDocumentChannel = ProfileDocumentChannel(this, messenger)
        profileDocumentReadChannel = ProfileDocumentReadChannel(this, messenger)
        deferredProfileDocument?.let { profileDocumentReadChannel?.offerExternal(it) }
        deferredProfileDocument = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        profileDocumentChannel?.onActivityResult(requestCode, resultCode, data)
        profileDocumentReadChannel?.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        deviceModeChannel?.setMethodCallHandler(null)
        deviceModeChannel = null
        profileDocumentReadChannel?.dispose()
        profileDocumentReadChannel = null
        deferredProfileDocument = null
        profileDocumentChannel?.dispose()
        profileDocumentChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
