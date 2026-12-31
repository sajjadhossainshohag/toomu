package io.github.toomu.audiobridge

import kotlin.math.abs

/**
 * How many frames Android may hold before the speaker: every one is delay. It starts with 20 ms (or two of the
 * [burst]s the phone takes at a time) and gets 10 ms more when the sound broke up, up to [capacity].
 */
internal class PlaybackRoom(burst: Int, private val capacity: Int) {
    private companion object {
        const val MS = SoundBuffer.RATE / 1000
        /** Steps in which more breaks belong to the same stall. */
        const val SAME_STALL = 20
    }

    private var room = minOf(capacity, maxOf(20 * MS, 2 * burst))
    private var known = 0
    private var wait = 0

    /**
     * Before each step: [underruns] of the track so far; [quick] = Android plays it the quick way. It doesn't
     * for Bluetooth and some phones, which take the sound in large pieces and need all the room.
     */
    fun next(underruns: Int, quick: Boolean): Int {
        if (wait > 0) wait--
        if (quick && underruns > known && wait == 0) {
            room = minOf(capacity, room + 10 * MS)
            wait = SAME_STALL
        }
        known = underruns
        return if (quick) room else capacity
    }

    /** Android's sound server restarted: this phone still needs the room it needed. */
    fun newTrack() {
        known = 0
        wait = 0
    }
}

/** The delay this phone adds, for the screen: once a second, when it changed enough to notice. */
internal class DelayMeter {
    companion object {
        private const val STEPS = 100

        /**
         * Milliseconds Android still holds: [written] frames were given, and [heard] of them had been played at
         * the time [at] (nanoseconds). Null when Android's answer makes no sense (just started).
         */
        fun held(written: Long, heard: Long, at: Long, now: Long): Int? {
            val left = written - heard - (now - at) * (SoundBuffer.RATE / 1000) / 1_000_000
            return (left * 1000 / SoundBuffer.RATE).toInt().takeIf { left in 0..2L * SoundBuffer.RATE }
        }
    }

    private var sum = 0
    private var steps = 0
    private var told = Int.MIN_VALUE / 2

    fun step(bufferedMs: Int, heldMs: () -> Int): Int? {
        sum += bufferedMs
        if (++steps < STEPS) return null
        val delay = sum / STEPS + heldMs()
        sum = 0
        steps = 0
        if (abs(delay - told) < 5) return null
        told = delay
        return delay
    }

    /** Another way to the ears: what was told no longer counts. */
    fun reset() {
        sum = 0
        steps = 0
        told = Int.MIN_VALUE / 2
    }
}
