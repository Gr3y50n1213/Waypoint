package org.waypoint.waypoint_app

import android.content.Context

/**
 * The F-Droid build has no Google push (no Firebase, no Google Play services): the phone wakes
 * through a UnifiedPush app the person chooses (WaypointPush.kt) or the 15-minute check
 * (NewsWorker). The Play build's version is in src/play.
 */
object WaypointFcm {
    @Suppress("UNUSED_PARAMETER")
    fun configured(ctx: Context): Boolean = false

    @Suppress("UNUSED_PARAMETER")
    fun start(ctx: Context) = Unit

    @Suppress("UNUSED_PARAMETER")
    fun stop(ctx: Context) = Unit
}
