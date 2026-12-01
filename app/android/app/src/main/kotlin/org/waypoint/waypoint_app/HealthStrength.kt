package org.waypoint.waypoint_app

import androidx.health.connect.client.records.ExerciseSegment
import androidx.health.connect.client.records.ExerciseSegment as S
import org.json.JSONObject
import java.time.Instant

/**
 * A strength workout's sets as Health Connect exercise segments (Stage 5, plan section 5): each
 * ticked set of an exercise Health Connect has a type for becomes a segment with its reps, ending
 * when the set was ticked. Sets of exercises without a matching type are left out rather than
 * written as something they were not. Warm-ups are included: they were done.
 */
object HealthStrength {
    /** The Health Connect segment type for a library exercise id, or null when there is none. */
    fun segmentType(id: String): Int? {
        val x = id.removePrefix("own:")
        return when {
            x.contains("bench_press") || x.contains("chest_press") || x.contains("floor_press") ->
                S.EXERCISE_SEGMENT_TYPE_BENCH_PRESS
            x.contains("deadlift") || x == "rack_pull" -> S.EXERCISE_SEGMENT_TYPE_DEADLIFT
            x.contains("lunge") || x.contains("split_squat") -> S.EXERCISE_SEGMENT_TYPE_LUNGE
            x.contains("squat") && !x.contains("hold") -> S.EXERCISE_SEGMENT_TYPE_SQUAT
            x == "pull_up" || x == "chin_up" || x == "neutral_grip_pull_up" ->
                S.EXERCISE_SEGMENT_TYPE_PULL_UP
            x.contains("lat_pulldown") -> S.EXERCISE_SEGMENT_TYPE_LAT_PULL_DOWN
            x == "dumbbell_row" || x == "chest_supported_dumbbell_row" ->
                S.EXERCISE_SEGMENT_TYPE_DUMBBELL_ROW
            x == "dumbbell_lateral_raise" -> S.EXERCISE_SEGMENT_TYPE_DUMBBELL_LATERAL_RAISE
            x == "dumbbell_front_raise" -> S.EXERCISE_SEGMENT_TYPE_DUMBBELL_FRONT_RAISE
            x == "barbell_overhead_press" -> S.EXERCISE_SEGMENT_TYPE_BARBELL_SHOULDER_PRESS
            x == "plank" || x == "side_plank" -> S.EXERCISE_SEGMENT_TYPE_PLANK
            x.contains("crunch") -> S.EXERCISE_SEGMENT_TYPE_CRUNCH
            x == "sit_up" -> S.EXERCISE_SEGMENT_TYPE_SIT_UP
            x == "burpee" -> S.EXERCISE_SEGMENT_TYPE_BURPEE
            x == "jumping_jacks" -> S.EXERCISE_SEGMENT_TYPE_JUMPING_JACK
            x == "jump_rope" -> S.EXERCISE_SEGMENT_TYPE_JUMP_ROPE
            x == "kettlebell_swing" -> S.EXERCISE_SEGMENT_TYPE_KETTLEBELL_SWING
            x == "back_extension" -> S.EXERCISE_SEGMENT_TYPE_BACK_EXTENSION
            x.contains("leg_curl") && x != "nordic_hamstring_curl" -> S.EXERCISE_SEGMENT_TYPE_LEG_CURL
            x == "leg_extension" -> S.EXERCISE_SEGMENT_TYPE_LEG_EXTENSION
            x == "leg_press" -> S.EXERCISE_SEGMENT_TYPE_LEG_PRESS
            x.contains("leg_raise") -> S.EXERCISE_SEGMENT_TYPE_LEG_RAISE
            x.contains("hip_thrust") -> S.EXERCISE_SEGMENT_TYPE_HIP_THRUST
            x == "barbell_curl" || x == "dumbbell_curl" || x == "ez_bar_curl" ||
                x == "hammer_curl" || x == "preacher_curl" || x == "cable_curl" ||
                x == "concentration_curl" || x == "incline_dumbbell_curl" ->
                S.EXERCISE_SEGMENT_TYPE_ARM_CURL
            else -> null
        }
    }

    /**
     * The segments for [workout] (the core's JSON) between [start] and [end]. Each set ends when
     * it was ticked and lasts its own time, or about four seconds a rep (at least 20 s), never
     * overlapping the set before.
     */
    fun segments(workout: JSONObject?, start: Instant, end: Instant): List<ExerciseSegment> {
        if (workout == null) return emptyList()
        data class Done(val type: Int, val doneMs: Long, val reps: Int, val seconds: Long)
        val sets = mutableListOf<Done>()
        val exercises = workout.optJSONArray("exercises") ?: return emptyList()
        for (i in 0 until exercises.length()) {
            val e = exercises.optJSONObject(i) ?: continue
            val type = segmentType(e.optString("exercise")) ?: continue
            val list = e.optJSONArray("sets") ?: continue
            for (j in 0 until list.length()) {
                val s = list.optJSONObject(j) ?: continue
                if (s.isNull("done_ms")) continue
                val reps = if (s.isNull("reps")) 0 else s.optInt("reps").coerceIn(0, 10000)
                val secs = if (!s.isNull("duration_s")) s.optLong("duration_s") else maxOf(20L, reps * 4L)
                sets.add(Done(type, s.optLong("done_ms"), reps, secs.coerceIn(5, 3600)))
            }
        }
        sets.sortBy { it.doneMs }
        val out = mutableListOf<ExerciseSegment>()
        var free = start
        for (d in sets) {
            val e = Instant.ofEpochMilli(d.doneMs).let { if (it.isAfter(end)) end else it }
            val s = e.minusSeconds(d.seconds).let { if (it.isBefore(free)) free else it }
            if (!s.isBefore(e)) continue
            out.add(ExerciseSegment(startTime = s, endTime = e, segmentType = d.type, repetitions = d.reps))
            free = e
        }
        return out
    }
}
