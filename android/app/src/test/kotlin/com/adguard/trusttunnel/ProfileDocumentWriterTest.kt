package com.adguard.trusttunnel

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import org.junit.Assert.*
import org.junit.Test

class ProfileDocumentWriterTest {
    private val bytes = "Тест · 01".toByteArray(Charsets.UTF_8)

    @Test
    fun successRequiresExactBytesAndClosing() {
        val sink = ByteArrayOutputStream()
        var flushed = false
        var closed = false
        val stream = object : OutputStream() {
            override fun write(value: Int) { sink.write(value) }
            override fun flush() { flushed = true }
            override fun close() { closed = true }
        }
        assertTrue(writeProfileDocument(bytes) { stream })
        assertTrue(flushed)
        assertTrue(closed)
        assertArrayEquals(bytes, sink.toByteArray())
    }

    @Test
    fun deniedAndNullStreamsFail() {
        assertFalse(writeProfileDocument(bytes) { throw SecurityException("synthetic") })
        assertFalse(writeProfileDocument(bytes) { null })
        assertFalse(writeProfileDocument(bytes) { throw IOException("synthetic") })
    }

    @Test
    fun partialWriteFailsAndStillCloses() {
        var count = 0
        var closed = false
        val stream = object : OutputStream() {
            override fun write(value: Int) {
                if (count == 2) throw IOException("synthetic")
                count++
            }
            override fun close() { closed = true }
        }
        assertFalse(writeProfileDocument(bytes) { stream })
        assertEquals(2, count)
        assertTrue(closed)
    }

    @Test
    fun flushFailureStillCloses() {
        var closed = false
        val stream = object : OutputStream() {
            override fun write(value: Int) {}
            override fun flush() { throw IOException("synthetic") }
            override fun close() { closed = true }
        }
        assertFalse(writeProfileDocument(bytes) { stream })
        assertTrue(closed)
    }

    @Test
    fun closeFailureCannotReportSuccess() {
        val stream = object : ByteArrayOutputStream() {
            override fun close() { throw IOException("synthetic") }
        }
        assertFalse(writeProfileDocument(bytes) { stream })
        assertArrayEquals(bytes, stream.toByteArray())
    }
}
