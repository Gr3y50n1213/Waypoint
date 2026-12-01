package org.waypoint.core

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import java.util.ArrayDeque

/**
 * Running and walking cadence from the phone's own step counter (the same count the phone's
 * health app shows), while a foot sport records. Nothing leaves the phone.
 *
 * The step counter reports a running total with the time of each change. Cadence is the steps
 * taken over the last [WINDOW_NS] divided by the time they took, from the sensor's own
 * timestamps, so a phone that delivers counts in bursts still gives the true rate. No new steps
 * for [STILL_NS] means standing: cadence 0.
 *
 * Android 10 and later ask for the Physical activity permission first; without it this stays off.
 */
class StepCadence(context: Context) : SensorEventListener {
    companion object {
        private const val TAG = "WaypointCadence"
        private const val WINDOW_NS = 12_000_000_000L
        private const val MIN_SPAN_NS = 4_000_000_000L
        private const val STILL_NS = 4_000_000_000L

        fun permitted(ctx: Context): Boolean =
            Build.VERSION.SDK_INT < 29 ||
                ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACTIVITY_RECOGNITION) ==
                PackageManager.PERMISSION_GRANTED

        fun available(ctx: Context): Boolean =
            (ctx.getSystemService(Context.SENSOR_SERVICE) as SensorManager)
                .getDefaultSensor(Sensor.TYPE_STEP_COUNTER) != null
    }

    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val counter: Sensor? = sensors.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)

    /** (sensor time in ns, total steps) for the last window. */
    private val samples = ArrayDeque<Pair<Long, Float>>()
    @Volatile private var running = false

    fun start(): Boolean {
        val s = counter ?: return false
        if (running) return true
        running = sensors.registerListener(this, s, SensorManager.SENSOR_DELAY_NORMAL, 0)
        if (!running) Log.w(TAG, "the step counter could not start")
        return running
    }

    fun stop() {
        if (!running) return
        sensors.unregisterListener(this)
        running = false
        synchronized(samples) { samples.clear() }
    }

    override fun onSensorChanged(e: SensorEvent) {
        if (e.sensor.type != Sensor.TYPE_STEP_COUNTER) return
        synchronized(samples) {
            samples.addLast(e.timestamp to e.values[0])
            while (samples.size > 2 && e.timestamp - samples.first.first > WINDOW_NS) samples.removeFirst()
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    /** Steps a minute now, or null when there is not yet enough to tell (just started). */
    fun stepsPerMinute(): Int? {
        val now = SystemClock.elapsedRealtimeNanos()
        synchronized(samples) {
            if (samples.isEmpty()) return null
            val last = samples.last
            if (now - last.first > STILL_NS) return 0
            val first = samples.first
            val span = last.first - first.first
            if (span < MIN_SPAN_NS) return null
            val steps = last.second - first.second
            if (steps <= 0f) return 0
            val spm = steps / (span / 60_000_000_000.0)
            // Above 260 a minute is not running; it is the phone being shaken.
            return spm.toInt().takeIf { it in 1..260 }
        }
    }
}
