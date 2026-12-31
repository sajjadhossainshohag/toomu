package io.github.toomu.audiobridge

/**
 * The PC's sound between the network and the speaker (48 kHz, stereo, 16 bit). The network brings it in
 * bursts; the player takes 10 ms at a time and must never wait.
 *
 * What stays in the buffer at its lowest point in each second is the delay nobody needs: more of it than
 * [spare] is played off a little faster (0.5 %, not heard), less is built up a little slower. So the phone's
 * and the PC's clocks may differ. The delay a network hiccup leaves (all that was late comes at once) is cut
 * out, one part blending into the other: a video on the PC would otherwise stay out of step with its sound.
 * Running empty means [spare] was too small for this network: it grows. After a calm while less is tried
 * again, and when that was too little, the next try waits twice as long.
 */
internal class SoundBuffer {
    companion object {
        const val RATE = 48000
        /** Bytes of one frame: two 16-bit samples. */
        const val FRAME = 4
        /** Frames the player takes at a time: 10 ms. */
        const val STEP = 480
        private const val MS = RATE / 1000
        private const val MIN_SPARE = 40 * MS
        private const val MAX_SPARE = 200 * MS
        /** More delay than this is cut out: catching up by speed would take too long. */
        private const val JUMP = 80 * MS
        private const val CAPACITY = 2 * RATE
        /** Frames taken more or less than [STEP] while catching up. */
        private const val NUDGE = 2
        private const val WINDOW = 100
        /** After a gap: what was late has come by then. */
        private const val FIRST_WINDOW = 20
        /** [spare] grows and shrinks by this. */
        private const val MORE = 20 * MS
        /** Steps without a gap before less is tried: 30 s, up to 16 minutes. */
        private const val CALM = 3000
        private const val MAX_CALM = 32 * CALM
    }

    private val ring = ShortArray(CAPACITY * 2)
    private var head = 0
    private var size = 0
    private var filling = true
    private var idle = true
    private var spare = MIN_SPARE
    private var lowest = Int.MAX_VALUE
    private var steps = 0
    private var window = FIRST_WINDOW
    private var nudge = 0
    private var cut = 0
    private var calm = 0
    private var patience = CALM
    private var worst = Int.MAX_VALUE
    private var lowered = false
    private val before = ShortArray(STEP * 2)

    val delayMs: Int @Synchronized get() = size / MS
    val spareMs: Int @Synchronized get() = spare / MS

    /** Sound from the PC: little-endian samples, whole frames. */
    @Synchronized
    fun write(data: ByteArray, length: Int) {
        val frames = length / FRAME
        if (frames == 0) return
        idle = false
        val from = maxOf(0, frames - CAPACITY)
        val over = size + (frames - from) - CAPACITY
        if (over > 0) drop(over)
        var at = (head + size) % CAPACITY
        for (i in from until frames) {
            val b = i * FRAME
            ring[at * 2] = ((data[b].toInt() and 0xff) or (data[b + 1].toInt() shl 8)).toShort()
            ring[at * 2 + 1] = ((data[b + 2].toInt() and 0xff) or (data[b + 3].toInt() shl 8)).toShort()
            if (++at == CAPACITY) at = 0
        }
        size += frames - from
    }

    /** Nothing plays on the PC: running empty now says nothing about the network. */
    @Synchronized
    fun quiet() {
        idle = true
    }

    /** The connection starts again. */
    @Synchronized
    fun clear() {
        head = 0
        size = 0
        restart()
        idle = true
        // Maybe another network: less is tried soon.
        calm = 0
        patience = CALM
        worst = Int.MAX_VALUE
        lowered = false
    }

    /** The next 10 ms into [out] ([STEP] frames): the PC's sound, or silence while there is none. */
    @Synchronized
    fun read(out: ShortArray): Boolean {
        if (filling) {
            if (size < spare + STEP) {
                out.fill(0)
                // Sound that ended before it filled the buffer (a click, a short beep) is played too.
                if (!idle || size < STEP) return false
            }
            filling = false
            take(STEP, out)
            fade(out, up = true)
            return true
        }
        if (size < STEP + NUDGE) {
            val left = size
            out.fill(0)
            if (left > 0) {
                copy(left, out)
                fade(out, up = false, frames = left)
            }
            if (!idle) ranDry()
            restart()
            return left > 0
        }
        if (cut > 0) blendOver(out) else take(STEP + nudge, out)
        lowest = minOf(lowest, size)
        if (++steps == window) settle()
        return true
    }

    private fun ranDry() {
        spare = minOf(MAX_SPARE, spare + MORE)
        if (lowered) patience = minOf(MAX_CALM, patience * 2)
        lowered = false
        calm = 0
        worst = Int.MAX_VALUE
    }

    private fun settle() {
        worst = minOf(worst, lowest)
        calm += steps
        if (calm >= patience) {
            // Even at its worst there was enough left for a step down.
            if (spare > MIN_SPARE && worst >= 2 * MORE) {
                spare = maxOf(MIN_SPARE, spare - MORE)
                lowered = true
            }
            calm = 0
            worst = Int.MAX_VALUE
        }
        val extra = lowest - spare
        nudge = when {
            extra > JUMP -> { cut = extra; 0 }
            extra > 10 * MS -> NUDGE
            extra < -10 * MS -> -NUDGE
            else -> 0
        }
        lowest = Int.MAX_VALUE
        steps = 0
        window = WINDOW
    }

    /** Leaves [cut] frames out: the sound before it goes over into the sound after it. */
    private fun blendOver(out: ShortArray) {
        copy(STEP, before)
        drop(minOf(cut, size - STEP) - STEP)
        cut = 0
        copy(STEP, out)
        for (i in 0 until STEP) {
            for (at in i * 2..i * 2 + 1) out[at] = ((before[at] * (STEP - i) + out[at] * i) / STEP).toShort()
        }
    }

    private fun restart() {
        filling = true
        nudge = 0
        cut = 0
        window = FIRST_WINDOW
        lowest = Int.MAX_VALUE
        steps = 0
    }

    private fun drop(frames: Int) {
        head = (head + frames) % CAPACITY
        size -= frames
    }

    private fun copy(frames: Int, out: ShortArray) {
        for (i in 0 until frames) {
            val at = (head + i) % CAPACITY
            out[i * 2] = ring[at * 2]
            out[i * 2 + 1] = ring[at * 2 + 1]
        }
        drop(frames)
    }

    /** [frames] of the buffer as [STEP] frames of [out], stretched by the difference. */
    private fun take(frames: Int, out: ShortArray) {
        if (frames == STEP) return copy(frames, out)
        for (i in 0 until STEP) {
            // The first and last frames stay themselves, so the steps still join up.
            val spot = i.toLong() * (frames - 1) * 65536 / (STEP - 1)
            val whole = (spot shr 16).toInt()
            val part = (spot and 0xffff).toInt()
            val a = (head + whole) % CAPACITY
            val b = (head + minOf(whole + 1, frames - 1)) % CAPACITY
            for (side in 0..1) {
                val from = ring[a * 2 + side].toInt()
                val to = ring[b * 2 + side].toInt()
                out[i * 2 + side] = (from + ((to - from).toLong() * part shr 16)).toInt().toShort()
            }
        }
        drop(frames)
    }

    /** Sound that starts or stops at full height clicks. */
    private fun fade(out: ShortArray, up: Boolean, frames: Int = STEP) {
        for (i in 0 until frames) {
            val part = if (up) i else frames - 1 - i
            out[i * 2] = (out[i * 2] * part / frames).toShort()
            out[i * 2 + 1] = (out[i * 2 + 1] * part / frames).toShort()
        }
    }
}
