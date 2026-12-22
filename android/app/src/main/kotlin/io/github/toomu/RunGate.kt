package io.github.toomu

/**
 * Lets yt-dlp's file be replaced only while no yt-dlp runs: Python reads its modules from that file as it goes,
 * so a run would break halfway. Runs never wait for each other, only for a replacement under way (a second or
 * two). Free of Android so it can be unit-tested on the JVM.
 */
class RunGate {
    private val lock = Any()
    private var active = 0
    private var waiting: (() -> Unit)? = null

    fun <T> run(block: () -> T): T {
        synchronized(lock) { active++ }
        try {
            return block()
        } finally {
            synchronized(lock) {
                active--
                if (active == 0) waiting?.let {
                    waiting = null
                    it()
                }
            }
        }
    }

    /**
     * Runs [replace] now (true), or once the last run under way ends (false; a later call takes its place).
     * [replace] must not throw when it is run later, nor call [run].
     */
    fun whenIdle(replace: () -> Unit): Boolean = synchronized(lock) {
        waiting = null
        if (active == 0) {
            replace()
            true
        } else {
            waiting = replace
            false
        }
    }
}
