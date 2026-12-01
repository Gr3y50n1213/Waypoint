package org.waypoint.waypoint_app

import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Every widget at every size it can be set to (widget_*_info.xml limits), on a Samsung phone
 * (cells about 95 x 117 dp), a Pixel (76 x 95) and a tablet (140 x 140). The visionary's two
 * rules (2026-11-08): no wide empty band when a widget is resized, and the coloured shapes never
 * grow into blobs. On phones, what a widget shows leaves at most a modest margin; everywhere,
 * nothing spills over and no coloured shape passes its cap.
 */
class WidgetMetricsTest {
    private data class Phone(val name: String, val cw: Float, val ch: Float, val isPhone: Boolean)

    private val phones = listOf(
        Phone("Samsung", 95f, 117f, true),
        Phone("Pixel", 76f, 95f, true),
        Phone("tablet", 140f, 140f, false),
    )

    private data class Size(val what: String, val w: Float, val h: Float, val phone: Boolean)

    /** Sizes from [cols] by [rows] cells, within the widget's own limits in dp. */
    private fun sizes(cols: IntRange, rows: IntRange, maxW: Float, maxH: Float, minW: Float) = phones.flatMap { p ->
        cols.flatMap { c ->
            rows.mapNotNull { r ->
                val w = c * p.cw
                val h = r * p.ch
                if (w > maxW || h > maxH || w < minW) null else Size("${p.name} ${c}x$r", w, h, p.isPhone)
            }
        }
    }

    private val problems = mutableListOf<String>()

    private fun check(s: Size, shape: WidgetShape, contentH: Float, label: String) {
        val inner = s.h - 2 * WidgetMetrics.pad(shape)
        val what = "$label ${s.what} ($shape)"
        if (contentH > inner + 0.5f) problems.add("$what: ${"%.0f".format(contentH)} dp spills over ${"%.0f".format(inner)}")
        if (!s.phone) return
        // The space left above and below together: a modest margin, never a band.
        val allowed = when (shape) {
            WidgetShape.SQUARE, WidgetShape.WIDE -> maxOf(72f, 0.35f * inner)
            else -> maxOf(40f, 0.45f * inner)
        }
        val left = inner - contentH
        if (left > allowed) problems.add("$what: ${"%.0f".format(left)} dp empty of ${"%.0f".format(inner)}")
    }

    private fun cap(s: Size, label: String, value: Float, max: Float) {
        if (value > max + 0.01f) problems.add("$label ${s.what}: ${"%.0f".format(value)} dp is over its cap of ${"%.0f".format(max)}")
    }

    private fun report() {
        val all = problems.toList()
        problems.clear()
        assertTrue("${all.size} sizes look wrong:\n" + all.joinToString("\n"), all.isEmpty())
    }

    @Test
    fun quickStartFillsEverySizeWithoutBlobs() {
        for (s in sizes(1..4, 1..2, 480f, 300f, 0f)) {
            val shape = WidgetSizes.shape(s.w, s.h)
            // The app always hands over three (its recent list holds every sport); two, to be safe.
            for (sports in 2..3) {
                val m = WidgetMetrics.quick(shape, s.w, s.h, sports)
                check(s, shape, m.contentH, "Quick start, $sports sports,")
                cap(s, "Quick start Start button", m.button, WidgetMetrics.START_MAX)
                cap(s, "Quick start Start height", m.buttonH, if (shape == WidgetShape.ROW) WidgetMetrics.PILL_MAX else WidgetMetrics.START_MAX * 1.6f)
                cap(s, "Quick start other sport", m.other, WidgetMetrics.OTHER_MAX + 4f)
                if (m.button < 36f) problems.add("Quick start ${s.what}: Start is too small to hit")
            }
        }
        report()
    }

    @Test
    fun thisWeekFillsEverySizeWithoutBlobs() {
        for (s in sizes(2..4, 1..2, 480f, 300f, 120f)) {
            val shape = WidgetSizes.shape(s.w, s.h)
            for (goal in listOf(true, false)) {
                for (chars in listOf(1, 4, 6)) {
                    val m = WidgetMetrics.week(shape, s.w, s.h, goal, chars)
                    check(s, shape, m.contentH, "This week, goal $goal, $chars figures,")
                    cap(s, "This week ring", m.ring, if (shape == WidgetShape.ROW) WidgetMetrics.RING_ROW_MAX else WidgetMetrics.RING_MAX)
                    if (m.big < 14f) problems.add("This week ${s.what}: the number is too small to read")
                }
            }
        }
        report()
    }

    @Test
    fun lastActivityFillsEverySizeWithoutBlobs() {
        for (s in sizes(2..4, 1..2, 300f, 300f, 120f)) {
            val shape = WidgetSizes.shape(s.w, s.h)
            for (chars in listOf(7, 9, 11)) {
                val m = WidgetMetrics.last(shape, s.w, s.h, chars)
                check(s, shape, m.contentH, "Last activity, $chars characters,")
                cap(s, "Last activity badge", m.badge, WidgetMetrics.BADGE_MAX)
            }
        }
        report()
    }

    @Test
    fun streakFillsEverySizeWithoutBlobs() {
        for (s in sizes(1..2, 1..2, 280f, 300f, 0f)) {
            val shape = WidgetSizes.shape(s.w, s.h)
            for (chars in listOf(1, 2, 3)) {
                val m = WidgetMetrics.streak(shape, s.w, s.h, chars)
                check(s, shape, m.contentH, "Streak, $chars figures,")
                cap(s, "Streak flame", m.flame, WidgetMetrics.FLAME_MAX)
            }
        }
        report()
    }

    @Test
    fun trainingLoadFillsEverySize() {
        for (s in sizes(1..4, 1..2, 480f, 300f, 0f)) {
            val shape = WidgetSizes.shape(s.w, s.h)
            // "Steady", "Very tired", "Still settling".
            for (chars in listOf(6, 10, 14)) {
                val m = WidgetMetrics.load(shape, s.w, s.h, chars)
                check(s, shape, m.contentH, "Training load, $chars letters,")
                if (m.sparkW > s.w) problems.add("Training load ${s.what}: the chart is wider than the widget")
            }
        }
        report()
    }

    @Test
    fun textIsShrunkToFitItsWidth() {
        // "1,234.5" in 100 dp: smaller than the 60 sp it would like, never under the floor.
        val s = WidgetMetrics.fitText(7, 100f, 60f, 12f)
        assertTrue(s < 60f && s >= 12f && s * 0.62f * 7 <= 100.5f)
        assertTrue(WidgetMetrics.fitText(1, 500f, 40f, 12f) == 40f)
    }
}
