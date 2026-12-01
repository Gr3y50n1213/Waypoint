package org.waypoint.waypoint_app

import org.junit.Assert.assertEquals
import org.junit.Test

class HealthAppNameTest {
    @Test
    fun anUnknownAppGetsAReadableNameFromItsPackage() {
        assertEquals("Trailbuddy", HealthConnectBridge.nameFromPackage("com.trailbuddy.android"))
        assertEquals("Example", HealthConnectBridge.nameFromPackage("io.example.app"))
        // Nothing usable: the package name rather than nothing.
        assertEquals("Com", HealthConnectBridge.nameFromPackage("com"))
    }
}
