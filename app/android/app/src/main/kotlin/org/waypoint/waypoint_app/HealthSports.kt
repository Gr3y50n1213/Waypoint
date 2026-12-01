// Generated from core/src/sports.rs by the core test `kotlin_table_is_current`
// (run it with WAYPOINT_WRITE_DART=1 to rewrite this file). Do not edit by hand.
package org.waypoint.waypoint_app

import androidx.health.connect.client.records.ExerciseSessionRecord as E

object HealthSports {
    /** The Health Connect exercise type for a sport key (indoor and pool variants included). */
    fun typeOf(key: String, indoor: Boolean, hasRoute: Boolean): Int = when (key) {
        "run" -> if (indoor) E.EXERCISE_TYPE_RUNNING_TREADMILL else E.EXERCISE_TYPE_RUNNING
        "ride" -> if (indoor) E.EXERCISE_TYPE_BIKING_STATIONARY else E.EXERCISE_TYPE_BIKING
        "swim" -> if (hasRoute) E.EXERCISE_TYPE_SWIMMING_OPEN_WATER else E.EXERCISE_TYPE_SWIMMING_POOL
        "walk" -> E.EXERCISE_TYPE_WALKING
        "hike" -> E.EXERCISE_TYPE_HIKING
        "strength" -> E.EXERCISE_TYPE_STRENGTH_TRAINING
        "yoga" -> E.EXERCISE_TYPE_YOGA
        "other" -> E.EXERCISE_TYPE_OTHER_WORKOUT
        "wheelchair" -> E.EXERCISE_TYPE_WHEELCHAIR
        "inline_skate" -> E.EXERCISE_TYPE_SKATING
        "rowing" -> E.EXERCISE_TYPE_ROWING
        "kayak" -> E.EXERCISE_TYPE_PADDLING
        "canoe" -> E.EXERCISE_TYPE_PADDLING
        "sup" -> E.EXERCISE_TYPE_PADDLING
        "surf" -> E.EXERCISE_TYPE_SURFING
        "ski_alpine" -> E.EXERCISE_TYPE_SKIING
        "ski_xc" -> E.EXERCISE_TYPE_SKIING
        "snowboard" -> E.EXERCISE_TYPE_SNOWBOARDING
        "snowshoe" -> E.EXERCISE_TYPE_SNOWSHOEING
        "ice_skate" -> E.EXERCISE_TYPE_ICE_SKATING
        "hiit" -> E.EXERCISE_TYPE_HIGH_INTENSITY_INTERVAL_TRAINING
        "indoor_rower" -> E.EXERCISE_TYPE_ROWING_MACHINE
        "elliptical" -> E.EXERCISE_TYPE_ELLIPTICAL
        "stair_stepper" -> E.EXERCISE_TYPE_STAIR_CLIMBING_MACHINE
        "circuit" -> E.EXERCISE_TYPE_CALISTHENICS
        "pilates" -> E.EXERCISE_TYPE_PILATES
        "stretching" -> E.EXERCISE_TYPE_STRETCHING
        "dance" -> E.EXERCISE_TYPE_DANCING
        "climbing" -> E.EXERCISE_TYPE_ROCK_CLIMBING
        "bouldering" -> E.EXERCISE_TYPE_ROCK_CLIMBING
        "soccer" -> E.EXERCISE_TYPE_SOCCER
        "basketball" -> E.EXERCISE_TYPE_BASKETBALL
        "tennis" -> E.EXERCISE_TYPE_TENNIS
        "pickleball" -> E.EXERCISE_TYPE_OTHER_WORKOUT
        "badminton" -> E.EXERCISE_TYPE_BADMINTON
        "volleyball" -> E.EXERCISE_TYPE_VOLLEYBALL
        "golf" -> E.EXERCISE_TYPE_GOLF
        "martial_arts" -> E.EXERCISE_TYPE_MARTIAL_ARTS
        "boxing" -> E.EXERCISE_TYPE_BOXING
        "vr" -> E.EXERCISE_TYPE_OTHER_WORKOUT
        else -> E.EXERCISE_TYPE_OTHER_WORKOUT
    }

    /** The sport key for a Health Connect exercise type; the first sport in the table wins. */
    fun keyOf(type: Int): String = when (type) {
        E.EXERCISE_TYPE_RUNNING_TREADMILL -> "run"
        E.EXERCISE_TYPE_BIKING_STATIONARY -> "ride"
        E.EXERCISE_TYPE_SWIMMING_POOL -> "swim"
        E.EXERCISE_TYPE_WEIGHTLIFTING -> "strength"
        E.EXERCISE_TYPE_RUNNING -> "run"
        E.EXERCISE_TYPE_BIKING -> "ride"
        E.EXERCISE_TYPE_WALKING -> "walk"
        E.EXERCISE_TYPE_HIKING -> "hike"
        E.EXERCISE_TYPE_SWIMMING_OPEN_WATER -> "swim"
        E.EXERCISE_TYPE_STRENGTH_TRAINING -> "strength"
        E.EXERCISE_TYPE_YOGA -> "yoga"
        E.EXERCISE_TYPE_WHEELCHAIR -> "wheelchair"
        E.EXERCISE_TYPE_SKATING -> "inline_skate"
        E.EXERCISE_TYPE_ROWING -> "rowing"
        E.EXERCISE_TYPE_PADDLING -> "kayak"
        E.EXERCISE_TYPE_SURFING -> "surf"
        E.EXERCISE_TYPE_SKIING -> "ski_alpine"
        E.EXERCISE_TYPE_SNOWBOARDING -> "snowboard"
        E.EXERCISE_TYPE_SNOWSHOEING -> "snowshoe"
        E.EXERCISE_TYPE_ICE_SKATING -> "ice_skate"
        E.EXERCISE_TYPE_HIGH_INTENSITY_INTERVAL_TRAINING -> "hiit"
        E.EXERCISE_TYPE_ROWING_MACHINE -> "indoor_rower"
        E.EXERCISE_TYPE_ELLIPTICAL -> "elliptical"
        E.EXERCISE_TYPE_STAIR_CLIMBING_MACHINE -> "stair_stepper"
        E.EXERCISE_TYPE_CALISTHENICS -> "circuit"
        E.EXERCISE_TYPE_PILATES -> "pilates"
        E.EXERCISE_TYPE_STRETCHING -> "stretching"
        E.EXERCISE_TYPE_DANCING -> "dance"
        E.EXERCISE_TYPE_ROCK_CLIMBING -> "climbing"
        E.EXERCISE_TYPE_SOCCER -> "soccer"
        E.EXERCISE_TYPE_BASKETBALL -> "basketball"
        E.EXERCISE_TYPE_TENNIS -> "tennis"
        E.EXERCISE_TYPE_BADMINTON -> "badminton"
        E.EXERCISE_TYPE_VOLLEYBALL -> "volleyball"
        E.EXERCISE_TYPE_GOLF -> "golf"
        E.EXERCISE_TYPE_MARTIAL_ARTS -> "martial_arts"
        E.EXERCISE_TYPE_BOXING -> "boxing"
        else -> "other"
    }

    /** The sport's name, for an imported workout's title ("Rowing from Garmin"). */
    fun nameOf(key: String): String = when (key) {
        "run" -> "Run"
        "ride" -> "Ride"
        "walk" -> "Walk"
        "hike" -> "Hike"
        "swim" -> "Swim"
        "strength" -> "Strength"
        "yoga" -> "Yoga and mobility"
        "other" -> "Other"
        "wheelchair" -> "Wheelchair"
        "inline_skate" -> "Inline skate"
        "rowing" -> "Rowing"
        "kayak" -> "Kayak"
        "canoe" -> "Canoe"
        "sup" -> "Stand-up paddle"
        "surf" -> "Surf"
        "ski_alpine" -> "Downhill ski"
        "ski_xc" -> "Cross-country ski"
        "snowboard" -> "Snowboard"
        "snowshoe" -> "Snowshoe"
        "ice_skate" -> "Ice skate"
        "hiit" -> "HIIT"
        "indoor_rower" -> "Indoor rower"
        "elliptical" -> "Elliptical"
        "stair_stepper" -> "Stair stepper"
        "circuit" -> "Circuit training"
        "pilates" -> "Pilates"
        "stretching" -> "Stretching"
        "dance" -> "Dance"
        "climbing" -> "Rock climbing"
        "bouldering" -> "Bouldering"
        "soccer" -> "Soccer"
        "basketball" -> "Basketball"
        "tennis" -> "Tennis"
        "pickleball" -> "Pickleball"
        "badminton" -> "Badminton"
        "volleyball" -> "Volleyball"
        "golf" -> "Golf"
        "martial_arts" -> "Martial arts"
        "boxing" -> "Boxing"
        "vr" -> "VR workout"
        else -> "Workout"
    }

    /** Indoors by its type (no route expected). */
    fun indoor(type: Int): Boolean = type == E.EXERCISE_TYPE_RUNNING_TREADMILL ||
        type == E.EXERCISE_TYPE_BIKING_STATIONARY ||
        type == E.EXERCISE_TYPE_SWIMMING_POOL ||
        type == E.EXERCISE_TYPE_ROWING_MACHINE ||
        type == E.EXERCISE_TYPE_ELLIPTICAL ||
        type == E.EXERCISE_TYPE_STAIR_CLIMBING_MACHINE
}
