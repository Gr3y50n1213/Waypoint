package org.waypoint.core

import android.content.Context
import android.util.Log
import btools.router.OsmNodeNamed
import btools.router.RoutingContext
import btools.router.RoutingEngine
import java.io.File
import kotlin.math.abs
import kotlin.math.floor
import org.json.JSONArray
import org.json.JSONObject

/**
 * Routes that follow real paths, worked out on this phone with BRouter (docs/adr/0010). Nothing
 * about where you plan to go leaves the phone: BRouter reads the routing data files (one per
 * 5 by 5 degree square, from your server) and the profiles bundled with the app.
 *
 * Profiles: walking, running and hiking use BRouter's hiking profile, stricter about rough
 * mountain paths for a run or a walk than for a hike; riding uses its trekking profile, which
 * keeps off busy roads.
 */
object WaypointRouting {
    private const val TAG = "WaypointRouting"
    private val PROFILES = listOf("lookups.dat", "hiking-mountain.brf", "trekking.brf")

    fun dataDir(ctx: Context): File = File(ctx.filesDir, "routing/segments4").also { it.mkdirs() }

    /** The bundled profiles, copied out of the app once per install or update. */
    private fun profilesDir(ctx: Context): File {
        val dir = File(ctx.filesDir, "routing/profiles").also { it.mkdirs() }
        val version = try {
            ctx.packageManager.getPackageInfo(ctx.packageName, 0).lastUpdateTime.toString()
        } catch (e: Exception) {
            "0"
        }
        val stamp = File(dir, ".version")
        if (!stamp.exists() || stamp.readText() != version || PROFILES.any { !File(dir, it).exists() }) {
            for (name in PROFILES) {
                ctx.assets.open("brouter/$name").use { input ->
                    File(dir, name).outputStream().use { input.copyTo(it) }
                }
            }
            stamp.writeText(version)
        }
        return dir
    }

    /** The routing data file for a place: 5 by 5 degrees, named by its south-west corner. */
    fun tileOf(lat: Double, lon: Double): String {
        val lo = (floor((lon + 180) / 5) * 5 - 180).toInt()
        val la = (floor((lat + 90) / 5) * 5 - 90).toInt()
        return "${if (lo < 0) "W" else "E"}${abs(lo)}_${if (la < 0) "S" else "N"}${abs(la)}"
    }

    /** The data files a route between [points] needs that are not on this phone. */
    fun missing(ctx: Context, points: List<Pair<Double, Double>>): List<String> {
        val dir = dataDir(ctx)
        val need = linkedSetOf<String>()
        for ((lat, lon) in points) need.add(tileOf(lat, lon))
        // Straight lines between taps can cross into a neighbouring square.
        for (i in 1 until points.size) {
            val (a, b) = points[i - 1] to points[i]
            for (k in 1..9) {
                val f = k / 10.0
                need.add(tileOf(a.first + (b.first - a.first) * f, a.second + (b.second - a.second) * f))
            }
        }
        return need.filter { !File(dir, "$it.rd5").exists() }
    }

    /**
     * A route through [points] for [sport] (0 run, 1 ride, 2 walk, 3 hike). Answers
     * {"points": [[lat, lon, ele], ...], "distance_m", "ascent_m"}, {"missing": [...]} when data
     * files are not on the phone, or {"error": "..."} when no way was found.
     */
    fun route(ctx: Context, points: List<Pair<Double, Double>>, sport: Int): JSONObject {
        if (points.size < 2) return JSONObject().put("error", "Two points are needed.")
        return run(ctx, points, sport, RoutingEngine.BROUTER_ENGINEMODE_ROUTING, missing(ctx, points)) {}
    }

    /**
     * A loop of about [lengthM] from ([lat], [lon]) for [sport], heading out towards [direction]
     * (degrees from north; null picks one from the paths nearby). BRouter sets points on a circle
     * and routes through them; the circle's radius is about the loop length over 7.5, which
     * allows for paths that wind.
     */
    fun loop(ctx: Context, lat: Double, lon: Double, lengthM: Int, sport: Int, direction: Int?): JSONObject {
        val radius = (lengthM / 7.5).toInt().coerceIn(300, 40_000)
        // The data files under the whole circle.
        val dLat = radius / 111_195.0
        val dLon = dLat / kotlin.math.cos(Math.toRadians(lat)).coerceAtLeast(0.1)
        val around = listOf(lat to lon, lat + dLat to lon, lat - dLat to lon, lat to lon + dLon, lat to lon - dLon)
        return run(ctx, listOf(lat to lon), sport, RoutingEngine.BROUTER_ENGINEMODE_ROUNDTRIP, missing(ctx, around)) { rc ->
            rc.roundTripDistance = radius
            rc.roundTripPoints = 5
            if (direction != null) rc.startDirection = direction
        }
    }

    private fun run(
        ctx: Context,
        points: List<Pair<Double, Double>>,
        sport: Int,
        mode: Int,
        missing: List<String>,
        setup: (RoutingContext) -> Unit,
    ): JSONObject {
        if (missing.isNotEmpty()) return JSONObject().put("missing", JSONArray(missing))
        val profiles = profilesDir(ctx)
        val rc = RoutingContext()
        rc.localFunction = File(profiles, if (sport == 1) "trekking.brf" else "hiking-mountain.brf").absolutePath
        if (sport != 1) {
            // SAC hiking scale: easy paths only for a run, a little rougher for a walk, mountain
            // trails for a hike.
            rc.keyValues = hashMapOf(
                "SAC_scale_limit" to when (sport) { 0 -> "1"; 2 -> "2"; else -> "3" },
                "SAC_scale_preferred" to when (sport) { 3 -> "1"; else -> "0" },
            )
        }
        val waypoints = points.mapIndexed { i, (lat, lon) ->
            OsmNodeNamed().apply {
                name = when (i) {
                    0 -> "from"
                    points.size - 1 -> "to"
                    else -> "via$i"
                }
                ilon = ((lon + 180.0) * 1e6 + 0.5).toInt()
                ilat = ((lat + 90.0) * 1e6 + 0.5).toInt()
            }
        }
        setup(rc)
        return try {
            val engine = RoutingEngine(null, null, dataDir(ctx), waypoints.toMutableList(), rc, mode)
            engine.quite = true
            engine.doRun(30_000)
            engine.errorMessage?.let { return JSONObject().put("error", it) }
            val track = engine.foundTrack ?: return JSONObject().put("error", "No way was found.")
            val out = JSONArray()
            for (n in track.nodes) {
                out.put(
                    JSONArray()
                        .put(n.iLat / 1e6 - 90.0)
                        .put(n.iLon / 1e6 - 180.0)
                        .put(n.elev.takeIf { !it.isNaN() && it > -1000 } ?: JSONObject.NULL),
                )
            }
            JSONObject().put("points", out).put("distance_m", track.distance).put("ascent_m", track.ascend)
        } catch (e: Exception) {
            Log.w(TAG, "routing failed: ${e.message}")
            JSONObject().put("error", e.message ?: "Routing failed.")
        }
    }
}
