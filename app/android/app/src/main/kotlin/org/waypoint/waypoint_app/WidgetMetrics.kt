package org.waypoint.waypoint_app

/**
 * How big each part of a widget is at the size the home screen gives it, in dp and sp: plain
 * Kotlin, unit-tested (WidgetMetricsTest). Two rules from the visionary (2026-11-08): no wide
 * empty bands when a widget is resized, and the coloured shapes (the Start button, the sport
 * badge, the ring) never grow into blobs. So every coloured shape has a cap ([START_MAX] and the
 * rest), and the room a bigger widget gains goes to more to read (the week, the streak, the last
 * activity) rather than to bigger shapes. The provider files stop resizing where a layout runs
 * out of things worth showing. HomeWidgets.kt draws with these numbers.
 */
object WidgetMetrics {
    /** The Start circle. */
    const val START_MAX = 96f

    /** The Start pill's height, in a row. */
    const val PILL_MAX = 64f

    /** Another sport's button. */
    const val OTHER_MAX = 52f

    /** Last activity's sport badge. */
    const val BADGE_MAX = 64f

    /** The goal ring: in a row, and in two rows. */
    const val RING_ROW_MAX = 64f
    const val RING_MAX = 120f

    /** The streak's flame. */
    const val FLAME_MAX = 64f

    /** The padding inside a widget's card. */
    fun pad(shape: WidgetShape): Float = if (shape == WidgetShape.TINY) 8f else 12f

    /**
     * Height of one line of text at [sp], generously (a phone's font, its padding, and text a
     * little larger than designed), so a line is never cut off at the bottom.
     */
    fun line(sp: Float): Float = sp * 1.45f

    /** The largest size up to [max] at which [chars] characters of bold figures fit in [width]. */
    fun fitText(chars: Int, width: Float, max: Float, min: Float): Float =
        (width / (0.62f * chars.coerceAtLeast(1))).coerceIn(min, max)

    private fun Float.clamp(lo: Float, hi: Float) = if (hi < lo) lo else coerceIn(lo, hi)

    // ---- Quick start ----

    data class Quick(
        val button: Float,
        /** The Start button's height: a circle, or a little taller (a capsule) in a narrow column. */
        val buttonH: Float,
        val icon: Float,
        val label: Float,
        /** Size of each other sport's button, and how many show (0 to 2). */
        val other: Float,
        val others: Int,
        /** Lines about the week and the last activity under the Start button (0 to 2), at [statsSp]. */
        val stats: Int,
        val statsSp: Float,
        val contentH: Float,
        /** Two rows but wider than tall: the other sports either side of the Start button. */
        val flank: Boolean = false,
    )

    /** How many lines of [sp] fit in [room], at most [max]. */
    private fun linesIn(room: Float, sp: Float, max: Int): Int =
        (room / line(sp)).toInt().coerceIn(0, max)

    fun quick(shape: WidgetShape, w: Float, h: Float, sports: Int): Quick {
        val p = pad(shape)
        val iw = w - 2 * p
        val ih = h - 2 * p
        val more = (sports - 1).coerceIn(0, 2)
        val stat = 14f
        return when (shape) {
            WidgetShape.TINY -> {
                val b = minOf(iw, ih).clamp(36f, 64f)
                Quick(b, b, b * 0.48f, 0f, 0f, 0, 0, 0f, b)
            }
            WidgetShape.COLUMN -> {
                val b = iw.clamp(40f, 72f)
                val label = 13f
                val o = (b * 0.62f).clamp(30f, OTHER_MAX)
                val room = ih - b - 8f - line(label)
                val n = minOf(more, (room / (o + 8f)).toInt().coerceAtLeast(0))
                // A little taller than round when the column has room, never a long bar.
                val bh = (ih - 8f - line(label) - n * (o + 8f)).clamp(b, b * 1.6f)
                Quick(b, bh, b * 0.48f, label, o, n, 0, 0f, bh + 8f + line(label) + n * (o + 8f))
            }
            WidgetShape.ROW -> {
                val b = ih.clamp(36f, PILL_MAX)
                val label = (b * 0.3f).clamp(14f, 20f)
                val o = b.clamp(36f, OTHER_MAX + 4f)
                // Other sports beside the pill on a long row, the pill keeping at least 150 dp.
                val n = if (iw >= 210f) minOf(more, ((iw - 150f) / (o + 8f)).toInt()) else 0
                Quick(b, b, b * 0.42f, label, o, n, 0, 0f, b)
            }
            WidgetShape.SQUARE -> {
                val label = (ih * 0.1f).clamp(14f, 20f)
                if (more > 0 && iw >= 1.15f * ih) {
                    // Wider than tall: a sport either side of Start, the label and the week under.
                    val b = minOf(ih - 8f - line(label), (iw - 24f) / 1.9f).clamp(44f, START_MAX)
                    val o = (b * 0.5f).clamp(30f, OTHER_MAX)
                    val base = b + 8f + line(label)
                    val s = linesIn(ih - base - 6f, stat, 2)
                    return Quick(b, b, b * 0.46f, label, o, more, s, stat, base + if (s > 0) 6f + s * line(stat) else 0f, flank = true)
                }
                val b = (if (more > 0) (ih - 16f - line(label)) / 1.55f else ih - 8f - line(label))
                    .clamp(44f, minOf(START_MAX, iw * 0.75f))
                val o = if (more > 0) (b * 0.55f).clamp(30f, OTHER_MAX) else 0f
                val n = if (more > 0) minOf(more, ((iw + 8f) / (o + 8f)).toInt()) else 0
                val base = b + 8f + line(label) + if (n > 0) 8f + o else 0f
                val s = linesIn(ih - base - 6f, stat, 2)
                Quick(b, b, b * 0.46f, label, o, n, s, stat, base + if (s > 0) 6f + s * line(stat) else 0f)
            }
            WidgetShape.WIDE -> {
                val b = minOf(ih, iw * 0.4f).clamp(56f, START_MAX)
                val textW = iw - b - 16f
                // "Start strength" is the longest label.
                val label = minOf((ih * 0.14f).clamp(18f, 28f), fitText(14, textW, 28f, 14f))
                val o = (ih * 0.26f).clamp(32f, OTHER_MAX)
                val n = minOf(more, ((textW + 8f) / (o + 8f)).toInt())
                val fixed = line(label) + if (n > 0) 10f + o else 0f
                val s = linesIn(ih - fixed, stat, 2)
                Quick(b, b, b * 0.46f, label, o, n, s, stat, maxOf(b, fixed + s * line(stat)))
            }
        }
    }

    // ---- This week ----

    data class Week(
        /** The goal ring's size, or 0 without a goal. */
        val ring: Float,
        val big: Float,
        val unit: Float,
        val small: Float,
        /** Day bars: height (0 when not shown), each bar's width, and whether the letters fit. */
        val barsH: Float,
        val barW: Float,
        val letters: Boolean,
        val contentH: Float,
    )

    fun week(shape: WidgetShape, w: Float, h: Float, goal: Boolean, bigChars: Int): Week {
        val p = pad(shape)
        val iw = w - 2 * p
        val ih = h - 2 * p
        val letterH = 15f
        return when (shape) {
            WidgetShape.TINY, WidgetShape.COLUMN -> {
                // Not offered (two cells wide at least), but drawn sensibly if a launcher allows it.
                val big = fitText(bigChars, iw, 30f, 14f)
                Week(0f, big, 11f, 11f, 0f, 0f, false, line(big) + line(11f))
            }
            WidgetShape.ROW -> {
                val ring = if (goal) ih.clamp(32f, RING_ROW_MAX) else 0f
                val bars = iw >= 230f
                val textW = (if (bars) iw * 0.55f else iw) - ring - 12f
                // The number alone on its line (the unit is on the line below).
                val big = minOf(((ih - line(12f)) / 1.45f).clamp(18f, 40f), fitText(bigChars, textW, 40f, 16f))
                val letters = bars && ih >= 56f
                val barsH = if (bars) (ih - if (letters) letterH + 3f else 0f).clamp(20f, 64f) else 0f
                val barW = ((iw * 0.42f) / 7f - 5f).clamp(6f, 14f)
                val barsTotal = if (bars) barsH + if (letters) letterH + 3f else 0f else 0f
                Week(ring, big, 12f, 12f, barsH, barW, letters, maxOf(ring, line(big) + line(12f), barsTotal))
            }
            WidgetShape.SQUARE -> {
                val small = 11f
                val around = line(12f) + 4f + 4f + line(small)
                if (goal) {
                    val ring = (ih - around).clamp(56f, minOf(RING_MAX, iw))
                    val big = minOf(ring * 0.24f, fitText(bigChars, ring * 0.7f, 34f, 14f))
                    Week(ring, big, (ring * 0.11f).clamp(10f, 14f), small, 0f, 0f, false, around + ring)
                } else {
                    val unit = 13f
                    val big = minOf(((ih - around - line(unit) - 40f) / 1.45f).clamp(26f, 52f), fitText(bigChars, iw, 52f, 22f))
                    // What the number leaves goes to the days, as tracks (with no goal ring to show).
                    val left = ih - around - line(big) - line(unit) - 8f
                    val barsH = if (left >= 24f) left.clamp(24f, 90f) else 0f
                    val barW = ((iw * 0.8f) / 7f - 5f).clamp(6f, 16f)
                    Week(0f, big, unit, small, barsH, barW, false, around + line(big) + line(unit) + if (barsH > 0f) 8f + barsH else 0f)
                }
            }
            WidgetShape.WIDE -> {
                // Left: "This week", the number, the line, the streak. Right: the days as tracks.
                val fixed = line(12f) * 3 + 4f + 6f
                val leftW = iw * 0.52f
                val big = minOf(((ih - fixed) / 1.45f).clamp(26f, 48f), fitText(bigChars + 2, leftW, 48f, 22f))
                val barsH = (ih - letterH - 3f).clamp(28f, 160f)
                val barW = ((iw * 0.45f) / 7f - 5f).clamp(8f, 16f)
                Week(0f, big, (big * 0.42f).clamp(13f, 20f), 12f, barsH, barW, true, maxOf(fixed + line(big), barsH + letterH + 3f))
            }
        }
    }

    // ---- Last activity ----

    data class Last(
        val badge: Float,
        val distance: Float,
        val name: Float,
        val small: Float,
        /** A long row has room for the name and time on the right. */
        val side: Boolean,
        val contentH: Float,
    )

    fun last(shape: WidgetShape, w: Float, h: Float, distanceChars: Int): Last {
        val p = pad(shape)
        val iw = w - 2 * p
        val ih = h - 2 * p
        return when (shape) {
            WidgetShape.TINY, WidgetShape.COLUMN -> {
                val b = (minOf(iw, ih) * 0.5f).clamp(24f, 48f)
                val d = fitText(distanceChars, iw, 18f, 11f)
                Last(b, d, 0f, 0f, false, b + line(d))
            }
            WidgetShape.ROW -> {
                val b = ih.clamp(32f, 56f)
                val side = iw >= 250f
                val textW = (if (side) iw * 0.5f else iw) - b - 12f
                val d = minOf(((ih - line(12f)) / 1.45f).clamp(18f, 32f), fitText(distanceChars, textW, 32f, 16f))
                Last(b, d, 13f, 12f, side, maxOf(b, line(d) + line(12f)))
            }
            WidgetShape.SQUARE -> {
                val name = (ih * 0.08f).clamp(13f, 16f)
                val small = (ih * 0.065f).clamp(11f, 13f)
                val d = minOf((ih * 0.22f).clamp(20f, 44f), fitText(distanceChars, iw, 44f, 18f))
                val rest = 6f + line(name) + line(small) + line(d)
                val b = (ih - rest).clamp(28f, minOf(BADGE_MAX, iw * 0.4f))
                Last(b, d, name, small, false, b + rest)
            }
            WidgetShape.WIDE -> {
                val b = minOf(ih, iw * 0.4f).clamp(48f, BADGE_MAX)
                val small = (ih * 0.08f).clamp(13f, 16f)
                val textW = iw - b - 14f
                val d = minOf(((ih - 2 * line(small) - 4f) / 1.45f).clamp(24f, 44f), fitText(distanceChars, textW, 44f, 20f))
                Last(b, d, small, small, false, maxOf(b, 2 * line(small) + line(d)))
            }
        }
    }

    // ---- Training load ----

    data class Load(
        val word: Float,
        val wordLines: Int,
        val value: Float,
        val label: Float,
        /** The six-week chart: 0 wide when not shown. */
        val sparkW: Float,
        val sparkH: Float,
        val contentH: Float,
    )

    /** The largest size up to [max] at which [chars] letters fit in [width] (letters are narrower than figures). */
    private fun fitWords(chars: Int, width: Float, max: Float, min: Float): Float =
        (width / (0.52f * chars.coerceAtLeast(1))).coerceIn(min, max)

    fun load(shape: WidgetShape, w: Float, h: Float, wordChars: Int): Load {
        val p = pad(shape)
        val iw = w - 2 * p
        val ih = h - 2 * p
        return when (shape) {
            WidgetShape.TINY -> {
                val v = minOf(((ih - line(11f)) / 1.45f).clamp(14f, 30f), fitText(3, iw, 30f, 14f))
                Load(11f, 1, v, 0f, 0f, 0f, line(v) + line(11f))
            }
            WidgetShape.COLUMN -> {
                val word = 13f
                val v = fitText(3, iw, 36f, 16f)
                val fixed = 2 * line(word) + line(v) + line(11f) + 16f
                val sh = (ih - fixed).clamp(0f, 90f)
                Load(word, 2, v, 11f, if (sh >= 24f) iw else 0f, if (sh >= 24f) sh else 0f, fixed + if (sh >= 24f) sh else 0f)
            }
            WidgetShape.ROW -> {
                val chart = iw >= 230f
                val textW = if (chart) iw * 0.55f else iw
                val word = minOf((ih * 0.3f).clamp(16f, 28f), fitWords(wordChars, textW, 28f, 14f))
                val small = 13f
                val sh = if (chart) ih.clamp(24f, 64f) else 0f
                Load(word, 1, 0f, small, if (chart) iw * 0.4f else 0f, sh, maxOf(line(word) + line(small), sh))
            }
            WidgetShape.SQUARE -> {
                val word = minOf((ih * 0.1f).clamp(16f, 24f), fitWords(wordChars, iw, 24f, 14f))
                val v = (ih * 0.11f).clamp(16f, 26f)
                val stats = line(v) + line(11f)
                val sh = (ih - line(word) - 8f - stats - 8f).clamp(30f, 120f)
                Load(word, 1, v, 11f, iw, sh, line(word) + 8f + sh + 8f + stats)
            }
            WidgetShape.WIDE -> {
                val leftW = iw * 0.46f
                val word = minOf((ih * 0.13f).clamp(18f, 28f), fitWords(wordChars, leftW, 28f, 14f))
                val v = (ih * 0.12f).clamp(16f, 26f)
                val left = line(word) + 8f + line(v) + line(11f)
                val sh = ih.clamp(40f, 150f)
                Load(word, 1, v, 11f, iw * 0.5f, sh, maxOf(left, sh))
            }
        }
    }

    // ---- Streak ----

    data class Streak(val flame: Float, val number: Float, val small: Float, val best: Boolean, val contentH: Float)

    fun streak(shape: WidgetShape, w: Float, h: Float, numberChars: Int): Streak {
        val p = pad(shape)
        val iw = w - 2 * p
        val ih = h - 2 * p
        return when (shape) {
            WidgetShape.TINY -> {
                val m = minOf(iw, ih)
                val flame = (m * 0.5f).clamp(18f, 40f)
                val n = minOf(((ih - flame) / 1.45f).clamp(12f, 28f), fitText(numberChars, iw, 28f, 12f))
                Streak(flame, n, 0f, false, flame + line(n))
            }
            WidgetShape.COLUMN -> {
                val flame = (iw * 0.8f).clamp(24f, 56f)
                val small = 11f
                val n = minOf(((ih - flame - 2 * line(small)) / 1.45f).clamp(18f, 48f), fitText(numberChars, iw, 48f, 16f))
                Streak(flame, n, small, true, flame + line(n) + 2 * line(small))
            }
            WidgetShape.ROW -> {
                val flame = ih.clamp(28f, 48f)
                val n = minOf(((ih - line(12f)) / 1.45f).clamp(18f, 28f), 28f)
                Streak(flame, n, 12f, false, maxOf(flame, line(n) + line(12f)))
            }
            WidgetShape.SQUARE, WidgetShape.WIDE -> {
                val small = (ih * 0.065f).clamp(11f, 13f)
                val flame = (ih * 0.3f).clamp(28f, FLAME_MAX)
                val n = minOf(((ih - flame - 2 * line(small)) / 1.45f).clamp(24f, 60f), fitText(numberChars, iw, 60f, 22f))
                Streak(flame, n, small, true, flame + line(n) + 2 * line(small))
            }
        }
    }
}
