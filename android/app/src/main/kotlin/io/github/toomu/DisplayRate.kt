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
    fun pick(modes: List<Mode>, current: Mode?, powerSave: Boolean, inPip: Boolean = false): Mode? {
        if (powerSave || inPip || current == null) return null
        return modes
            .filter { it.width == current.width && it.height == current.height }
            .maxByOrNull { it.refreshRate }
    }

    /** "120 Hz" (a 119.88 Hz mode is called 120 Hz, as the phone's settings do). */
    fun label(hz: Float): String = "${hz.roundToInt()} Hz"

    /** The log line: "[Display] 120 Hz (modes 60/90/120 Hz)", or why the system's rate stays. */
    fun line(modes: List<Mode>, current: Mode?, picked: Mode?, powerSave: Boolean): String {
        val rates = modes
            .filter { current == null || (it.width == current.width && it.height == current.height) }
            .map { it.refreshRate.roundToInt() }
            .distinct()
            .sorted()
            .joinToString("/")
        val all = if (rates.isEmpty()) "" else " (modes $rates Hz)"
        return when {
            picked != null -> "[Display] ${label(picked.refreshRate)}$all"
            powerSave -> "[Display] battery saver on: the system's rate${current?.let { ", ${label(it.refreshRate)}" } ?: ""}$all"
            else -> "[Display] the system's rate${current?.let { ", ${label(it.refreshRate)}" } ?: ""}$all"
        }
    }
}
