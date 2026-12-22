package io.github.toomu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class RunGateTest {
    private val gate = RunGate()

    @Test
    fun `nothing running - yt-dlp is replaced at once`() {
        var replaced = 0
        assertTrue(gate.whenIdle { replaced++ })
        assertEquals(1, replaced)
    }

    @Test
    fun `an update during two downloads waits for the last of them`() {
        var replaced = 0
        gate.run {
            gate.run { assertFalse(gate.whenIdle { replaced++ }) }
            assertEquals("one download still reads the old file", 0, replaced)
        }
        assertEquals(1, replaced)
        gate.run { }
        assertEquals("only once", 1, replaced)
    }

    @Test
    fun `a failed download still lets the waiting update in`() {
        var replaced = 0
        runCatching {
            gate.run<Unit> {
                gate.whenIdle { replaced++ }
                throw IllegalStateException("download failed")
            }
        }
        assertEquals(1, replaced)
    }

    @Test
    fun `a lookup started during the replacement waits for it`() {
        val inside = CountDownLatch(1)
        val order = mutableListOf<String>()
        val replacing = thread {
            gate.whenIdle {
                inside.countDown()
                Thread.sleep(200)
                synchronized(order) { order += "replaced" }
            }
        }
        inside.await(5, TimeUnit.SECONDS)
        gate.run { synchronized(order) { order += "lookup" } }
        replacing.join()
        assertEquals(listOf("replaced", "lookup"), order)
    }
}
