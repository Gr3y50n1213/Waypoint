package org.waypoint.core

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * Runs an interval workout during a recording (lib/interval_plan.dart makes the steps). Lives in
 * the recording service, so it keeps time with the screen off and the app closed. At each new
 * step it speaks the step ("Interval 3 of 6. Work, 400 metres."), vibrates (long for work,
 * twice for anything else) and asks for a lap, so the saved activity has one lap per step.
 *
 * Time steps count recording time except while paused by hand: standing still during a
 * recovery (auto-pause) still counts. Distance steps count recorded distance. Progress is saved
 * after every step, so a restart of the service carries on where it was.
 */
class IntervalCoach(
    context: Context,
    private val prefs: SharedPreferences,
    stepsJson: String,
    /** The recording's one voice (Speaker), shared with voice cues so they never overlap. */
    private val say: (String) -> Unit,
    /** Say "10 seconds" before a timed step ends (Settings, Voice cues, Interval countdown). */
    private val countdown: Boolean,
    private val onStep: () -> Unit,
) {
    companion object {
        private const val TAG = "WaypointIntervals"
        const val STEPS = "iv_steps"
        private const val INDEX = "iv_index"
        private const val START_M = "iv_start_m"
        private const val ACTIVE_MS = "iv_active_ms"
        private const val FINISHED = "iv_finished"

        /** Clears saved progress, for a new recording. */
        fun reset(prefs: SharedPreferences, stepsJson: String?) {
            val e = prefs.edit().remove(INDEX).remove(START_M).remove(ACTIVE_MS).remove(FINISHED)
            if (stepsJson.isNullOrEmpty()) e.remove(STEPS) else e.putString(STEPS, stepsJson)
            e.apply()
        }
    }

    private val steps: JSONArray = try {
        JSONArray(stepsJson)
    } catch (e: Exception) {
        JSONArray()
    }
    private var index = prefs.getInt(INDEX, 0)
    private var startM = prefs.getFloat(START_M, -1f).toDouble()
    private var activeMs = prefs.getLong(ACTIVE_MS, 0L)
    private var finished = prefs.getBoolean(FINISHED, false) || steps.length() == 0
    private var lastElapsed = -1L
    private var lastDistance = 0.0
    private val appContext = context.applicationContext

    /** The step whose 10-second warning was said, so it is said once. */
    private var warned = -1

    private fun step(i: Int): JSONObject? = if (i in 0 until steps.length()) steps.optJSONObject(i) else null

    /** Called about every second with the recording's totals. */
    fun update(distanceM: Double, elapsedMs: Long, pausedByHand: Boolean) {
        lastDistance = distanceM
        if (finished) return
        if (startM < 0) {
            // The first update of a new workout: the first step begins now.
            startM = distanceM
            lastElapsed = elapsedMs
            activeMs = 0
            announce(step(index))
            save()
            return
        }
        if (lastElapsed < 0) {
            // First update after a restart: carry on from the saved progress.
            lastElapsed = elapsedMs
            return
        }
        val dt = (elapsedMs - lastElapsed).coerceIn(0, 10_000)
        lastElapsed = elapsedMs
        if (!pausedByHand) activeMs += dt
        val s = step(index) ?: return
        val target = s.optDouble("target", 0.0)
        val done = done(s, distanceM)
        if (done >= target) {
            advance(distanceM)
        } else if (countdown && s.optString("kind") != "distance" && target > 20 &&
            target - done <= 10.5 && warned != index
        ) {
            warned = index
            speak("10 seconds.")
        }
    }

    private fun done(s: JSONObject, distanceM: Double): Double =
        if (s.optString("kind") == "distance") (distanceM - startM).coerceAtLeast(0.0) else activeMs / 1000.0

    private fun advance(distanceM: Double) {
        index += 1
        startM = distanceM
        activeMs = 0
        val next = step(index)
        if (next == null) {
            finished = true
            buzz(false)
            speak("Workout done. Keep going, or finish when you are ready.")
        } else {
            announce(next)
        }
        save()
        onStep()
    }

    private fun announce(s: JSONObject?) {
        if (s == null) return
        buzz(s.optBoolean("work", false))
        speak(s.optString("say", s.optString("name")))
    }

    private fun save() {
        prefs.edit()
            .putInt(INDEX, index)
            .putFloat(START_M, startM.toFloat())
            .putLong(ACTIVE_MS, activeMs)
            .putBoolean(FINISHED, finished)
            .apply()
    }

    /** Where the workout is, for the recording screen. */
    fun state(): JSONObject {
        val s = step(index)
        val o = JSONObject().put("index", index).put("count", steps.length()).put("finished", finished)
        if (s != null && !finished) {
            o.put("name", s.optString("name"))
                .put("kind", s.optString("kind"))
                .put("target", s.optDouble("target", 0.0))
                .put("done", if (startM < 0) 0.0 else done(s, lastDistance))
                .put("work", s.optBoolean("work", false))
            step(index + 1)?.let { n -> o.put("next", "${n.optString("name")} ${n.optString("label")}".trim()) }
        } else {
            o.put("name", "Workout done")
        }
        return o
    }

    private fun speak(text: String) {
        // Only where the workout is: a session plan's block names are typed by the person and
        // may say something personal, so they never go to the log.
        Log.i(TAG, if (index < steps.length()) "step ${index + 1} of ${steps.length()}" else "all steps done")
        say(text)
    }

    private fun buzz(long: Boolean) {
        try {
            val v: Vibrator = if (Build.VERSION.SDK_INT >= 31) {
                (appContext.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                appContext.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            val effect = if (long) {
                VibrationEffect.createOneShot(700, VibrationEffect.DEFAULT_AMPLITUDE)
            } else {
                VibrationEffect.createWaveform(longArrayOf(0, 180, 140, 180), -1)
            }
            v.vibrate(effect)
        } catch (e: Exception) {
            Log.w(TAG, "vibration failed: ${e.message}")
        }
    }

    /** Nothing of its own to stop: the voice belongs to the recording (Speaker). */
    fun shutdown() {}
}
