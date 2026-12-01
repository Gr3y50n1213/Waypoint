package org.waypoint.core

import android.content.Context
import org.json.JSONObject

/**
 * Step length for indoor distance when no treadmill or footpod is connected: speed = steps a
 * second x step length. A rough start (typical steps for running and walking), then learned:
 * when a person sets an indoor activity's distance to what the treadmill said, the step length
 * for that sport is scaled by the same factor, so the next run is closer.
 *
 * Only recordings whose distance came mostly from steps teach it (noted when they are saved),
 * so correcting a treadmill-measured run never changes the step length.
 */
object IndoorStride {
    private const val PREFS = "waypoint_indoor"
    private const val RECENT = "steps_recordings"
    private const val KEEP = 20
    /** Share of samples from steps above which a recording teaches the step length. */
    private const val MOSTLY = 0.8

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Step length in metres for a sport code (0 run, 2 walk, 3 hike). */
    fun metres(ctx: Context, sport: Int): Double {
        val default = if (sport == 0) 0.95 else 0.72
        return prefs(ctx).getFloat("stride_$sport", default.toFloat()).toDouble()
    }

    /** Remembers that the recording that began at [startMs] took [stepsShare] of its samples from steps. */
    @Synchronized
    fun noteRecording(ctx: Context, startMs: Long, sport: Int, stepsShare: Double) {
        if (stepsShare < MOSTLY) return
        val recent = JSONObject(prefs(ctx).getString(RECENT, "{}"))
        recent.put(startMs.toString(), sport)
        // Keep the newest few.
        val keys = recent.keys().asSequence().toList().sortedBy { it.toLongOrNull() ?: 0L }
        for (k in keys.dropLast(KEEP)) recent.remove(k)
        prefs(ctx).edit().putString(RECENT, recent.toString()).apply()
    }

    /**
     * The person set the distance of the activity that began at [startMs], scaling it by [factor].
     * Returns true when that taught the step length.
     */
    @Synchronized
    fun learn(ctx: Context, startMs: Long, factor: Double): Boolean {
        val recent = JSONObject(prefs(ctx).getString(RECENT, "{}"))
        val sport = recent.optInt(startMs.toString(), -1)
        if (sport < 0 || !factor.isFinite() || factor !in 0.5..2.0) return false
        val stride = (metres(ctx, sport) * factor).coerceIn(0.4, 1.6)
        recent.remove(startMs.toString()) // once per recording
        prefs(ctx).edit().putFloat("stride_$sport", stride.toFloat()).putString(RECENT, recent.toString()).apply()
        return true
    }
}
