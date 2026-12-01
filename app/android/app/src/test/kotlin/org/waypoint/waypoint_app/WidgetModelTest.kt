package org.waypoint.waypoint_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WidgetModelTest {
    @Test
    fun layoutsFollowTheSizeOnTheHomeScreen() {
        // The A13 (Samsung): a cell is about 95 x 117 dp.
        assertEquals(WidgetShape.TINY, WidgetSizes.shape(95f, 117f))
        assertEquals(WidgetShape.ROW, WidgetSizes.shape(190f, 117f))
        assertEquals(WidgetShape.ROW, WidgetSizes.shape(382f, 117f))
        assertEquals(WidgetShape.COLUMN, WidgetSizes.shape(95f, 234f))
        assertEquals(WidgetShape.SQUARE, WidgetSizes.shape(190f, 234f))
        assertEquals(WidgetShape.SQUARE, WidgetSizes.shape(285f, 234f))
        assertEquals(WidgetShape.WIDE, WidgetSizes.shape(382f, 234f))
        // A Pixel: about 76 x 95 dp a cell.
        assertEquals(WidgetShape.TINY, WidgetSizes.shape(76f, 95f))
        assertEquals(WidgetShape.ROW, WidgetSizes.shape(152f, 95f))
        assertEquals(WidgetShape.SQUARE, WidgetSizes.shape(152f, 190f))
        assertEquals(WidgetShape.WIDE, WidgetSizes.shape(304f, 190f))
        // A tablet's big square 2 x 2 keeps the square layout; its 1 x 2 is a column.
        assertEquals(WidgetShape.SQUARE, WidgetSizes.shape(300f, 300f))
        assertEquals(WidgetShape.COLUMN, WidgetSizes.shape(140f, 280f))
    }

    @Test
    fun theBiggestDayIsFullAndEmptyDaysAreStubs() {
        val b = WidgetSizes.bars(listOf(5000.0, 0.0, 10000.0, 100.0, 0.0, 0.0, 2500.0))
        assertEquals(7, b.size)
        assertEquals(1f, b[2])
        assertEquals(0.5f, b[0])
        assertEquals(WidgetSizes.STUB, b[1])
        // A tiny day still shows as more than a stub.
        assertEquals(WidgetSizes.MIN_BAR, b[3])
        assertEquals(0.25f, b[6])
    }

    @Test
    fun aWeekWithNothingIsAllStubsAndOddInputIsSafe() {
        assertTrue(WidgetSizes.bars(List(7) { 0.0 }).all { it == WidgetSizes.STUB })
        assertTrue(WidgetSizes.bars(emptyList()).all { it == WidgetSizes.STUB })
        val odd = WidgetSizes.bars(listOf(Double.NaN, -3.0, Double.POSITIVE_INFINITY, 400.0))
        assertEquals(7, odd.size)
        assertEquals(1f, odd[3])
        assertEquals(WidgetSizes.STUB, odd[0])
    }

    @Test
    fun aNewWeekStartsEmptyButKeepsTheStreak() {
        val w = WeekModel.fresh("km", WeekModel.DEFAULT_LETTERS, 2, streakWeeks = 4)
        assertEquals("0", w.big)
        assertEquals(4, w.streakWeeks)
        assertEquals(false, w.streakThisWeek)
        assertEquals(7, w.perDay.size)
    }

    @Test
    fun aWeekWithAClockChangeLastsUntilItsRealEnd() {
        // Sunday 25 October 2026, 00:00 in Paris (summer time, UTC+2), to Sunday 1 November,
        // 00:00 (winter time, UTC+1): 169 hours, not 168.
        val start = 1_792_879_200_000L
        val end = 1_793_487_600_000L
        assertEquals(169L * 3_600_000L, end - start)
        val saturdayLate = end - 30 * 60_000L // 23:30 on the Saturday
        assertTrue(WidgetSizes.weekIsCurrent(start, end, saturdayLate))
        // The old sum (7 x 24 hours) would have ended the week at 23:00 on the Saturday.
        assertEquals(false, saturdayLate < start + 7L * 86_400_000L)
        assertEquals(false, WidgetSizes.weekIsCurrent(start, end, end))
        assertEquals(false, WidgetSizes.weekIsCurrent(start, end, start - 1))
        // An older app gave no end: seven days of 24 hours.
        assertTrue(WidgetSizes.weekIsCurrent(start, 0L, start + 3 * 86_400_000L))
        assertEquals(false, WidgetSizes.weekIsCurrent(0L, end, saturdayLate))
    }

    @Test
    fun whenAnActivityWasCountsCalendarDays() {
        val zone = java.time.ZoneId.of("Europe/Paris")
        val today = java.time.LocalDate.of(2026, 10, 31)
        fun at(y: Int, m: Int, d: Int, h: Int) =
            java.time.ZonedDateTime.of(y, m, d, h, 0, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals("Today", WidgetSizes.ago(at(2026, 10, 31, 6), today, zone))
        assertEquals("Yesterday", WidgetSizes.ago(at(2026, 10, 30, 23), today, zone))
        // Across the clock change on 25 October: still whole days.
        assertEquals("6 days ago", WidgetSizes.ago(at(2026, 10, 25, 0), today, zone))
        assertEquals(null, WidgetSizes.ago(at(2026, 10, 24, 12), today, zone))
        assertEquals(null, WidgetSizes.ago(0L, today, zone))
        // A clock that is a little behind: never "-1 days ago".
        assertEquals("Today", WidgetSizes.ago(at(2026, 11, 1, 1), today, zone))
    }

    @Test
    fun changeIsWrittenAsAPercentWithARealMinusSign() {
        fun change(f: Int?) = LoadModel("Steady", false, 10, 10, f, emptyList(), emptyList()).changeText
        // Plus is more than usual, minus less.
        assertEquals("+21%", change(21))
        assertEquals("0%", change(0))
        assertEquals("−12%", change(-12))
        // Settling or light: a dash, not a number.
        assertEquals("–", change(null))
        // Past +200 %: capped, not a runaway figure; the least is -100 % (nothing lately).
        assertEquals(">+200%", change(307))
        assertEquals("+200%", change(200))
        assertEquals("−100%", change(-100))
    }
}
