package org.waypoint.waypoint_app

import kotlin.math.abs

/**
 * Turns what Health Connect holds for one workout into the samples the core stores
 * (HealthConnectBridge.import): the route's points (or, indoors, the heart rate's own times),
 * each with the heart rate measured within 5 seconds of it and the distance so far. Plain Kotlin,
 * so it is tested on the computer (src/test).
 */
object HealthSamples {
    /** A route point: time, position and height (metres, when known). */
    data class Fix(val timeMs: Long, val lat: Double, val lon: Double, val altM: Double?)

    /** One sample for the core: [time, lat, lon, elevation, heart rate, distance so far]. */
    data class Sample(
        val timeMs: Long,
        val lat: Double?,
        val lon: Double?,
        val eleM: Double?,
        val bpm: Double?,
        val distM: Double?,
    )

    /** How far from a sample a heart-rate reading may be and still belong to it. */
    const val HEART_WINDOW_MS = 5_000L

    /**
     * [heart]: (time, beats per minute); [distance]: (end time, metres so far), both in time order.
     * With a route of two or more points, one sample per point; otherwise one per heart-rate
     * reading and distance mark, plus the start and the end, all within the workout.
     */
    fun build(
        startMs: Long,
        endMs: Long,
        route: List<Fix>,
        heart: List<Pair<Long, Double>>,
        distance: List<Pair<Long, Double>>,
    ): List<Sample> {
        fun heartAt(t: Long): Double? {
            if (heart.isEmpty()) return null
            val i = heart.binarySearchBy(t) { it.first }.let { if (it >= 0) it else -it - 1 }
            val near = listOfNotNull(heart.getOrNull(i - 1), heart.getOrNull(i)).minByOrNull { abs(it.first - t) }
            return near?.takeIf { abs(it.first - t) <= HEART_WINDOW_MS }?.second
        }
        fun distanceAt(t: Long): Double? {
            if (distance.isEmpty()) return null
            val after = distance.indexOfFirst { it.first >= t }
            return when {
                after < 0 -> distance.last().second
                after == 0 -> {
                    // Before the first mark: a share of it, from the start.
                    val (t0, d0) = distance[0]
                    if (t <= startMs) 0.0 else d0 * (t - startMs).toDouble() / (t0 - startMs).coerceAtLeast(1)
                }
                else -> {
                    val (t0, d0) = distance[after - 1]
                    val (t1, d1) = distance[after]
                    d0 + (d1 - d0) * (t - t0).toDouble() / (t1 - t0).coerceAtLeast(1)
                }
            }
        }
        if (route.size >= 2) {
            return route.sortedBy { it.timeMs }.map {
                Sample(it.timeMs, it.lat, it.lon, it.altM, heartAt(it.timeMs), distanceAt(it.timeMs))
            }
        }
        val times = (heart.map { it.first } + distance.map { it.first } + listOf(startMs, endMs))
            .filter { it in startMs..endMs }
            .distinct()
            .sorted()
        return times.map { Sample(it, null, null, null, heartAt(it), distanceAt(it)) }
    }
}
