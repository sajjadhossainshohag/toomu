package io.github.toomu

import kotlin.math.roundToInt

/**
 * Many phones (Xiaomi, OnePlus, Samsung, HONOR…) run an app at 60 Hz unless its window asks for a faster
 * display mode, so scrolling and the player's controls stepped on a 90/120 Hz screen. MainActivity asks for
 * the fastest mode at the screen's current resolution (`preferredDisplayModeId`); battery saver keeps the
 * system's choice. The phone's own settings still win: a peak refresh rate set to 60 Hz caps the request.
 */
object DisplayRate {
    /** One of the display's modes (Display.Mode): its physical size, which doesn't turn with the screen. */
    data class Mode(val id: Int, val width: Int, val height: Int, val refreshRate: Float)

    /**
     * The mode to ask for: the fastest one at [current]'s resolution (a mode that changes the resolution
     * is never picked), or null to leave the choice to the system (battery saver on, nothing known, or a
     * picture-in-picture window: it is the screen's top window, so its request would hold the whole screen at
     * the fastest rate while another app is in front).
     */
    fun pick(modes: List<Mode>, current: Mode?, powerSave: Boolean, inPip: Boolean = false, videoFps: Float? = null): Mode? {
        if (powerSave || inPip || current == null) return null
        val same = modes.filter { it.width == current.width && it.height == current.height }
        if (videoFps != null && videoFps > 0f) forVideo(same, videoFps)?.let { return it }
        return same.maxByOrNull { it.refreshRate }
    }

    /** Slowest rate the player screen goes down to: below it the controls and a seek would look choppy. */
    private const val MIN_VIDEO_HZ = 47.5f

    /**
     * The screen rate for a video playing full screen (the player sends its frame rate): the slowest mode of at
     * least [MIN_VIDEO_HZ] that shows every frame for the same time (24 fps → 48 Hz, 25 → 50, 30 → 60), but
     * never above 60 Hz when a 60 Hz mode exists (24 fps on a 60/90/120 Hz phone: 60 Hz with 3:2 pulldown, as on a
     * TV, instead of 120 Hz). With no such mode, the slowest from [MIN_VIDEO_HZ] up. A 120 Hz screen redrawing 120
     * times a second for a 30 fps video costs battery that YouTube's own player doesn't spend.
     */
    private fun forVideo(same: List<Mode>, fps: Float): Mode? {
        val usable = same.filter { it.refreshRate >= MIN_VIDEO_HZ }.sortedBy { it.refreshRate }
        if (usable.isEmpty()) return null
        fun multiple(hz: Float): Boolean {
            val n = (hz / fps).roundToInt()
            return n >= 1 && kotlin.math.abs(hz - n * fps) <= hz * 0.01f
        }
        val sixty = usable.firstOrNull { it.refreshRate <= 60.5f }
        val exact = usable.firstOrNull { multiple(it.refreshRate) }
        return when {
            exact != null && (exact.refreshRate <= 60.5f || sixty == null) -> exact
            sixty != null -> usable.last { it.refreshRate <= 60.5f }
            else -> usable.first()
        }
    }

    /** "120 Hz" (a 119.88 Hz mode is called 120 Hz, as the phone's settings do). */
    fun label(hz: Float): String = "${hz.roundToInt()} Hz"

    /** The log line: "[Display] 120 Hz (modes 60/90/120 Hz)", or why the system's rate stays. */
    fun line(modes: List<Mode>, current: Mode?, picked: Mode?, powerSave: Boolean, videoFps: Float? = null): String {
        val rates = modes
            .filter { current == null || (it.width == current.width && it.height == current.height) }
            .map { it.refreshRate.roundToInt() }
            .distinct()
            .sorted()
            .joinToString("/")
        val all = if (rates.isEmpty()) "" else " (modes $rates Hz)"
        return when {
            picked != null && videoFps != null && videoFps > 0f ->
                "[Display] video ${fpsLabel(videoFps)} fps → screen ${label(picked.refreshRate)}$all"
            picked != null -> "[Display] ${label(picked.refreshRate)}$all"
            powerSave -> "[Display] battery saver on: the system's rate${current?.let { ", ${label(it.refreshRate)}" } ?: ""}$all"
            else -> "[Display] the system's rate${current?.let { ", ${label(it.refreshRate)}" } ?: ""}$all"
        }
    }

    /** "30", "23.98". */
    fun fpsLabel(fps: Float): String {
        val whole = fps.roundToInt()
        return if (kotlin.math.abs(fps - whole) < 0.01f) "$whole" else String.format(java.util.Locale.ROOT, "%.2f", fps).trimEnd('0')
    }
}
