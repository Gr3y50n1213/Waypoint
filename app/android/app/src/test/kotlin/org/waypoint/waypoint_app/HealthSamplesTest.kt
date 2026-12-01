package org.waypoint.waypoint_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a Health Connect workout becomes before it reaches the core (HealthSamples.kt). */
class HealthSamplesTest {
    private val start = 1_762_065_072_000L
    private val end = start + 30 * 60_000L

    @Test
    fun aRouteGivesOnePointEachWithTheHeartRateNearIt() {
        val route = (0..10).map { HealthSamples.Fix(start + it * 1000L, 47.0 + it * 1e-4, 8.0, 420.0 + it) }
        // Heart rate every 2 seconds; the route point at 1 s gets the reading within 5 s.
        val heart = (0..5).map { start + it * 2000L to (140.0 + it) }
        val s = HealthSamples.build(start, end, route, heart, emptyList())
        assertEquals(11, s.size)
        assertEquals(47.0, s[0].lat!!, 1e-9)
        assertEquals(140.0, s[0].bpm!!, 0.0)
        assertEquals(421.0, s[1].eleM!!, 0.0)
        assertTrue(s.all { it.bpm != null })
        assertTrue(s.all { it.distM == null })
    }

    @Test
    fun aHeartRateTooFarAwayIsLeftOff() {
        val route = listOf(
            HealthSamples.Fix(start, 47.0, 8.0, null),
            HealthSamples.Fix(start + 60_000, 47.01, 8.0, null),
        )
        val heart = listOf(start + 30_000 to 150.0)
        val s = HealthSamples.build(start, end, route, heart, emptyList())
        assertNull(s[0].bpm)
        assertNull(s[1].bpm)
    }

    @Test
    fun distanceIsSpreadAlongTheRouteFromItsMarks() {
        val route = (0..4).map { HealthSamples.Fix(start + it * 60_000L, 47.0, 8.0, null) }
        // The app wrote distance in two pieces: 1000 m by 2 minutes, 2000 m by 4.
        val distance = listOf(start + 120_000L to 1000.0, start + 240_000L to 2000.0)
        val s = HealthSamples.build(start, end, route, emptyList(), distance)
        assertEquals(listOf(0.0, 500.0, 1000.0, 1500.0, 2000.0), s.map { it.distM })
    }

    @Test
    fun indoorsTheHeartRateTimesCarryTheDistanceToTheEnd() {
        val heart = listOf(start + 60_000L to 120.0, start + 120_000L to 130.0)
        val distance = listOf(end to 5000.0)
        val s = HealthSamples.build(start, end, emptyList(), heart, distance)
        assertEquals(listOf(start, start + 60_000L, start + 120_000L, end), s.map { it.timeMs })
        assertTrue(s.all { it.lat == null && it.lon == null })
        assertEquals(5000.0, s.last().distM!!, 0.0)
        assertEquals(0.0, s.first().distM!!, 0.0)
        assertEquals(120.0, s[1].bpm!!, 0.0)
    }

    @Test
    fun nothingButTheTimesStillMakesAWorkout() {
        val s = HealthSamples.build(start, end, emptyList(), emptyList(), emptyList())
        assertEquals(listOf(start, end), s.map { it.timeMs })
    }

    @Test
    fun readingsOutsideTheWorkoutAreLeftOut() {
        val heart = listOf(start - 10_000L to 99.0, start + 1000L to 140.0, end + 10_000L to 99.0)
        val s = HealthSamples.build(start, end, emptyList(), heart, emptyList())
        assertTrue(s.all { it.timeMs in start..end })
    }
}
