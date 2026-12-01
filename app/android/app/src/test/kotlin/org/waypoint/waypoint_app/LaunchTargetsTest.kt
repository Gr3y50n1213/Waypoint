package org.waypoint.waypoint_app

import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A widget's sport button opens the app for every sport, not only the first seven (review 2026-11-17). */
class LaunchTargetsTest {
    private fun ok(s: String) = LaunchTargets.ok(s)

    @Test
    fun everySportCodeOpensTheApp() {
        // 0..99: room for sports added later; the app itself checks the code is one it knows.
        for (code in 0..99) {
            assertTrue("start:$code", ok("start:$code"))
            assertTrue("record:$code", ok("record:$code"))
        }
    }

    @Test
    fun anythingElseIsDropped() {
        for (bad in listOf("start:", "start:100", "start:-1", "start:1x", "record:a", "start:1\nlog", "other", "chat:12")) {
            assertFalse(bad, ok(bad))
        }
        for (good in listOf("finish", "log", "alerts", "chat:" + "0".repeat(32))) assertTrue(good, ok(good))
    }

    @Test
    fun onlyThisInstallsWidgetsMayStartARecording() {
        val mine = "0123456789abcdef0123456789abcdef"
        assertEquals("start:3", LaunchTargets.accept("start:3", mine, mine))
        // Another app, without the key or with a wrong one: the Record screen opens instead.
        assertEquals("record:3", LaunchTargets.accept("start:3", null, mine))
        assertEquals("record:3", LaunchTargets.accept("start:3", "f".repeat(32), mine))
        assertEquals("record:3", LaunchTargets.accept("start:3", "", ""))
        // Opening a screen needs no key; nonsense is dropped.
        assertEquals("log", LaunchTargets.accept("log", null, mine))
        assertNull(LaunchTargets.accept("start:x", mine, mine))
        assertNull(LaunchTargets.accept(null, mine, mine))
    }

    @Test
    fun onlyThisInstallMayFinishARecording() {
        val mine = "0123456789abcdef0123456789abcdef"
        assertEquals("finish", LaunchTargets.accept("finish", mine, mine))
        // Another app, without the key or with a wrong one: nothing happens.
        assertNull(LaunchTargets.accept("finish", null, mine))
        assertNull(LaunchTargets.accept("finish", "f".repeat(32), mine))
        assertNull(LaunchTargets.accept("finish", "", ""))
    }

    @Test
    fun onlyANewStartActsOnItsIntent() {
        val tap = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        assertTrue(LaunchTargets.fresh(restored = false, flags = 0))
        assertTrue(LaunchTargets.fresh(restored = false, flags = tap))
        // Rebuilt after Android closed the app, or opened again from Recents: the tap is past.
        assertFalse(LaunchTargets.fresh(restored = true, flags = tap))
        val reopened = tap or Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY
        assertFalse(LaunchTargets.fresh(restored = false, flags = reopened))
    }
}
