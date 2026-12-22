package com.adguard.trusttunnel

import java.io.OutputStream

/** Success means write, flush and close all completed without an exception. */
internal fun writeProfileDocument(bytes: ByteArray, open: () -> OutputStream?): Boolean {
    return try {
        val stream = open() ?: return false
        stream.use {
            it.write(bytes)
            it.flush()
        }
        true
    } catch (_: Exception) {
        // Providers may throw after creating or partially writing the document.
        // Never log provider errors, URIs or profile bytes.
        false
    }
}
