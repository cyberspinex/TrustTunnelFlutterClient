package com.adguard.trusttunnel

import java.io.InputStream

internal const val PROFILE_READ_LIMIT = 256 * 1024

internal sealed class DocumentReadOutcome {
    class Read(val bytes: ByteArray) : DocumentReadOutcome()
    class Failed(val status: String) : DocumentReadOutcome()
}

/** Strictly bounded streaming read. A failed close also prevents a successful result. */
internal fun readProfileDocument(open: () -> InputStream?): DocumentReadOutcome {
    val buffer = ByteArray(PROFILE_READ_LIMIT + 1)
    var result: ByteArray? = null
    return try {
        val stream = open() ?: return DocumentReadOutcome.Failed("unreadable")
        stream.use {
            var size = 0
            while (size < buffer.size) {
                val count = it.read(buffer, size, buffer.size - size)
                if (count < 0) break
                if (count == 0) {
                    // Defend against a provider that returns zero for a non-empty read.
                    val next = it.read()
                    if (next < 0) break
                    buffer[size++] = next.toByte()
                } else {
                    size += count
                }
            }
            if (size > PROFILE_READ_LIMIT) return DocumentReadOutcome.Failed("tooLarge")
            result = buffer.copyOf(size)
        }
        DocumentReadOutcome.Read(checkNotNull(result))
    } catch (_: SecurityException) {
        result?.fill(0)
        DocumentReadOutcome.Failed("denied")
    } catch (_: Exception) {
        result?.fill(0)
        DocumentReadOutcome.Failed("unreadable")
    } finally {
        buffer.fill(0)
    }
}
