package org.waypoint.waypoint_app

/**
 * How a recording is cut into Health Connect records (pure, unit-tested): heart rate in records of
 * at most [HR_SPAN_MS] each, distance in records of [DIST_SPAN_MS] each (so other apps can chart
 * it), never across a gap, never with zero length, never outside the workout.
 */
object HealthWriteChunks {
    const val HR_SPAN_MS = 15 * 60_000L
    const val DIST_SPAN_MS = 60_000L

    /** One sample as the core hands it over (ffi activity_samples). */
    data class Sample(val timeMs: Long, val bpm: Int?, val metres: Double)

    /** A run of heart-rate samples for one record: start, end (after start), (time, bpm) pairs. */
    data class HeartChunk(val startMs: Long, val endMs: Long, val samples: List<Pair<Long, Long>>)

    /** Metres covered between two times. */
    data class DistanceChunk(val startMs: Long, val endMs: Long, val metres: Double)

    fun heart(samples: List<Sample>): List<HeartChunk> {
        val beats = samples.filter { it.bpm != null && it.bpm in 1..300 }.map { it.timeMs to it.bpm!!.toLong() }
        val out = mutableListOf<HeartChunk>()
        var cur = mutableListOf<Pair<Long, Long>>()
        fun close() {
            if (cur.isEmpty()) return
            val start = cur.first().first
            // A record needs its end after its start, even with a single sample.
            val end = maxOf(cur.last().first, start + 1)
            out.add(HeartChunk(start, end, cur))
            cur = mutableListOf()
        }
        var last = Long.MIN_VALUE
        for (b in beats) {
            // A repeated or earlier time is dropped, never a reason to start a new record.
            if (b.first <= last) continue
            if (cur.isNotEmpty() && b.first - cur.first().first >= HR_SPAN_MS) close()
            cur.add(b)
            last = b.first
        }
        close()
        return out
    }

    fun distance(samples: List<Sample>): List<DistanceChunk> {
        val out = mutableListOf<DistanceChunk>()
        if (samples.size < 2) return out
        var start = samples.first()
        var prev = start
        for (s in samples.drop(1)) {
            if (s.timeMs <= prev.timeMs) continue
            if (s.timeMs - start.timeMs >= DIST_SPAN_MS) {
                val m = s.metres - start.metres
                if (m > 0.5) out.add(DistanceChunk(start.timeMs, s.timeMs, m))
                start = s
            }
            prev = s
        }
        val m = prev.metres - start.metres
        if (prev.timeMs > start.timeMs && m > 0.5) out.add(DistanceChunk(start.timeMs, prev.timeMs, m))
        return out
    }
}
