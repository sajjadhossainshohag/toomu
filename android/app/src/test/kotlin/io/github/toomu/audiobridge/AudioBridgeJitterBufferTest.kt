package io.github.toomu.audiobridge

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioBridgeJitterBufferTest {
    @Test
    fun lateAudioCanResumeAfterAnUnderrun() {
        val buffer = AudioBridgeJitterBuffer()
        assertTrue(buffer.offer(0) { byteArrayOf(1) })
        assertArrayEquals(byteArrayOf(1), buffer.read())

        repeat(12) { assertNull(buffer.read()) }

        assertTrue(buffer.offer(1) { byteArrayOf(2) })
        assertArrayEquals(byteArrayOf(2), buffer.read())
        assertFalse(buffer.offer(0) { error("A played packet must not be admitted again") })
    }

    @Test
    fun advancesAcrossGapsOnlyWhenThereIsAudioAhead() {
        val buffer = AudioBridgeJitterBuffer()
        assertTrue(buffer.offer(1) { byteArrayOf(5) })
        assertTrue(buffer.offer(0) { byteArrayOf(4) })
        assertFalse(buffer.offer(1) { error("A queued packet must not be admitted again") })
        assertArrayEquals(byteArrayOf(4), buffer.read())
        assertArrayEquals(byteArrayOf(5), buffer.read())
        assertTrue(buffer.offer(3) { byteArrayOf(6) })
        assertNull(buffer.read())
        assertArrayEquals(byteArrayOf(6), buffer.read())
    }

    @Test
    fun unauthenticatedPacketsCannotMoveTheWindow() {
        val buffer = AudioBridgeJitterBuffer()
        assertTrue(buffer.offer(0) { byteArrayOf(1) })
        assertFalse(buffer.offer(200) { null })
        assertArrayEquals(byteArrayOf(1), buffer.read())
        assertTrue(buffer.offer(200) { byteArrayOf(2) })
        assertFalse(buffer.offer(199) { error("A packet behind the recovery window is too old") })
        assertArrayEquals(byteArrayOf(2), buffer.read())
    }
}
