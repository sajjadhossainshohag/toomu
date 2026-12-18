package io.github.toomu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DisplayRateTest {
    private val fhd60 = DisplayRate.Mode(1, 1080, 2400, 60f)
    private val fhd90 = DisplayRate.Mode(2, 1080, 2400, 90f)
    private val fhd120 = DisplayRate.Mode(3, 1080, 2400, 120.00001f)
    private val qhd60 = DisplayRate.Mode(4, 1440, 3200, 60f)
    private val qhd144 = DisplayRate.Mode(5, 1440, 3200, 144f)

    @Test
    fun `a 120 Hz phone runs the app at 120 Hz, not the 60 Hz it starts in`() {
        assertEquals(fhd120, DisplayRate.pick(listOf(fhd60, fhd90, fhd120), fhd60, powerSave = false))
    }

    @Test
    fun `a faster mode at another resolution is never picked`() {
        // Samsung's FHD+ setting with a 144 Hz mode only at QHD+: the screen keeps its resolution.
        assertEquals(fhd120, DisplayRate.pick(listOf(qhd60, qhd144, fhd60, fhd120), fhd60, powerSave = false))
        assertEquals(qhd144, DisplayRate.pick(listOf(qhd60, qhd144, fhd60, fhd120), qhd60, powerSave = false))
    }

    @Test
    fun `battery saver keeps the system's rate`() {
        assertNull(DisplayRate.pick(listOf(fhd60, fhd120), fhd60, powerSave = true))
    }

    @Test
    fun `already at the fastest mode it stays there instead of handing back to the system`() {
        assertEquals(fhd120, DisplayRate.pick(listOf(fhd60, fhd120), fhd120, powerSave = false))
    }

    @Test
    fun `a video in picture-in-picture leaves the screen's rate to the app in front`() {
        // The PiP window is the top window: its 120 Hz request held the whole screen at 120 Hz over other apps.
        assertNull(DisplayRate.pick(listOf(fhd60, fhd120), fhd60, powerSave = false, inPip = true))
    }

    @Test
    fun `a 60 Hz only phone picks its one mode`() {
        assertEquals(fhd60, DisplayRate.pick(listOf(fhd60), fhd60, powerSave = false))
        assertNull(DisplayRate.pick(emptyList(), null, powerSave = false))
    }

    @Test
    fun `the diagnostics line names the rate and the modes at this resolution`() {
        val modes = listOf(fhd60, fhd90, fhd120, qhd144)
        assertEquals("[Display] 120 Hz (modes 60/90/120 Hz)", DisplayRate.line(modes, fhd60, fhd120, powerSave = false))
        assertEquals(
            "[Display] battery saver on: the system's rate, 60 Hz (modes 60/90/120 Hz)",
            DisplayRate.line(modes, fhd60, null, powerSave = true),
        )
        assertEquals("120 Hz", DisplayRate.label(119.88f))
    }

    private val fhd48 = DisplayRate.Mode(6, 1080, 2400, 48f)
    private val fhd50 = DisplayRate.Mode(7, 1080, 2400, 50f)
    private val fhd30 = DisplayRate.Mode(8, 1080, 2400, 30f)

    @Test
    fun `a 30 fps video full screen runs the screen at 60 Hz, not 120`() {
        val modes = listOf(fhd60, fhd90, fhd120)
        assertEquals(fhd60, DisplayRate.pick(modes, fhd120, powerSave = false, videoFps = 30f))
        assertEquals(fhd60, DisplayRate.pick(modes, fhd120, powerSave = false, videoFps = 29.97f))
        assertEquals(fhd60, DisplayRate.pick(modes, fhd120, powerSave = false, videoFps = 60f))
        // Without a video the app asks for the fastest again.
        assertEquals(fhd120, DisplayRate.pick(modes, fhd60, powerSave = false, videoFps = null))
    }

    @Test
    fun `film runs at 48 Hz where the phone has it, else 60 Hz rather than 120`() {
        assertEquals(fhd48, DisplayRate.pick(listOf(fhd48, fhd60, fhd120), fhd120, powerSave = false, videoFps = 23.976f))
        assertEquals(fhd60, DisplayRate.pick(listOf(fhd60, fhd90, fhd120), fhd120, powerSave = false, videoFps = 24f))
        assertEquals(fhd50, DisplayRate.pick(listOf(fhd50, fhd60, fhd120), fhd120, powerSave = false, videoFps = 25f))
        // 25 fps with no 50 Hz mode: 60 Hz.
        assertEquals(fhd60, DisplayRate.pick(listOf(fhd60, fhd90, fhd120), fhd120, powerSave = false, videoFps = 25f))
    }

    @Test
    fun `a video never takes the screen below 48 Hz or off its resolution`() {
        assertEquals(fhd60, DisplayRate.pick(listOf(fhd30, fhd60, fhd120), fhd60, powerSave = false, videoFps = 30f))
        assertEquals(qhd60, DisplayRate.pick(listOf(qhd60, qhd144, fhd60, fhd120), qhd144, powerSave = false, videoFps = 30f))
        // A phone without a 60 Hz mode: the slowest that shows every frame evenly.
        assertEquals(fhd90, DisplayRate.pick(listOf(fhd90, fhd120), fhd120, powerSave = false, videoFps = 30f))
    }

    @Test
    fun `battery saver and picture-in-picture keep the system's rate during a video too`() {
        assertNull(DisplayRate.pick(listOf(fhd60, fhd120), fhd60, powerSave = true, videoFps = 30f))
        assertNull(DisplayRate.pick(listOf(fhd60, fhd120), fhd60, powerSave = false, inPip = true, videoFps = 30f))
    }

    @Test
    fun `the diagnostics line says the video's rate and the screen's`() {
        val modes = listOf(fhd60, fhd90, fhd120)
        assertEquals(
            "[Display] video 30 fps → screen 60 Hz (modes 60/90/120 Hz)",
            DisplayRate.line(modes, fhd120, fhd60, powerSave = false, videoFps = 30f),
        )
        assertEquals("23.98", DisplayRate.fpsLabel(23.976f))
    }
}
