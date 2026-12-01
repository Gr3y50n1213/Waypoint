package org.waypoint.waypoint_app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseRouteResult
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.metadata.DataOrigin
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.waypoint.core.coreCallObject
import java.time.Instant

/**
 * Health Connect, Android's shared health store (docs/health-sync-plan.md): Samsung Health,
 * Fitbit, Google and many other apps write workouts there, so one connection brings them all.
 *
 * Only reading, in this first step, and only when the person asks: the workouts of the last 30
 * days (Health Connect's own limit without the history permission), each brought into the Log with
 * its route, heart rate and distance as recorded there. Nothing read here leaves the phone except
 * as part of an activity, encrypted like every other (PLAN.md 4). Waypoint's own records are never
 * read back, so nothing comes in twice.
 */
object HealthConnectBridge {
    private const val PROVIDER = "com.google.android.apps.healthdata"

    /** What Waypoint asks to read. Routes have their own permission. */
    val readPermissions: Set<String> = setOf(
        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
        HealthPermission.getReadPermission(HeartRateRecord::class),
        HealthPermission.getReadPermission(DistanceRecord::class),
        "android.permission.health.READ_EXERCISE_ROUTES",
    )

    /**
     * "available"; "missing" (Android 13 and older without the Health Connect app: Android
     * reports that as needing an update, so the app's presence is checked); "update" (the app is
     * there but too old); or "none" (Android 8 and older cannot have it).
     */
    fun status(ctx: Context): String = when (HealthConnectClient.getSdkStatus(ctx, PROVIDER)) {
        HealthConnectClient.SDK_AVAILABLE -> "available"
        HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> if (installed(ctx)) "update" else "missing"
        else -> if (Build.VERSION.SDK_INT < 28) "none" else "missing"
    }

    private fun installed(ctx: Context): Boolean = try {
        ctx.packageManager.getPackageInfo(PROVIDER, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    /**
     * Health Connect's own page for what Waypoint may read and write (Android 14 and newer), or
     * its main settings on older phones. False when neither opens.
     */
    fun openManage(act: Activity): Boolean {
        val tries = buildList {
            if (Build.VERSION.SDK_INT >= 34) {
                add(
                    Intent("android.health.connect.action.MANAGE_HEALTH_PERMISSIONS")
                        .putExtra(Intent.EXTRA_PACKAGE_NAME, act.packageName),
                )
            }
            add(Intent(HealthConnectClient.ACTION_HEALTH_CONNECT_SETTINGS))
        }
        for (i in tries) {
            try {
                act.startActivity(i)
                return true
            } catch (_: ActivityNotFoundException) {
                // the next one
            } catch (_: SecurityException) {
                // the next one
            }
        }
        return false
    }

    private fun client(ctx: Context) = HealthConnectClient.getOrCreate(ctx)

    /** The read permissions granted so far. */
    fun granted(ctx: Context): List<String> = runBlocking {
        client(ctx).permissionController.getGrantedPermissions().filter { it in readPermissions }
    }

    /** The screen where the person allows reading (shown by Health Connect itself). */
    fun requestIntent(ctx: Context): Intent =
        PermissionController.createRequestPermissionResultContract().createIntent(ctx, readPermissions)


    /**
     * The Health Connect app's own icon, drawn to a PNG [sizePx] square, so Waypoint shows the
     * real logo (whatever its current design) without carrying a copy. Android 14 and newer keep
     * Health Connect in the system; older phones have it as an app. Null when neither is there.
     */
    fun icon(ctx: Context, sizePx: Int): ByteArray? {
        val pm = ctx.packageManager
        val packages = listOf(
            "com.google.android.healthconnect.controller",
            "com.android.healthconnect.controller",
            PROVIDER,
        )
        for (pkg in packages) {
            val d = try {
                pm.getApplicationIcon(pkg)
            } catch (_: PackageManager.NameNotFoundException) {
                continue
            }
            val bmp = android.graphics.Bitmap.createBitmap(sizePx, sizePx, android.graphics.Bitmap.Config.ARGB_8888)
            val canvas = android.graphics.Canvas(bmp)
            d.setBounds(0, 0, sizePx, sizePx)
            d.draw(canvas)
            val out = java.io.ByteArrayOutputStream()
            bmp.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out)
            bmp.recycle()
            return out.toByteArray()
        }
        return null
    }

    /** Where to get or update Health Connect (the Play Store page, or the system settings). */
    fun installIntent(): Intent = Intent(
        Intent.ACTION_VIEW,
        android.net.Uri.parse("market://details?id=$PROVIDER&url=healthconnect%3A%2F%2Fonboarding"),
    ).setPackage("com.android.vending")

    /** The same page on the web, for a phone without the Play Store app. */
    fun installWebIntent(): Intent = Intent(
        Intent.ACTION_VIEW,
        android.net.Uri.parse("https://play.google.com/store/apps/details?id=$PROVIDER"),
    )

    /** The sport key Waypoint uses for a Health Connect exercise type (HealthSports.kt, generated). */
    fun sportOf(type: Int): String = HealthSports.keyOf(type)

    /** Indoors by its type (no route expected): a treadmill, a stationary bike, a pool or a machine. */
    private fun indoor(type: Int) = HealthSports.indoor(type)

    /** The name of the app that wrote a record ("Samsung Health"), or its package. */
    /** The app's own name; failing that a known name, or one made from its package name. */
    private fun appName(ctx: Context, pkg: String): String = try {
        val pm = ctx.packageManager
        val info = if (android.os.Build.VERSION.SDK_INT >= 33) {
            pm.getApplicationInfo(pkg, PackageManager.ApplicationInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            pm.getApplicationInfo(pkg, 0)
        }
        pm.getApplicationLabel(info).toString()
    } catch (e: PackageManager.NameNotFoundException) {
        knownApps[pkg] ?: nameFromPackage(pkg)
    }

    private val knownApps = mapOf(
        "com.fitbit.FitbitMobile" to "Fitbit",
        "com.sec.android.app.shealth" to "Samsung Health",
        "com.google.android.apps.fitness" to "Google Fit",
        "com.google.android.apps.healthdata" to "Health Connect",
        "com.strava" to "Strava",
        "com.garmin.android.apps.connectmobile" to "Garmin Connect",
        "com.ouraring.oura" to "Oura",
        "com.withings.wiscale2" to "Withings",
        "fi.polar.polarflow" to "Polar Flow",
        "com.huami.watch.hmwatchmanager" to "Zepp",
        "com.xiaomi.hm.health" to "Zepp Life",
        "com.suunto.android" to "Suunto",
        "cc.wahoofitness.android.fitness" to "Wahoo",
        "com.nike.plusgps" to "Nike Run Club",
        "com.runtastic.android" to "adidas Running",
        "com.myfitnesspal.android" to "MyFitnessPal",
    )

    /** "com.example.trailbuddy" -> "Trailbuddy": better than the raw package name. */
    internal fun nameFromPackage(pkg: String): String {
        val skip = setOf("com", "org", "net", "io", "app", "apps", "android", "mobile", "co")
        val part = pkg.split('.').firstOrNull { it.isNotEmpty() && it.lowercase() !in skip } ?: pkg
        return part.replaceFirstChar { it.uppercase() }
    }

    /**
     * Whether this phone's Health Connect can let Waypoint read routes from other apps at all.
     * Older versions (before Android 15, without a Health Connect update) share a route only with
     * the app that recorded it, so asking would never show a question.
     */
    fun routesPossible(ctx: Context): Boolean = try {
        // Defined by the system (Android 15 and newer) or by an up-to-date Health Connect app:
        // only then can it be granted at all.
        ctx.packageManager.getPermissionInfo(READ_ROUTES, 0)
        true
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    private const val READ_ROUTES = "android.permission.health.READ_EXERCISE_ROUTES"

    private fun sportLabel(key: String) = HealthSports.nameOf(key)

    /**
     * Workouts from [sinceMs] until now, newest first, from every app but Waypoint: id, start and end,
     * sport, title, the app that wrote it, and whether it is indoors.
     */
    fun sessions(ctx: Context, sinceMs: Long): JSONArray = runBlocking {
        val c = client(ctx)
        val out = mutableListOf<JSONObject>()
        var token: String? = null
        do {
            val page = c.readRecords(
                ReadRecordsRequest(
                    recordType = ExerciseSessionRecord::class,
                    timeRangeFilter = TimeRangeFilter.between(Instant.ofEpochMilli(sinceMs), Instant.now()),
                    pageToken = token,
                ),
            )
            for (s in page.records) {
                val pkg = s.metadata.dataOrigin.packageName
                if (pkg == ctx.packageName) continue
                out.add(
                    JSONObject()
                        .put("id", s.metadata.id)
                        .put("start_ms", s.startTime.toEpochMilli())
                        .put("end_ms", s.endTime.toEpochMilli())
                        .put("sport", sportOf(s.exerciseType))
                        .put("indoor", indoor(s.exerciseType))
                        .put("title", s.title ?: "")
                        .put("app", appName(ctx, pkg))
                        // "yes": its route comes with it; "blocked": it has one Health Connect
                        // does not share with Waypoint; "none": none was recorded (common: many
                        // watches and bands record no route).
                        .put(
                            "route",
                            when (s.exerciseRouteResult) {
                                is ExerciseRouteResult.Data -> "yes"
                                is ExerciseRouteResult.ConsentRequired -> "blocked"
                                else -> "none"
                            },
                        ),
                )
            }
            token = page.pageToken
        } while (!token.isNullOrEmpty() && out.size < 500)
        JSONArray(out.sortedByDescending { it.getLong("start_ms") })
    }

    /**
     * Brings one workout into the Log: its route (where Health Connect gives it), heart rate and
     * distance from the same app, as samples to the core, which stores it encrypted, labelled with
     * the app, and never twice. Returns the core's answer: the activity id and whether it was a
     * duplicate.
     */
    fun import(ctx: Context, id: String, store: JSONObject): JSONObject = runBlocking {
        val c = client(ctx)
        val s = c.readRecord(ExerciseSessionRecord::class, id).record
        val origin = s.metadata.dataOrigin
        val range = TimeRangeFilter.between(s.startTime, s.endTime)
        val start = s.startTime.toEpochMilli()
        val end = s.endTime.toEpochMilli()

        val route = (s.exerciseRouteResult as? ExerciseRouteResult.Data)?.exerciseRoute?.route.orEmpty()
        val heart = readAll(c, HeartRateRecord::class, range, origin)
            .flatMap { r -> r.samples.map { it.time.toEpochMilli() to it.beatsPerMinute.toDouble() } }
            .sortedBy { it.first }
        // Distance as the app measured it, added up over the workout: (time, metres so far).
        var total = 0.0
        val distance = readAll(c, DistanceRecord::class, range, origin)
            .sortedBy { it.endTime }
            .map { d ->
                total += d.distance.inMeters
                d.endTime.toEpochMilli() to total
            }

        val samples = HealthSamples.build(
            start,
            end,
            route.map { HealthSamples.Fix(it.time.toEpochMilli(), it.latitude, it.longitude, it.altitude?.inMeters) },
            heart,
            distance,
        )
        val points = JSONArray()
        for (s in samples) {
            points.put(
                JSONArray().put(s.timeMs).put(s.lat ?: JSONObject.NULL).put(s.lon ?: JSONObject.NULL)
                    .put(s.eleM ?: JSONObject.NULL).put(s.bpm ?: JSONObject.NULL).put(s.distM ?: JSONObject.NULL),
            )
        }
        val app = appName(ctx, origin.packageName)
        // The app's own title, or "Run from Samsung Health".
        val name = s.title?.takeIf { it.isNotBlank() } ?: "${sportLabel(sportOf(s.exerciseType))} from $app"
        coreCallObject(
            "import_samples",
            JSONObject(store.toString())
                .put("name", name)
                .put("sport", sportOf(s.exerciseType))
                .put("source", app)
                .put("source_id", "hc:$id")
                .put("points", points),
        )
    }

    private suspend fun <T : androidx.health.connect.client.records.Record> readAll(
        c: HealthConnectClient,
        type: kotlin.reflect.KClass<T>,
        range: TimeRangeFilter,
        origin: DataOrigin,
    ): List<T> {
        val out = mutableListOf<T>()
        var token: String? = null
        do {
            val page = c.readRecords(
                ReadRecordsRequest(
                    recordType = type,
                    timeRangeFilter = range,
                    dataOriginFilter = setOf(origin),
                    pageToken = token,
                ),
            )
            out.addAll(page.records)
            token = page.pageToken
        } while (!token.isNullOrEmpty() && out.size < 100_000)
        return out
    }
}
