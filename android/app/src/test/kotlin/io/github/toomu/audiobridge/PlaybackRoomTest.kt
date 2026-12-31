package io.github.toomu.audiobridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** How much sound Android holds before the speaker, and the delay the screen shows. */
class PlaybackRoomTest {
    private fun ms(n: Int) = n * 48

    @Test
    fun `the phone holds 20 ms of sound instead of all it has room for`() {
        assertEquals(ms(20), PlaybackRoom(burst = 192, capacity = ms(40)).next(underruns = 0, quick = true))
        // A phone that takes 20 ms at a time needs two of those.
        assertEquals(ms(40), PlaybackRoom(burst = ms(20), capacity = ms(80)).next(0, true))
        assertEquals(ms(15), PlaybackRoom(burst = 192, capacity = ms(15)).next(0, true))
    }

    @Test
    fun `sound that breaks up gets more room, once for each time and never more than there is`() {
        val room = PlaybackRoom(192, ms(40))
        room.next(0, true)
        assertEquals(ms(30), room.next(1, true))
        repeat(500) { assertEquals(ms(30), room.next(1, true)) }
        assertEquals(ms(40), room.next(2, true))
        repeat(50) { room.next(2, true) }
        assertEquals(ms(40), room.next(3, true))
    }

    @Test
    fun `one stall that is counted several times asks for more room only once`() {
        val room = PlaybackRoom(192, ms(80))
        for (i in 0..5) room.next(i, true)
        assertEquals(ms(30), room.next(6, true))
        repeat(50) { room.next(6, true) }
        assertEquals(ms(30), room.next(6, true))
    }

    @Test
    fun `earphones Android has no quick way to keep all the room`() {
        val room = PlaybackRoom(192, ms(120))
        assertEquals(ms(120), room.next(0, quick = false)) // Bluetooth
        assertEquals(ms(120), room.next(4, quick = false))
        assertEquals(ms(20), room.next(4, quick = true)) // back on the speaker
    }

    @Test
    fun `a new track counts its underruns from nothing`() {
        val room = PlaybackRoom(192, ms(80))
        room.next(0, true)
        room.next(5, true)
        repeat(50) { room.next(5, true) }
        room.newTrack()
        assertEquals(ms(30), room.next(0, true))
        assertEquals(ms(40), room.next(1, true))
    }

    @Test
    fun `the delay is told once a second, and only when it changed enough to notice`() {
        val meter = DelayMeter()
        fun second(buffered: Int, held: Int) = (1..100).mapNotNull { meter.step(buffered) { held } }
        assertEquals(listOf(70), second(45, 25))
        assertEquals(emptyList<Int>(), second(47, 25))
        assertEquals(listOf(90), second(60, 30))
        meter.reset()
        assertEquals(listOf(90), second(60, 30))
    }

    @Test
    fun `what Android holds is what it got less what was heard by now`() {
        // 480 frames were heard 5 ms ago, 1680 were given: 1200 - 240 are left, 20 ms.
        assertEquals(20, DelayMeter.held(written = 1680, heard = 480, at = 1_000_000, now = 6_000_000))
        // A clock that just started, or an old answer, says nothing.
        assertNull(DelayMeter.held(480, 960, 0, 0))
        assertNull(DelayMeter.held(48_000L * 60, 0, 0, 0))
        assertTrue(DelayMeter.held(480, 480, 0, 0) == 0)
    }
}
