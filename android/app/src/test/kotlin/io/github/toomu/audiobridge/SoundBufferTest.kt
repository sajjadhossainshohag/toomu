package io.github.toomu.audiobridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The PC's sound on the phone, minute by minute: bursts, a slower clock, a network hiccup, a pause on the PC. */
class SoundBufferTest {
    private val buffer = SoundBuffer()
    private val step = ShortArray(SoundBuffer.STEP * 2)
    private var sent = 0

    /** [frames] of a rising count, so that what plays shows which part of the sound it is. */
    private fun send(frames: Int, value: Int? = null) {
        val data = ByteArray(frames * SoundBuffer.FRAME)
        for (i in 0 until frames) {
            val v = value ?: (sent++ % 20000)
            for (side in 0..1) {
                data[i * 4 + side * 2] = v.toByte()
                data[i * 4 + side * 2 + 1] = (v shr 8).toByte()
            }
        }
        buffer.write(data, data.size)
    }

    /** Plays [seconds]; [ms] says how much sound arrives before each 10 ms step. Returns the steps without sound. */
    private fun play(seconds: Int, ms: (Int) -> Double): Int {
        var silent = 0
        var due = 0.0
        for (i in 0 until seconds * 100) {
            due += ms(i) * 48
            if (due >= 1) {
                send(due.toInt())
                due -= due.toInt()
            }
            if (!buffer.read(step)) silent++
        }
        return silent
    }

    @Test
    fun `sound comes out exactly as it went in`() {
        send(4800, null)
        assertTrue(buffer.read(step)) // the first step fades in
        assertTrue(buffer.read(step))
        for (i in 0 until SoundBuffer.STEP) {
            assertEquals(480 + i, step[i * 2].toInt())
            assertEquals(480 + i, step[i * 2 + 1].toInt())
        }
    }

    @Test
    fun `sound that comes in Windows' 16 ms bursts plays without gaps`() {
        play(2) { 10.0 }
        var due = 0.0
        val silent = (0 until 6000).count { i ->
            due += 10
            if (due >= 15.6) {
                send((due * 48).toInt())
                due = 0.0
            }
            !buffer.read(step)
        }
        assertEquals(0, silent)
    }

    @Test
    fun `the delay a network hiccup leaves goes away again`() {
        play(5) { 10.0 }
        // 150 ms of nothing, then all of it at once.
        play(1) { if (it < 15) 0.0 else if (it == 15) 160.0 else 10.0 }
        assertEquals(0, play(2) { 10.0 })
        assertTrue("still ${buffer.delayMs} ms late", buffer.delayMs < buffer.spareMs + 100)
        assertEquals(0, play(20) { 10.0 })
        assertTrue("still ${buffer.delayMs} ms late after 20 s", buffer.delayMs < buffer.spareMs + 40)
    }

    @Test
    fun `a long hiccup is dropped at once instead of played late`() {
        play(5) { 10.0 }
        play(1) { if (it == 50) 900.0 else 10.0 }
        play(2) { 10.0 }
        assertTrue("${buffer.delayMs} ms late", buffer.delayMs < 150)
    }

    @Test
    fun `leaving out late sound makes no click`() {
        var at = 0
        // 100 Hz, loud: from one sample to the next it moves by 105 at most.
        fun tone(frames: Int) {
            val data = ByteArray(frames * SoundBuffer.FRAME)
            for (i in 0 until frames) {
                val v = (kotlin.math.sin(2 * Math.PI * 100 * at++ / SoundBuffer.RATE) * 8000).toInt()
                for (side in 0..1) {
                    data[i * 4 + side * 2] = v.toByte()
                    data[i * 4 + side * 2 + 1] = (v shr 8).toByte()
                }
            }
            buffer.write(data, data.size)
        }
        tone(4800)
        repeat(100) { tone(480); buffer.read(step) }
        tone(48 * 505) // half a second at once
        var last = step[SoundBuffer.STEP * 2 - 2].toInt()
        var most = 0
        repeat(300) {
            tone(480)
            assertTrue(buffer.read(step))
            for (i in 0 until SoundBuffer.STEP) {
                most = maxOf(most, kotlin.math.abs(step[i * 2] - last))
                last = step[i * 2].toInt()
            }
        }
        assertTrue("a jump of $most", most < 200)
        assertTrue("${buffer.delayMs} ms late", buffer.delayMs < 150)
    }

    @Test
    fun `an hour with a PC clock that runs slower or faster has no gaps and no growing delay`() {
        for (speed in listOf(9.998, 10.002)) {
            buffer.clear()
            play(3) { speed }
            assertEquals("silent steps at $speed", 0, play(3600) { speed })
            assertTrue("${buffer.delayMs} ms late at $speed", buffer.delayMs < 150)
        }
    }

    @Test
    fun `a network that keeps running dry gets more spare, a pause on the PC does not`() {
        play(3) { 10.0 }
        val before = buffer.spareMs
        repeat(5) {
            buffer.quiet()
            play(2) { 0.0 }
            play(2) { 10.0 }
        }
        assertEquals(before, buffer.spareMs)

        repeat(5) { play(2) { i -> if (i % 100 < 9) 0.0 else if (i % 100 == 9) 100.0 else 10.0 } }
        assertTrue("spare is still ${buffer.spareMs} ms", buffer.spareMs > before)
        assertEquals(0, play(20) { i -> if (i % 100 < 9) 0.0 else if (i % 100 == 9) 100.0 else 10.0 })
    }

    /** Every [every] seconds nothing comes for [stall] ms, then all of it at once. */
    private fun stalls(seconds: Int, every: Int, stall: Int) = play(seconds) { i ->
        val at = i % (every * 100)
        if (at < stall / 10 - 1) 0.0 else if (at == stall / 10 - 1) stall.toDouble() else 10.0
    }

    @Test
    fun `one bad minute does not leave the sound late for good`() {
        play(3) { 10.0 }
        val before = buffer.spareMs
        stalls(60, 3, 160)
        assertTrue("the bad minute asked for more", buffer.spareMs > before)
        buffer.clear() // and connected again
        play(1) { 10.0 }
        assertEquals(0, play(300) { 10.0 })
        assertEquals(before, buffer.spareMs)
        assertTrue("${buffer.delayMs} ms late", buffer.delayMs <= before + 20)
    }

    @Test
    fun `trying with less delay does not break up a network that needs it`() {
        stalls(60, 7, 130)
        assertEquals("stalls every 7 s", 0, stalls(1800, 7, 130))
        // Rarer than the wait before less is tried: it is tried, fails, and is then left alone for longer.
        val gaps = stalls(3600, 45, 130)
        assertTrue("$gaps silent steps in an hour", gaps < 60)
    }

    @Test
    fun `a beep shorter than the buffer is still heard`() {
        send(20 * 48, 9000)
        assertFalse(buffer.read(step))
        buffer.quiet()
        assertTrue(buffer.read(step))
        assertTrue(step.any { it > 8000 })
    }

    @Test
    fun `sound that stops fades out instead of clicking`() {
        send(4800, 20000)
        var last = 0
        while (buffer.read(step)) last = step[step.size - 2].toInt()
        assertTrue("ends at $last", last < 200)
    }
}
