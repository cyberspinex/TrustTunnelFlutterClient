package com.adguard.trusttunnel

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import org.junit.Assert.*
import org.junit.Test

class ProfileDocumentReaderTest {
    private fun assertFailed(expected: String, result: DocumentReadOutcome) {
        assertTrue(result is DocumentReadOutcome.Failed)
        assertEquals(expected, (result as DocumentReadOutcome.Failed).status)
    }

    @Test
    fun exactBytesAndCloseBeforeSuccess() {
        val bytes = "Тест · 04".toByteArray(Charsets.UTF_8)
        var closed = false
        val stream = object : ByteArrayInputStream(bytes) {
            override fun close() { closed = true }
        }
        val outcome = readProfileDocument { stream } as DocumentReadOutcome.Read
        assertTrue(closed)
        assertArrayEquals(bytes, outcome.bytes)
    }

    @Test
    fun exactLimitAcceptedAndOneExtraByteRejectedWithoutReadingTheRest() {
        val exact = ByteArray(PROFILE_READ_LIMIT) { 0x61 }
        val accepted = readProfileDocument { ByteArrayInputStream(exact) } as DocumentReadOutcome.Read
        assertArrayEquals(exact, accepted.bytes)
        var bytesRead = 0
        var closed = false
        val infinite = object : InputStream() {
            override fun read(): Int { bytesRead++; return 0x61 }
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                b.fill(0x61, off, off + len)
                bytesRead += len
                return len
            }
            override fun close() { closed = true }
        }
        assertFailed("tooLarge", readProfileDocument { infinite })
        assertEquals(PROFILE_READ_LIMIT + 1, bytesRead)
        assertTrue(closed)
    }

    @Test
    fun deniedOrMissingProviderDoesNotReturnBytes() {
        assertFailed("denied", readProfileDocument { throw SecurityException("synthetic") })
        assertFailed("unreadable", readProfileDocument { null })
        assertFailed("unreadable", readProfileDocument { throw IOException("synthetic") })
    }

    @Test
    fun partialReadFailureClosesAndReturnsOnlyFailure() {
        var count = 0
        var closed = false
        val stream = object : InputStream() {
            override fun read(): Int {
                if (count++ >= 2) throw IOException("synthetic")
                return 0x61
            }
            override fun close() { closed = true }
        }
        assertFailed("unreadable", readProfileDocument { stream })
        assertTrue(closed)
    }

    @Test
    fun revocationDuringReadIsDenied() {
        var closed = false
        val stream = object : InputStream() {
            override fun read(): Int { throw SecurityException("synthetic") }
            override fun close() { closed = true }
        }
        assertFailed("denied", readProfileDocument { stream })
        assertTrue(closed)
    }

    @Test
    fun closeFailureDoesNotReturnReadBytes() {
        val stream = object : ByteArrayInputStream(byteArrayOf(1, 2)) {
            override fun close() { throw IOException("synthetic") }
        }
        assertFailed("unreadable", readProfileDocument { stream })
    }

    @Test
    fun zeroLengthProviderReadsStillMakeProgress() {
        var count = 0
        val stream = object : InputStream() {
            override fun read(b: ByteArray, off: Int, len: Int) = 0
            override fun read() = if (count++ < 2) 0x61 else -1
        }
        val result = readProfileDocument { stream } as DocumentReadOutcome.Read
        assertArrayEquals(byteArrayOf(0x61, 0x61), result.bytes)
    }
}
