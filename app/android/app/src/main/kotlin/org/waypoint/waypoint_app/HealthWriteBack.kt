package org.waypoint.waypoint_app

import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseRoute
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.metadata.Device
import androidx.health.connect.client.records.metadata.Metadata
import androidx.health.connect.client.units.Length
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.waypoint.core.coreCallObject
import java.time.Instant
import java.time.ZoneId

/**
 * Writing finished workouts to Health Connect, so Samsung Health, Fitbit, Google and other apps
 * the person allows can see them. Off until the person turns it on (Health Connect page), and the
 * route only when they choose that too: once in Health Connect, any app they allow there can read
 * it. Only recordings made in Waypoint are written (the core refuses imported and typed-in ones),
 * each with a stable id ("waypoint:<activity id>"), so saving again replaces rather than adds, and
 * Waypoint never reads its own records back in (HealthConnectBridge.sessions).
 */
object HealthWriteBack {
    private const val TAG = "WaypointHealth"
    private const val PREFS = "waypoint_health"
    private const val ON = "write_back"
    private const val ROUTE = "write_route"
    const val WRITE_ROUTE = "android.permission.health.WRITE_EXERCISE_ROUTE"

    /** What writing needs; the route has its own permission, asked only when chosen. */
    val writePermissions: Set<String> = setOf(
        HealthPermission.getWritePermission(ExerciseSessionRecord::class),
        HealthPermission.getWritePermission(HeartRateRecord::class),
        HealthPermission.getWritePermission(DistanceRecord::class),
    )

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** The writing permissions Health Connect allows now (with the route's, if allowed). */
    fun granted(ctx: Context): List<String> = runBlocking {
        HealthConnectClient.getOrCreate(ctx).permissionController.getGrantedPermissions()
            .filter { it in writePermissions || it == WRITE_ROUTE }
    }

    /** {on, route, allowed, route_allowed}: the person's choice and what Health Connect allows. */
    fun settings(ctx: Context): JSONObject {
        val p = prefs(ctx)
        val granted = try {
            runBlocking { HealthConnectClient.getOrCreate(ctx).permissionController.getGrantedPermissions() }
        } catch (_: Exception) {
            emptySet()
        }
        return JSONObject()
            .put("on", p.getBoolean(ON, false))
            .put("route", p.getBoolean(ROUTE, false))
            .put("allowed", granted.containsAll(writePermissions))
            .put("route_allowed", WRITE_ROUTE in granted)
    }

    fun set(ctx: Context, on: Boolean, route: Boolean) {
        prefs(ctx).edit().putBoolean(ON, on).putBoolean(ROUTE, on && route).apply()
    }

    /** Health Connect's own screen, asking to write (and the route, when [route]). */
    fun requestIntent(ctx: Context, route: Boolean): Intent =
        PermissionController.createRequestPermissionResultContract()
            .createIntent(ctx, if (route) writePermissions + WRITE_ROUTE else writePermissions)

    /**
     * Called after a recording is saved. Writes it in the background when the person turned
     * writing on and Health Connect allows it; otherwise does nothing. Never throws.
     */
    fun afterSave(ctx: Context, id: String, store: JSONObject) {
        val app = ctx.applicationContext
        if (!prefs(app).getBoolean(ON, false)) return
        Thread {
            try {
                if (write(app, id, store)) Log.i(TAG, "wrote a workout to Health Connect")
            } catch (e: Exception) {
                Log.w(TAG, "could not write to Health Connect: ${e.javaClass.simpleName}")
            }
        }.start()
    }


    private fun write(ctx: Context, id: String, store: JSONObject): Boolean = runBlocking {
        val client = HealthConnectClient.getOrCreate(ctx)
        val granted = client.permissionController.getGrantedPermissions()
        if (!granted.containsAll(writePermissions)) return@runBlocking false
        val w = coreCallObject("activity_samples", JSONObject(store.toString()).put("id", id))
        val pts: JSONArray = w.getJSONArray("points")
        val start = Instant.ofEpochMilli(w.getLong("start_ms"))
        val end = Instant.ofEpochMilli(maxOf(w.getLong("end_ms"), w.getLong("start_ms") + 1000))
        val zone = ZoneId.systemDefault().rules
        val off = { t: Instant -> zone.getOffset(t) }
        val device = Device(type = Device.TYPE_PHONE)
        fun meta(part: String) = Metadata.activelyRecorded(device, "waypoint:$id$part", 1L)

        val samples = (0 until pts.length()).map { i ->
            val p = pts.getJSONArray(i)
            HealthWriteChunks.Sample(p.getLong(0), if (p.isNull(4)) null else p.getInt(4), p.optDouble(5, 0.0))
        }
        val withRoute = prefs(ctx).getBoolean(ROUTE, false) && WRITE_ROUTE in granted
        val route = if (!withRoute) null else (0 until pts.length()).mapNotNull { i ->
            val p = pts.getJSONArray(i)
            if (p.isNull(1) || p.isNull(2)) return@mapNotNull null
            val t = Instant.ofEpochMilli(p.getLong(0))
            if (t.isBefore(start) || !t.isBefore(end)) return@mapNotNull null
            ExerciseRoute.Location(
                time = t,
                latitude = p.getDouble(1),
                longitude = p.getDouble(2),
                altitude = if (p.isNull(3)) null else Length.meters(p.getDouble(3)),
            )
        }.distinctBy { it.time }.takeIf { it.isNotEmpty() }?.let { ExerciseRoute(it) }

        val records = mutableListOf<Record>()
        // The sport by the table (HealthSports.kt, generated from the core), all 39 of them.
        val type = HealthSports.typeOf(w.optString("key", "other"), w.optBoolean("indoor"), route != null)
        fun session(segments: List<androidx.health.connect.client.records.ExerciseSegment>) =
            ExerciseSessionRecord(
                startTime = start,
                startZoneOffset = off(start),
                endTime = end,
                endZoneOffset = off(end),
                metadata = meta(""),
                exerciseType = type,
                title = w.optString("name").takeIf { it.isNotBlank() },
                exerciseRoute = route,
                segments = segments,
            )
        // A strength workout's sets as segments with their reps. Should Health Connect refuse
        // them for this type, the workout is still written, without them.
        val segments = HealthStrength.segments(w.optJSONObject("workout"), start, end)
        records.add(
            try {
                session(segments)
            } catch (e: IllegalArgumentException) {
                Log.w(TAG, "segments left out: ${e.message}")
                session(emptyList())
            },
        )
        for ((n, c) in HealthWriteChunks.heart(samples).withIndex()) {
            val s = Instant.ofEpochMilli(c.startMs)
            val e = Instant.ofEpochMilli(c.endMs)
            records.add(
                HeartRateRecord(
                    startTime = s,
                    startZoneOffset = off(s),
                    endTime = e,
                    endZoneOffset = off(e),
                    samples = c.samples.map { HeartRateRecord.Sample(Instant.ofEpochMilli(it.first), it.second) },
                    metadata = meta(":hr:$n"),
                ),
            )
        }
        for ((n, c) in HealthWriteChunks.distance(samples).withIndex()) {
            val s = Instant.ofEpochMilli(c.startMs)
            val e = Instant.ofEpochMilli(c.endMs)
            records.add(
                DistanceRecord(
                    startTime = s,
                    startZoneOffset = off(s),
                    endTime = e,
                    endZoneOffset = off(e),
                    distance = Length.meters(c.metres),
                    metadata = meta(":dist:$n"),
                ),
            )
        }
        // The same ids again replace what was there (a trimmed or renamed workout saved again).
        try {
            client.insertRecords(records)
        } catch (e: Exception) {
            if (segments.isEmpty()) throw e
            // Refused with its segments: write the workout without them rather than not at all.
            Log.w(TAG, "written without segments: ${e.javaClass.simpleName}")
            records[0] = session(emptyList())
            client.insertRecords(records)
        }
        true
    }
}
