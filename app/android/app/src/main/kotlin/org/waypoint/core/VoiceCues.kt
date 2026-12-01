package org.waypoint.core

import java.util.Locale
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * What voice cues say and when (Settings, Voice cues; lib/voice_cues.dart encodes the same
 * choices). [often]: 0 every half unit, 1 every unit, 2 every two units, 3 every 5 minutes,
 * 4 every 10 minutes. [rate]: 0 slower, 1 normal, 2 faster. [flags]: which parts are spoken.
 */
data class VoiceOptions(val often: Int = 1, val rate: Int = 1, val flags: Int = ALL) {
    companion object {
        const val TIME = 1
        const val SPLIT = 2
        const val PACE = 4
        const val HR = 8
        const val START_STOP = 16
        const val PAUSE = 32
        const val LAPS = 64
        const val ROUTE = 128
        const val INTERVALS = 256
        const val ALL = 511

        /** From "o1;r1;f511"; anything unreadable keeps its default. */
        fun parse(s: String?): VoiceOptions {
            var o = VoiceOptions()
            for (part in s.orEmpty().split(';')) {
                val v = part.drop(1).toIntOrNull() ?: continue
                o = when (part.firstOrNull()) {
                    'o' -> o.copy(often = v.coerceIn(0, 4))
                    'r' -> o.copy(rate = v.coerceIn(0, 2))
                    'f' -> o.copy(flags = v and ALL)
                    else -> o
                }
            }
            return o
        }
    }

    fun has(flag: Int) = flags and flag != 0
}

/**
 * Spoken updates during a recording (the sport's "Sound cues" option), through [speaker]: at
 * each half, one or two kilometres or miles, or every 5 or 10 minutes of moving time, as chosen;
 * when the recording starts, pauses, resumes, auto-pauses and finishes; at each lap; off route
 * and back. Splits are taken from the recording's own numbers about every second, the moment a
 * distance is passed worked out between two readings, so they are not seconds late.
 */
class VoiceCues(
    private val speaker: (String) -> Unit,
    private val imperial: Boolean,
    /** Rides hear their speed, everything else its pace. */
    private val ride: Boolean,
    private val options: VoiceOptions,
) {
    private val unitM = if (imperial) 1609.344 else 1000.0
    private val stepM = unitM * when (options.often) {
        0 -> 0.5
        2 -> 2.0
        else -> 1.0
    }
    private val stepMs = when (options.often) {
        3 -> 5 * 60_000L
        4 -> 10 * 60_000L
        else -> 0L
    }
    private var next = -1.0
    private var lastD = 0.0
    private var lastMoving = 0L
    private var markMoving = 0L
    private var markD = 0.0
    private var state = ""

    private fun say(text: String) {
        if (text.isNotBlank()) speaker(text)
    }

    /** Called about every second with the recording's totals and state. */
    fun update(distanceM: Double, movingMs: Long, hr: Int?, state: String) {
        stateChanged(state)
        if (next < 0) {
            // First reading (or after the service restarted): count on from here.
            next = if (stepMs > 0) {
                (floor(movingMs.toDouble() / stepMs) + 1) * stepMs
            } else {
                (floor(distanceM / stepM) + 1) * stepM
            }
            lastD = distanceM
            lastMoving = movingMs
            markMoving = movingMs
            markD = distanceM
            return
        }
        if (stepMs > 0) {
            if (movingMs >= next) {
                val at = next.toLong()
                // The distance when the time was passed, between the two readings.
                val f = if (movingMs > lastMoving) (at - lastMoving).toDouble() / (movingMs - lastMoving) else 1.0
                val d = lastD + (distanceM - lastD) * f.coerceIn(0.0, 1.0)
                say(timeCue(at, d, d - markD, distanceM, movingMs, hr))
                markMoving = at
                markD = d
                next = (floor(movingMs.toDouble() / stepMs) + 1) * stepMs
            }
        } else if (distanceM >= next) {
            val f = if (distanceM > lastD) (next - lastD) / (distanceM - lastD) else 1.0
            val at = lastMoving + ((movingMs - lastMoving) * f.coerceIn(0.0, 1.0)).roundToLong()
            say(distanceCue(next, at, at - markMoving, distanceM, movingMs, hr))
            markMoving = at
            markD = next
            next = (floor(distanceM / stepM) + 1) * stepM
        }
        lastD = distanceM
        lastMoving = movingMs
    }

    private fun stateChanged(now: String) {
        val was = state
        state = now
        if (was.isEmpty() || was == now || !options.has(VoiceOptions.PAUSE)) return
        say(
            when {
                now == "paused" -> "Paused."
                now == "auto_paused" -> "Auto-paused."
                was == "paused" -> "Resumed."
                else -> "Moving again."
            },
        )
    }

    fun started() {
        if (options.has(VoiceOptions.START_STOP)) say("Recording started.")
    }

    fun finished(distanceM: Double, movingMs: Long) {
        if (!options.has(VoiceOptions.START_STOP)) return
        say("Recording finished. ${amount(distanceM)} in ${spokenTime(movingMs)}.")
    }

    /** Lap [number] (the one just ended) took [ms] of moving time. */
    fun lap(number: Int, ms: Long) {
        if (options.has(VoiceOptions.LAPS)) say("Lap $number, ${spokenTime(ms)}.")
    }

    fun route(off: Boolean) {
        if (options.has(VoiceOptions.ROUTE)) say(if (off) "Off route." else "Back on route.")
    }

    /** A turn on the followed route ("Left in 150 metres.", "Turn left now."). */
    fun turn(text: String) {
        if (options.has(VoiceOptions.ROUTE)) say(text)
    }

    /** "Mile 3 in 27 minutes 40. Last mile, 9 minutes 5. Average pace, 9 13 a mile. Heart rate 148." */
    internal fun distanceCue(atM: Double, atMs: Long, splitMs: Long, d: Double, moving: Long, hr: Int?): String {
        val parts = mutableListOf<String>()
        if (options.has(VoiceOptions.TIME)) {
            val units = atM / unitM
            val whole = (units - floor(units)) < 0.01
            parts += if (whole) {
                "${unitName(true)} ${units.roundToInt()} in ${spokenTime(atMs)}."
            } else {
                "${number(units)} ${unitName(false, plural = true)} in ${spokenTime(atMs)}."
            }
        }
        if (options.has(VoiceOptions.SPLIT)) {
            val stretch = when (options.often) {
                0 -> "half ${unitName(false)}"
                2 -> "2 ${unitName(false, plural = true)}"
                else -> unitName(false)
            }
            parts += "Last $stretch, ${spokenTime(splitMs)}."
        }
        if (options.has(VoiceOptions.PACE)) parts += average(d, moving)
        if (options.has(VoiceOptions.HR) && hr != null) parts += "Heart rate $hr."
        return parts.filter { it.isNotEmpty() }.joinToString(" ")
    }

    /** "25 minutes. 2.7 miles so far. Last 5 minutes, 0.55 miles." */
    internal fun timeCue(atMs: Long, atM: Double, splitM: Double, d: Double, moving: Long, hr: Int?): String {
        val parts = mutableListOf<String>()
        if (options.has(VoiceOptions.TIME)) parts += "${spokenTime(atMs)}. ${amount(atM)} so far."
        if (options.has(VoiceOptions.SPLIT)) {
            parts += "Last ${if (options.often == 4) 10 else 5} minutes, ${amount(splitM, fine = true)}."
        }
        if (options.has(VoiceOptions.PACE)) parts += average(d, moving)
        if (options.has(VoiceOptions.HR) && hr != null) parts += "Heart rate $hr."
        return parts.filter { it.isNotEmpty() }.joinToString(" ")
    }

    /** "Average pace, 9 13 a mile." or, riding, "Average speed, 17.2 miles an hour." */
    private fun average(d: Double, moving: Long): String {
        if (d < 50 || moving <= 0) return ""
        return if (ride) {
            val perHour = d / unitM / (moving / 3_600_000.0)
            "Average speed, ${String.format(Locale.US, "%.1f", perHour)} ${unitName(false, plural = true)} an hour."
        } else {
            val s = ((moving / 1000.0) / (d / unitM)).roundToInt()
            val m = s / 60
            val sec = s % 60
            val tail = when {
                sec == 0 -> "$m minutes"
                sec < 10 -> "$m oh $sec"
                else -> "$m $sec"
            }
            "Average pace, $tail a ${unitName(false)}."
        }
    }

    private fun unitName(capital: Boolean, plural: Boolean = false): String {
        val w = if (imperial) "mile" else "kilometre"
        val p = if (plural) "${w}s" else w
        return if (capital) p.replaceFirstChar { it.uppercase() } else p
    }

    /** "2.7 miles", "1 mile", "0.55 miles" ([fine]: two decimals under 1). */
    private fun amount(m: Double, fine: Boolean = false): String {
        val u = m / unitM
        val text = if (fine && u < 1) String.format(Locale.US, "%.2f", u) else number(u)
        return if (text == "1") "1 ${unitName(false)}" else "$text ${unitName(false, plural = true)}"
    }

    /** One decimal without a trailing zero: "2.5", "3". */
    private fun number(v: Double): String {
        val t = String.format(Locale.US, "%.1f", v)
        return if (t.endsWith(".0")) t.dropLast(2) else t
    }
}

/**
 * A time as it is said: "27 minutes 40", "9 minutes 5", "45 seconds", "1 hour 2 minutes",
 * "1 hour 2 minutes 5", "25 minutes".
 */
fun spokenTime(ms: Long): String {
    val s = ((ms + 500) / 1000).coerceAtLeast(0)
    val h = s / 3600
    val m = s / 60 % 60
    val sec = s % 60
    if (h == 0L && m == 0L) return "$sec ${if (sec == 1L) "second" else "seconds"}"
    val parts = mutableListOf<String>()
    if (h > 0) parts += "$h ${if (h == 1L) "hour" else "hours"}"
    if (m > 0 || h > 0) parts += "$m ${if (m == 1L) "minute" else "minutes"}"
    if (sec > 0) parts += "$sec"
    return parts.joinToString(" ")
}
