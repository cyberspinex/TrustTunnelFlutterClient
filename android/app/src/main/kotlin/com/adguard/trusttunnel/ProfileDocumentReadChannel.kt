package com.adguard.trusttunnel

import android.app.Activity
import android.app.UiModeManager
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Process
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** A VIEW request is separate from the existing tt:// deep-link path. */
internal class ExternalProfileDocument private constructor(val uri: Uri?) {
    companion object {
        private val mimeTypes = setOf("application/octet-stream", "application/vnd.trusttunnel.navqs")

        fun capture(intent: Intent?): ExternalProfileDocument? {
            if (intent?.action != Intent.ACTION_VIEW) return null
            val uri = intent.data
            if (uri?.scheme != ContentResolver.SCHEME_CONTENT &&
                uri?.scheme != ContentResolver.SCHEME_FILE &&
                (uri != null || intent.type !in mimeTypes)
            ) return null
            val granted = intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0
            return ExternalProfileDocument(uri?.takeIf { it.scheme == ContentResolver.SCHEME_CONTENT && granted })
        }
    }
}

/** Receives one picker result or one external VIEW at a time; no persistent grants. */
internal class ProfileDocumentReadChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    companion object {
        const val OPEN_REQUEST = 0x4E52
    }

    private val channel = MethodChannel(messenger, "trusttunnel/profile_document_read")
    private class Pending(val reply: MethodChannel.Result) {
        var reading = false
    }
    private var pending: Pending? = null
    // Keep at most one external request in memory until Flutter has a consumer.
    private var external: ExternalProfileDocument? = null
    private var disposed = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "open", "takeExternal" -> {
                    if (!isTelevision()) {
                        result.success(mapOf("status" to "unavailable"))
                    } else if (pending != null) {
                        result.success(mapOf("status" to "busy"))
                    } else if (call.method == "open") {
                        openPicker(result)
                    } else {
                        takeExternal(result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isTelevision(): Boolean {
        return try {
            val mode = activity.getSystemService(UiModeManager::class.java)?.currentModeType
            mode == Configuration.UI_MODE_TYPE_TELEVISION ||
                activity.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        } catch (_: Exception) {
            false
        }
    }

    fun offerExternal(document: ExternalProfileDocument) {
        if (disposed || !isTelevision()) return
        external = document
        notifyExternal()
    }

    private fun notifyExternal() {
        if (!disposed && pending == null && external != null) {
            // Notification carries neither the URI nor credentials. Flutter also
            // drains the slot explicitly on startup, even if a notification was lost.
            channel.invokeMethod("externalAvailable", null)
        }
    }

    private fun takeExternal(reply: MethodChannel.Result) {
        val document = external
        external = null
        if (document == null) {
            reply.success(mapOf("status" to "none"))
            return
        }
        val request = Pending(reply)
        pending = request
        readUri(request, document.uri)
    }

    private fun openPicker(reply: MethodChannel.Result) {
        val request = Pending(reply)
        pending = request
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                // Providers may identify .navqs, .txt and .toml differently.
                type = "*/*"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false)
            }
            activity.startActivityForResult(intent, OPEN_REQUEST)
        } catch (_: Exception) {
            finish(request, "unavailable")
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != OPEN_REQUEST) return
        val request = pending ?: return
        if (request.reading) return
        if (resultCode == Activity.RESULT_CANCELED) {
            finish(request, "cancelled")
        } else if (resultCode != Activity.RESULT_OK) {
            finish(request, "unreadable")
        } else {
            // ACTION_OPEN_DOCUMENT was requested for one URI, never a directory.
            readUri(request, data?.data)
        }
    }

    private fun readUri(request: Pending, uri: Uri?) {
        if (uri?.scheme != ContentResolver.SCHEME_CONTENT) {
            finish(request, "denied")
            return
        }
        // Require an explicit URI grant. A forged VIEW flag alone is insufficient.
        val granted = try {
            activity.checkUriPermission(
                uri, Process.myPid(), Process.myUid(), Intent.FLAG_GRANT_READ_URI_PERMISSION,
            ) == PackageManager.PERMISSION_GRANTED
        } catch (_: Exception) {
            false
        }
        if (!granted) {
            finish(request, "denied")
            return
        }
        request.reading = true
        try {
            Thread({
                val outcome = readProfileDocument { activity.contentResolver.openInputStream(uri) }
                activity.runOnUiThread {
                    when (outcome) {
                        is DocumentReadOutcome.Read -> finish(request, "read", outcome.bytes)
                        is DocumentReadOutcome.Failed -> finish(request, outcome.status)
                    }
                }
            }, "navqs-profile-import").start()
        } catch (_: Exception) {
            finish(request, "unreadable")
        }
    }

    private fun finish(request: Pending, status: String, bytes: ByteArray? = null) {
        try {
            if (pending !== request) return
            pending = null
            request.reply.success(if (bytes == null) mapOf("status" to status) else mapOf("status" to status, "bytes" to bytes))
        } finally {
            bytes?.fill(0)
            notifyExternal()
        }
    }

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        external = null
        pending?.let { finish(it, "cancelled") }
    }
}
