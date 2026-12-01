package org.waypoint.waypoint_app

/**
 * What the home-screen widgets show, and which layout each uses at a size: plain Kotlin, so it
 * is unit-tested on the computer (HomeWidgets.kt draws it; WidgetData.kt reads it from the
 * app's snapshot). Nothing here is a place or a route.
 */

/**
 * The layouts a widget has: one cell (TINY), one cell wide and two or more tall (COLUMN), a row
 * (ROW), two rows (SQUARE), and two rows clearly wider than tall (WIDE).
 */
enum class WidgetShape { TINY, COLUMN, ROW, SQUARE, WIDE }

object WidgetSizes {
    /**
     * The layout for a widget [w] by [h] dp. One home-screen row is about 95 to 125 dp tall
     * (Pixel to Samsung), so two rows start at [TWO_ROWS]; a cell is 57 to 100 dp wide, so a row
     * of two cells starts at 120 dp. WIDE needs two rows and a width of 1.3 times the height or
     * more (a 4 x 2 on any phone; a tablet's square 2 x 2 stays SQUARE).
     */
    fun shape(w: Float, h: Float): WidgetShape = when {
        h >= TWO_ROWS && w >= 220f && w >= 1.3f * h -> WidgetShape.WIDE
        // Much taller than wide (one cell on a phone, or on a tablet with its bigger cells): a column.
        h >= TWO_ROWS && (w < 120f || w < 0.75f * h) -> WidgetShape.COLUMN
        h >= TWO_ROWS -> WidgetShape.SQUARE
        w >= 120f -> WidgetShape.ROW
        else -> WidgetShape.TINY
    }

    const val TWO_ROWS = 150f

    /**
     * Heights of the seven day bars, 0 to 1: the biggest day full, a day with nothing a short
     * stub (so the week still reads as seven days), never less than a visible sliver otherwise.
     */
    fun bars(perDay: List<Double>): List<Float> {
        val days = (0 until 7).map { perDay.getOrNull(it)?.takeIf { v -> v.isFinite() && v > 0 } ?: 0.0 }
        val top = days.maxOrNull() ?: 0.0
        return days.map { v ->
            when {
                v <= 0.0 || top <= 0.0 -> STUB
                else -> (v / top).toFloat().coerceIn(MIN_BAR, 1f)
            }
        }
    }

    /**
     * Whether [now] falls in the week from [startMs] to [endMs] (the next week's start, as the app
     * worked it out on the calendar). Without an end (an older app), seven days of 24 hours.
     */
    fun weekIsCurrent(startMs: Long, endMs: Long, now: Long): Boolean {
        if (startMs <= 0L) return false
        val end = if (endMs > startMs) endMs else startMs + 7L * 86_400_000L
        return now in startMs until end
    }

    /**
     * "Today", "Yesterday" or "3 days ago" for an activity that began at [startMs], counted on the
     * calendar from [today] (so it stays right while the widget waits for the app); null from a
     * week on, or without a time, when the app's own date is shown.
     */
    fun ago(startMs: Long, today: java.time.LocalDate, zone: java.time.ZoneId): String? {
        if (startMs <= 0L) return null
        val day = java.time.Instant.ofEpochMilli(startMs).atZone(zone).toLocalDate()
        val days = java.time.temporal.ChronoUnit.DAYS.between(day, today)
        return when {
            days <= 0L -> "Today"
            days == 1L -> "Yesterday"
            days < 7L -> "$days days ago"
            else -> null
        }
    }

    const val STUB = 0.08f
    const val MIN_BAR = 0.18f
}

data class SportButton(val code: Int, val label: String, val icon: Int)

data class WeekModel(
    val big: String,
    val unit: String,
    val line: String,
    /** Share of the weekly goal done, 0 to 1, or null without a goal. */
    val goal: Double?,
    val goalText: String?,
    val perDay: List<Double>,
    val today: Int,
    val letters: List<String>,
    val streakWeeks: Int,
    val streakThisWeek: Boolean,
) {
    companion object {
        /** A new week the app has not seen yet: nothing done, the streak as it stood. */
        fun fresh(unit: String, letters: List<String>, today: Int, streakWeeks: Int) = WeekModel(
            big = "0",
            unit = unit,
            line = "Nothing yet this week",
            goal = null,
            goalText = null,
            perDay = List(7) { 0.0 },
            today = today,
            letters = letters,
            streakWeeks = streakWeeks,
            streakThisWeek = false,
        )

        val DEFAULT_LETTERS = listOf("M", "T", "W", "T", "F", "S", "S")
    }
}

data class LastModel(
    val name: String,
    val sport: String,
    val icon: Int,
    val whenText: String,
    val distance: String,
    val detail: String,
)

/** Training load (training_load.dart): the word, the three numbers, the last six weeks. */
data class LoadModel(
    val word: String,
    val learning: Boolean,
    /** Your usual day over six weeks, in points. */
    val fitness: Int,
    /** The same over about the last week. */
    val recent: Int,
    /** Recent against your usual, in percent (plus is more); null while settling or light. */
    val change: Int?,
    val fit: List<Float>,
    val tired: List<Float>,
) {
    /** The change with its sign, as the app shows it ("+21%", "−12%"). */
    val changeText: String get() = when {
        change == null -> "–"
        change > 200 -> ">+200%" // the word already says a big jump
        change > 0 -> "+$change%"
        change < 0 -> "−${-change}%" // a real minus sign
        else -> "0%"
    }
}

data class StreakModel(val weeks: Int, val best: Int, val thisWeek: Boolean, val message: String)

/** A recording in progress, for the Quick start widget's live view. */
data class LiveModel(
    val sport: Int,
    val title: String,
    val paused: Boolean,
    val elapsedMs: Long,
    val line: String,
)

/** Phosphor icon code points the widgets use (the same font as the app). */
object WidgetIcons {
    const val PLAY = 0xe3d0
    const val PAUSE = 0xe39e
    const val LAP = 0xe244
    const val FINISH = 0xea38
    const val FIRE = 0xe242
    const val CHART = 0xe154
    const val ACTIVITIES = 0xe000

    /** Run, Ride and Walk (the app's default order), for before the app has saved its own list. */
    val FIRST_SPORTS = listOf(SportButton(0, "Run", 0xed60), SportButton(1, "Ride", 0xe0d6), SportButton(2, "Walk", 0xea88))
}
