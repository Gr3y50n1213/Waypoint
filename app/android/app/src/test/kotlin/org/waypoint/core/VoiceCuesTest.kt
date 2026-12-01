package org.waypoint.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class VoiceCuesTest {
    private fun cues(imperial: Boolean = true, ride: Boolean = false, o: VoiceOptions = VoiceOptions()): Pair<VoiceCues, MutableList<String>> {
        val said = mutableListOf<String>()
        return VoiceCues({ said += it }, imperial, ride, o) to said
    }

    @Test
    fun spokenTimes() {
        assertEquals("27 minutes 40", spokenTime(1_660_000))
        assertEquals("9 minutes 5", spokenTime(545_000))
        assertEquals("45 seconds", spokenTime(45_000))
        assertEquals("25 minutes", spokenTime(1_500_000))
        assertEquals("1 hour 2 minutes 5", spokenTime(3_725_000))
    }

    @Test
    fun aMileIsSaidWhenPassedWithTheSplitBetweenReadings() {
        val (c, said) = cues()
        c.update(0.0, 0, null, "moving")
        c.update(1600.0, 540_000, 148, "moving")
        assertTrue(said.isEmpty())
        // Passed between this reading and the last: the split is worked out at 1609 m.
        c.update(1618.688, 543_000, 148, "moving")
        assertEquals(1, said.size)
        assertEquals(
            "Mile 1 in 9 minutes 2. Last mile, 9 minutes 2. Average pace, 9 minutes a mile. Heart rate 148.",
            said[0],
        )
    }

    @Test
    fun ridesHearSpeedAndPausesAreSaid() {
        val (c, said) = cues(imperial = false, ride = true, o = VoiceOptions(flags = VoiceOptions.PACE or VoiceOptions.PAUSE))
        c.update(0.0, 0, null, "moving")
        c.update(500.0, 60_000, null, "paused")
        assertEquals("Paused.", said.last())
        c.update(500.0, 60_000, null, "moving")
        assertEquals("Resumed.", said.last())
        c.update(1001.0, 120_000, null, "moving")
        assertEquals("Average speed, 30.0 kilometres an hour.", said.last())
    }

    @Test
    fun everyFiveMinutes() {
        val (c, said) = cues(o = VoiceOptions(often = 3, flags = VoiceOptions.TIME or VoiceOptions.SPLIT))
        c.update(0.0, 0, null, "moving")
        c.update(800.0, 299_000, null, "moving")
        c.update(810.0, 301_000, null, "moving")
        assertEquals("5 minutes. 0.5 miles so far. Last 5 minutes, 0.50 miles.", said.single())
    }

    @Test
    fun optionsReadAsTheAppWritesThem() {
        assertEquals(VoiceOptions(often = 3, rate = 2, flags = 7), VoiceOptions.parse("o3;r2;f7"))
        assertEquals(VoiceOptions(), VoiceOptions.parse("rubbish"))
    }
}
