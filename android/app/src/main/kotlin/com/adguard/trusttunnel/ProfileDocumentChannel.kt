package com.adguard.trusttunnel

import android.app.Activity
import android.app.UiModeManager
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Owns one transient save request. No URI grants or profile bytes are persisted. */
internal class ProfileDocumentChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    companion object {
        const val CREATE_REQUEST = 0x4E51
        private const val MAX_BYTES = 256 * 1024
        private const val FILE_NAME = "TrustTunnel-NAVQS.navqs"
    }

    private val channel = MethodChannel(messenger, "trusttunnel/profile_document")
    private class Pending(val bytes: ByteArray, val result: MethodChannel.Result) {
        var writing = false
    }
    private var pending: Pending? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "save" -> {
                    val bytes = call.arguments as? ByteArray
                    if (bytes == null || bytes.isEmpty() || bytes.size > MAX_BYTES) {
                        result.success("invalid")
                    } else if (pending != null) {
                        result.success("busy")
                    } else {
                        launch(bytes, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun launch(bytes: ByteArray, result: MethodChannel.Result) {
        val request = Pending(bytes, result)
        pending = request
        try {
            val uiMode = activity.getSystemService(UiModeManager::class.java)?.currentModeType
            if (uiMode == Configuration.UI_MODE_TYPE_TELEVISION ||
                activity.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
            ) {
                finish(request, "unavailable")
                return
            }
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/octet-stream"
                putExtra(Intent.EXTRA_TITLE, FILE_NAME)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }
            activity.startActivityForResult(intent, CREATE_REQUEST)
        } catch (_: Exception) {
            finish(request, "unavailable")
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != CREATE_REQUEST) return
        val request = pending ?: return
        if (request.writing) return

        if (resultCode == Activity.RESULT_CANCELED) {
            finish(request, "cancelled")
            return
        }
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri?.scheme != ContentResolver.SCHEME_CONTENT) {
            finish(request, "possiblyIncomplete")
            return
        }
        request.writing = true
        try {
            Thread({
                val success = try {
                    writeProfileDocument(request.bytes) {
                        activity.contentResolver.openOutputStream(uri, "wt")
                    }
                } finally {
                    request.bytes.fill(0)
                }
                activity.runOnUiThread {
                    finish(request, if (success) "saved" else "possiblyIncomplete")
                }
            }, "navqs-profile-export").start()
        } catch (_: Exception) {
            request.writing = false
            finish(request, "possiblyIncomplete")
        }
    }

    private fun finish(request: Pending, status: String) {
        // An old callback after Activity/engine cleanup must not complete a new request.
        if (pending !== request) return
        pending = null
        if (!request.writing) request.bytes.fill(0)
        request.result.success(status)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        // The provider may already have created a file. Never claim success on detach.
        pending?.let { finish(it, "possiblyIncomplete") }
    }
}
