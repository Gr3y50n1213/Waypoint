package org.waypoint.waypoint_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class HealthWriteChunksTest {
    private fun run(seconds: Int, bpm: Int? = 150, mps: Double = 3.0) =
        (0..seconds).map { HealthWriteChunks.Sample(it * 1000L, bpm, it * mps) }

    @Test
    fun heartRateIsCutIntoQuarterHours() {
        val chunks = HealthWriteChunks.heart(run(3600))
        // 0-15, 15-30, 30-45, 45-60 minutes, and the last sample on the hour.
        assertEquals(5, chunks.size)
        assertEquals(3601, chunks.sumOf { it.samples.size })
        for (c in chunks) {
            assertTrue(c.endMs > c.startMs)
            assertTrue(c.endMs - c.startMs < HealthWriteChunks.HR_SPAN_MS)
            assertTrue(c.samples.all { it.first in c.startMs..c.endMs })
        }
    }

    @Test
    fun noHeartRateGivesNoRecords() {
        assertTrue(HealthWriteChunks.heart(run(600, bpm = null)).isEmpty())
    }

    @Test
    fun oneSampleStillMakesAValidRecord() {
        val c = HealthWriteChunks.heart(listOf(HealthWriteChunks.Sample(5000, 120, 0.0)))
        assertEquals(1, c.size)
        assertTrue(c[0].endMs > c[0].startMs)
    }

    @Test
    fun distanceIsCutIntoMinutesAndAddsUp() {
        val chunks = HealthWriteChunks.distance(run(605))
        assertEquals(11, chunks.size)
        assertEquals(605 * 3.0, chunks.sumOf { it.metres }, 1e-6)
        assertTrue(chunks.zipWithNext().all { (a, b) -> a.endMs <= b.startMs })
    }

    @Test
    fun standingStillWritesNoDistance() {
        assertTrue(HealthWriteChunks.distance(run(300, mps = 0.0)).isEmpty())
    }

    @Test
    fun repeatedTimesAreSkipped() {
        val s = listOf(
            HealthWriteChunks.Sample(0, 140, 0.0),
            HealthWriteChunks.Sample(0, 141, 0.0),
            HealthWriteChunks.Sample(1000, 142, 3.0),
        )
        val h = HealthWriteChunks.heart(s)
        assertEquals(listOf(0L, 1000L), h.flatMap { c -> c.samples.map { it.first } })
    }
}
