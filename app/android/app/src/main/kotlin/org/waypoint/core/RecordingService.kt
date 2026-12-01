package org.waypoint.core

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.SystemClock
import android.widget.RemoteViews
import org.waypoint.waypoint_app.WaypointWidgets
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import org.json.JSONObject
import org.waypoint.waypoint_app.LaunchTargets
import org.waypoint.waypoint_app.MainActivity
import org.waypoint.waypoint_app.R
import java.io.File
import java.util.Calendar
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Foreground service that records GPS fixes into the crash-safe journal (Rust core).
 *
 * The journal is written here, in the service, not in the Flutter UI, so recording keeps going
 * when the screen is locked or the UI is closed. If Android kills the process, the system
 * restarts the service (START_STICKY) and it resumes from the journal.
 */
class RecordingService : Service(), LocationListener {
    companion object {
        const val ACTION_START = "org.waypoint.action.START"
        const val ACTION_STOP = "org.waypoint.action.STOP"
        const val ACTION_FINISH = "org.waypoint.action.FINISH"
        const val ACTION_PAUSE = "org.waypoint.action.PAUSE"
        const val ACTION_LAP = "org.waypoint.action.LAP"
        const val ACTION_RECOVER = "org.waypoint.action.RECOVER"
        const val EXTRA_SPORT = "sport"
        const val EXTRA_PAUSED = "paused"
        const val EXTRA_AUTO_PAUSE = "auto_pause"
        const val EXTRA_CUES = "cues"
        /** What voice cues say and when (VoiceOptions, from Settings, Voice cues). */
        const val EXTRA_VOICE = "voice"
        /** An interval workout's steps (JSON, lib/interval_plan.dart), or none. */
        const val EXTRA_INTERVALS = "intervals"

        /** Live share is on: who it goes to, shown in the notification ("Live: Jordan, Samir"). */
        @Volatile
        var liveLabel: String? = null

        /** How far is left of a route being followed ("2.1 mi to go"), or none. */
        @Volatile
        var routeLeft: String? = null

        /** The running service, for a cue the app asks for (off route). */
        @Volatile
        private var current: RecordingService? = null

        /** Off route ([off]) or back on it: said when voice cues are on. */
        fun routeCue(off: Boolean) {
            val r = current ?: return
            r.main.post { r.cues?.route(off) }
        }

        /**
         * A turn on the followed route: two short buzzes ahead of it, one long at it ([now]), and
         * [text] said when voice cues for routes are on. Comes through on silent, like the rest
         * alarm, since it is about where to go.
         */
        fun routeTurn(text: String, now: Boolean) {
            val r = current ?: return
            r.main.post {
                r.buzz(if (now) longArrayOf(0, 450) else longArrayOf(0, 70, 110, 70))
                r.cues?.turn(text)
            }
        }

        /** A strength workout: "12 sets done", for the card and the widget; null for other sports. */
        @Volatile
        var workoutLine: String? = null

        /**
         * A rest between sets (Stage 5): the card counts down to [endsAt] (wall clock ms) and at the
         * end the phone vibrates and, when voice cues are on, says "Rest over." and [next]. Null
         * ends the rest early (skipped).
         */
        fun rest(endsAt: Long?, next: String?) {
            val r = current ?: return
            r.main.post { r.setRest(endsAt, next) }
        }

        /** Where a running interval workout is (JSON), for the recording screen; null when none. */
        @Volatile
        var intervalState: String? = null

        /**
         * A write to the recording failed because storage is full (JournalWrites), and no point
         * has been written since: said on the card and the Record screen.
         */
        @Volatile
        var storageFull = false
            private set

        /** Whether the recording last started is indoors, for carrying it on after a crash. */
        fun sessionIndoor(ctx: Context): Boolean =
            ctx.getSharedPreferences(SESSION_PREFS, Context.MODE_PRIVATE).getBoolean(EXTRA_INDOOR, false)

        /** The same key as MainActivity.EXTRA_LAUNCH: where the app should open. */
        private const val EXTRA_LAUNCH = "org.waypoint.launch"
        const val EXTRA_IMPERIAL = "imperial"
        /** Indoors: no GPS; distance from a treadmill, footpod, trainer or the phone's steps. */
        const val EXTRA_INDOOR = "indoor"
        /** The sport's name and its indoor distance sources, from the app's sport table. */
        const val EXTRA_SPORT_NAME = "sport_name"
        const val EXTRA_SOURCES = "sources"
        /** The running recording's options, kept so a restart after a crash uses them too. */
        private const val SESSION_PREFS = "waypoint_session"
        private const val CHANNEL = "recording"
        private const val NOTIF_ID = 1001
        private const val TAG = "WaypointRecording"
        private val SPORTS = listOf("Run", "Ride", "Walk", "Hike", "Swim", "Strength", "Yoga", "Activity")

        fun journalFile(ctx: Context): File =
            File(ctx.filesDir, "recording").also { it.mkdirs() }.resolve("active.wpj")

        fun dbFile(ctx: Context): File = File(ctx.filesDir, "log.db")

        private const val SAVING_TIMEOUT_MS = 60_000L

        @Volatile
        private var savingSince = 0L

        /** Marks that a stop was requested; cleared when the save finishes, or expires after 60 s. */
        fun markSaving() { savingSince = System.currentTimeMillis() }
        fun clearSaving() { savingSince = 0L }
        fun isSaving(): Boolean =
            savingSince != 0L && System.currentTimeMillis() - savingSince < SAVING_TIMEOUT_MS

        fun sportName(code: Int) = SPORTS.getOrElse(code) { "Activity" }
    }

    private var gpsThread: HandlerThread? = null
    private var locationManager: LocationManager? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var active = false
    private var paused = false
    private var sportCode = 0
    private var imperial = false
    private var indoor = false
    /** Indoor samples sent, and how many took their distance from steps (to learn the step length). */
    private var indoorSamples = 0
    private var stepSamples = 0
    private var cues: VoiceCues? = null
    /** The one voice for cues and the interval coach. */
    private var speaker: Speaker? = null
    /** Moving time when the current lap began, for "Lap 2, 4 minutes 58". */
    private var lapStartMoving = 0L
    private var coach: IntervalCoach? = null
    /** Steps a minute from the phone's step counter, on foot (Run, Walk, Hike) with permission. */
    private var steps: StepCadence? = null

    /**
     * Interval steps and voice cues need a quicker beat than the notification: about every
     * second, so a split is said within a second of the distance being passed.
     */
    private val coachTick = object : Runnable {
        override fun run() {
            if (!active || (coach == null && cues == null)) return
            try {
                val st = coreCallObject("status", JSONObject().put("now_ms", System.currentTimeMillis()))
                if (st.optBoolean("running")) {
                    val s = st.getJSONObject("status")
                    coach?.let { c ->
                        c.update(s.getDouble("distance_m"), s.getLong("elapsed_ms"), paused)
                        intervalState = c.state().toString()
                    }
                    cues?.update(
                        s.getDouble("distance_m"),
                        s.getLong("moving_ms"),
                        HeartRateSensor.latestBpm(),
                        s.getString("state"),
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "second update failed: ${e.message}")
            }
            main.postDelayed(this, 1000)
        }
    }

    private val ticker = object : Runnable {
        override fun run() {
            if (active) {
                refreshNotification()
                main.postDelayed(this, 5000)
            }
        }
    }

    private val indoorTick = object : Runnable {
        override fun run() {
            if (!active || !indoor) return
            try {
                val args = indoorSample(System.currentTimeMillis())
                val outcome = coreCallObject("indoor", args).optString("outcome")
                if (outcome == "recorded") noteWrite(null)
                if (!paused) {
                    indoorSamples++
                    if (args.optString("source") == "steps") stepSamples++
                }
            } catch (e: Exception) {
                Log.e(TAG, "indoor sample failed: ${e.message}")
                noteWrite(e)
            }
            main.postDelayed(this, 1000)
        }
    }

    /**
     * One indoor sample. Distance and speed from the first fresh source for the sport (a smart
     * treadmill or bike first, then a footpod or a wheel sensor), else on foot the phone's steps
     * times the learned step length (IndoorStride). The core keeps the running total (indoor.rs).
     */
    /** The running sport's name as the app gave it (every sport), else the built-in list. */
    private fun currentSportName(): String =
        getSharedPreferences(SESSION_PREFS, Context.MODE_PRIVATE).getString(EXTRA_SPORT_NAME, null)
            ?.takeIf { it.isNotBlank() } ?: sportName(sportCode)

    private fun indoorSample(now: Long): JSONObject {
        val args = JSONObject().put("time_ms", now)
        // The app says which sources can measure this sport honestly (none for a gym or a
        // court); a recording started by an older app falls back to the old rule.
        val given = getSharedPreferences(SESSION_PREFS, Context.MODE_PRIVATE).getString(EXTRA_SOURCES, null)
        val sources = given?.split(',')?.filter { it.isNotBlank() } ?: when (sportCode) {
            1 -> listOf("bike", "cadence_speed")
            0, 2, 3 -> listOf("treadmill", "footpod")
            else -> listOf("treadmill", "bike", "footpod", "cadence_speed")
        }
        val src = sources.firstOrNull {
            SensorHub.latestFrom(it, "speed_ms") != null || SensorHub.latestFrom(it, "distance_m") != null
        }
        if (src != null) {
            args.put("source", src)
            SensorHub.latestFrom(src, "distance_m")?.let { args.put("total_m", it) }
            SensorHub.latestFrom(src, "speed_ms")?.let { args.put("speed_ms", it) }
        } else if (sportCode in listOf(0, 2, 3)) {
            steps?.stepsPerMinute()?.let { spm ->
                args.put("source", "steps").put("speed_ms", spm / 60.0 * IndoorStride.metres(this, sportCode))
            }
        }
        SensorHub.latestFrom("treadmill", "incline_pct")?.let { args.put("incline_pct", it) }
        // A stair climber's own climb and floors: the core counts them from this recording only.
        SensorHub.latestFrom("stair", "elevation_gain_m")?.let { args.put("climb_total_m", it) }
        SensorHub.latestFrom("stair", "floors")?.let { args.put("floors", it.roundToInt()) }
        HeartRateSensor.latestBpm()?.let { args.put("hr", it) }
        sensorCadence()?.let { args.put("cadence", it) }
        SensorHub.latest("power_w")?.let { args.put("power", it.roundToInt().coerceAtLeast(0)) }
        return args
    }

    /** Notes a finished indoor recording that measured mostly by steps, so correcting it teaches the step length. */
    private fun noteIndoor(info: JSONObject) {
        if (!indoor || indoorSamples == 0) return
        IndoorStride.noteRecording(
            this, info.getLong("start_ms"), info.getInt("sport"), stepSamples.toDouble() / indoorSamples,
        )
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannel()
        // Must be called promptly after startForegroundService(), as the kind of service this
        // recording is: indoors a workout service (no location needed), outdoors a location one.
        val wantsIndoor = if (intent?.action == ACTION_START) {
            intent.getBooleanExtra(EXTRA_INDOOR, false)
        } else {
            getSharedPreferences(SESSION_PREFS, Context.MODE_PRIVATE).getBoolean(EXTRA_INDOOR, false)
        }
        if (!goForeground(wantsIndoor)) {
            // Android would not let it run (a restart by the system on Android 14 and newer with
            // the app closed). Stop cleanly instead of crashing; the journal is kept, and the
            // app offers to carry on with the recording when it is opened.
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            when (intent?.action) {
                ACTION_START -> {
                    val session = getSharedPreferences(SESSION_PREFS, Context.MODE_PRIVATE)
                    session.edit()
                        .putBoolean(EXTRA_AUTO_PAUSE, intent.getBooleanExtra(EXTRA_AUTO_PAUSE, true))
                        .putBoolean(EXTRA_CUES, intent.getBooleanExtra(EXTRA_CUES, false))
                        .putBoolean(EXTRA_IMPERIAL, intent.getBooleanExtra(EXTRA_IMPERIAL, false))
                        .putBoolean(EXTRA_INDOOR, intent.getBooleanExtra(EXTRA_INDOOR, false))
                        .putString(EXTRA_SPORT_NAME, intent.getStringExtra(EXTRA_SPORT_NAME))
                        .putString(EXTRA_SOURCES, intent.getStringExtra(EXTRA_SOURCES))
                        .putString(EXTRA_VOICE, intent.getStringExtra(EXTRA_VOICE))
                        .apply()
                    IntervalCoach.reset(session, intent.getStringExtra(EXTRA_INTERVALS))
                    startNew(intent.getIntExtra(EXTRA_SPORT, 0))
                }
                ACTION_STOP -> stopAndSave()
                ACTION_FINISH -> finishForReview()
                ACTION_PAUSE -> setPaused(intent.getBooleanExtra(EXTRA_PAUSED, true))
                ACTION_LAP -> lap()
                else -> recoverSession() // ACTION_RECOVER, or a restart by the system
            }
        } catch (e: Exception) {
            Log.e(TAG, "command failed: ${e.message}")
            if (!active) shutDown()
        }
        return START_STICKY
    }

    private fun startNew(sport: Int) {
        if (active) return
        sportCode = sport
        val journal = journalFile(this)
        coreCall(
            "start",
            JSONObject().put("path", journal.absolutePath).put("sport", sport)
                .put("start_ms", System.currentTimeMillis()),
        )
        applyOptions()
        lapStartMoving = 0L
        if (indoor) beginIndoor() else beginLocationUpdates()
        cues?.started()
    }

    /** Applies the sport's options (saved at start) to the running recording. */
    private fun applyOptions() {
        val p = getSharedPreferences(SESSION_PREFS, Context.MODE_PRIVATE)
        imperial = p.getBoolean(EXTRA_IMPERIAL, false)
        indoor = p.getBoolean(EXTRA_INDOOR, false)
        coreCall(
            "options",
            JSONObject().put("auto_pause", p.getBoolean(EXTRA_AUTO_PAUSE, true)).put("indoor", indoor),
        )
        val voice = VoiceOptions.parse(p.getString(EXTRA_VOICE, null))
        val cuesOn = p.getBoolean(EXTRA_CUES, false)
        val steps = p.getString(IntervalCoach.STEPS, null)
        speaker?.shutdown()
        speaker = if (cuesOn || steps != null) Speaker(this, Speaker.RATES[voice.rate]) else null
        val say: (String) -> Unit = { text -> speaker?.say(text) }
        cues = if (cuesOn) VoiceCues(say, imperial, ride = sportCode == 1, options = voice) else null
        coach?.shutdown()
        coach = steps?.let {
            IntervalCoach(this, p, it, say, countdown = voice.has(VoiceOptions.INTERVALS)) { main.post { lap() } }
        }
        intervalState = coach?.state()?.toString()
    }

    private fun recoverSession() {
        if (active) return
        val journal = journalFile(this)
        if (!journal.exists()) {
            shutDown()
            return
        }
        coreCall(
            "resume",
            JSONObject().put("path", journal.absolutePath).put("now_ms", System.currentTimeMillis()),
        )
        applyOptions()
        if (indoor) beginIndoor() else beginLocationUpdates()
    }

    private fun beginLocationUpdates() {
        val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val thread = HandlerThread("waypoint-gps").also { it.start() }
        try {
            lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, this, thread.looper)
        } catch (e: SecurityException) {
            thread.quitSafely()
            // Keep the (empty) journal so the UI can explain; the user can discard it.
            coreCall("detach")
            throw e
        }
        locationManager = lm
        gpsThread = thread
        beginCommon()
    }

    /** Indoors: no GPS. A sample a second from the sensors, or from the phone's steps. */
    private fun beginIndoor() {
        indoorSamples = 0
        stepSamples = 0
        beginCommon()
        main.post(indoorTick)
    }

    /** What every recording needs, indoors or out: wake lock, sensors, the notification beat. */
    private fun beginCommon() {
        storageFull = false
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "waypoint:recording")
            .also { it.acquire(12L * 60 * 60 * 1000) }
        active = true
        paused = false
        HeartRateSensor.connectSaved(this)
        current = this
        main.post(ticker)
        if (coach != null || cues != null) main.post(coachTick)
        if (sportCode in listOf(0, 2, 3) && StepCadence.permitted(this) && StepCadence.available(this)) {
            steps = StepCadence(this).also { it.start() }
        }
    }

    override fun onLocationChanged(loc: Location) {
        if (!active) return
        val args = JSONObject()
            .put("time_ms", loc.time)
            .put("lat", loc.latitude)
            .put("lon", loc.longitude)
        if (loc.hasAltitude()) args.put("ele", loc.altitude)
        if (loc.hasAccuracy()) args.put("accuracy", loc.accuracy.toDouble())
        HeartRateSensor.latestBpm()?.let { args.put("hr", it) }
        sensorCadence()?.let { args.put("cadence", it) }
        SensorHub.latest("power_w")?.let { args.put("power", it.roundToInt().coerceAtLeast(0)) }
        try {
            // Only a point that was written shows there is room again.
            if (coreCallObject("fix", args).optString("outcome") == "recorded") noteWrite(null)
        } catch (e: Exception) {
            Log.e(TAG, "fix failed: ${e.message}")
            noteWrite(e)
        }
    }

    /**
     * Notes how a write to the recording went ([error] null: a point was written). A full phone
     * is said on the card at once; any other failure says nothing about space either way.
     */
    private fun noteWrite(error: Exception?) {
        val full = error != null && JournalWrites.storageFull(error.message, filesDir.usableSpace)
        if (error != null && !full) return
        if (full == storageFull) return
        storageFull = full
        main.post { if (active) refreshNotification() }
    }

    @Deprecated("Required on older Android versions")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    override fun onProviderEnabled(provider: String) {}
    override fun onProviderDisabled(provider: String) {}

    /**
     * Cadence for this sample: a footpod's or a bike sensor's when one is fresh, else the phone's
     * step counter. Running cadence is stored as strides a minute (steps / 2), as watches and
     * their files do; cycling cadence as crank turns a minute.
     */
    private fun sensorCadence(): Int? {
        SensorHub.latest("cadence_spm")?.let { return (it / 2).roundToInt() }
        SensorHub.latest("cadence_rpm")?.let { return it.roundToInt() }
        return steps?.stepsPerMinute()?.let { (it + 1) / 2 }
    }

    private fun setPaused(p: Boolean) {
        if (!active) return
        try {
            coreCall("pause", JSONObject().put("paused", p).put("time_ms", System.currentTimeMillis()))
        } catch (e: Exception) {
            Log.e(TAG, "pause failed: ${e.message}")
            noteWrite(e)
            return
        }
        paused = p
        refreshNotification()
    }

    private fun lap() {
        if (!active) return
        val before = read()
        try {
            coreCall("lap", JSONObject().put("time_ms", System.currentTimeMillis()))
        } catch (e: Exception) {
            // The interval coach calls this too, where nothing else would catch it.
            Log.e(TAG, "lap failed: ${e.message}")
            noteWrite(e)
            return
        }
        if (before != null) {
            cues?.lap(before.laps, before.movingMs - lapStartMoving)
            lapStartMoving = before.movingMs
        }
        // At once, not at the next beat: the card must not lag behind the button.
        refreshNotification()
    }

    /** "Recording finished. 5.2 miles in 48 minutes." when cues are on. */
    private fun sayFinished() {
        val s = read() ?: return
        cues?.finished(s.distanceM, s.movingMs)
    }

    /**
     * Ends the recording but leaves it unsaved in the journal, so the app can show a finish screen
     * where the person names it, changes it or discards it. Nothing is lost if the app closes
     * first: the journal is found again as an unfinished recording.
     */
    private fun finishForReview() {
        if (!active) {
            shutDown()
            return
        }
        sayFinished()
        active = false
        stopLocation()
        try {
            coreCall("finish")
            val journal = journalFile(this)
            val info = coreCallObject("journal_info", JSONObject().put("path", journal.absolutePath))
            if (info.getInt("points") == 0) journal.delete() else noteIndoor(info)
        } catch (e: Exception) {
            Log.e(TAG, "finish failed: ${e.message}")
        }
        shutDown()
    }

    private fun stopAndSave() {
        markSaving()
        try {
            doStopAndSave()
        } finally {
            clearSaving()
        }
    }

    private fun doStopAndSave() {
        if (!active) {
            shutDown()
            return
        }
        sayFinished()
        active = false
        stopLocation()
        try {
            coreCall("finish")
            val journal = journalFile(this)
            val info = coreCallObject("journal_info", JSONObject().put("path", journal.absolutePath))
            if (info.getInt("points") == 0) {
                journal.delete()
            } else {
                noteIndoor(info)
                sportCode = info.getInt("sport")
                val start = Date(info.getLong("start_ms"))
                val hour = Calendar.getInstance().apply { time = start }.get(Calendar.HOUR_OF_DAY)
                val partOfDay = when (hour) {
                    in 5..11 -> "Morning"
                    in 12..16 -> "Afternoon"
                    in 17..20 -> "Evening"
                    else -> "Night"
                }
                val name = "$partOfDay ${currentSportName().lowercase(Locale.US)}"
                try {
                    val store = JSONObject().put("db", dbFile(this).absolutePath).put("key_hex", DbKey.hex(this))
                    val saved = coreCallObject(
                        "store_save_journal",
                        JSONObject(store.toString()).put("journal", journal.absolutePath).put("name", name),
                    )
                    journal.delete()
                    // To Health Connect too, when the person turned that on (off by default).
                    org.waypoint.waypoint_app.HealthWriteBack.afterSave(this, saved.getString("id"), store)
                } catch (e: Exception) {
                    // Keep the journal: nothing is lost, the app offers to save it again.
                    Log.e(TAG, "save failed, journal kept: ${e.message}")
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "stop failed: ${e.message}")
        }
        shutDown()
    }

    private fun stopLocation() {
        try {
            locationManager?.removeUpdates(this)
        } catch (_: Exception) {
        }
        locationManager = null
        gpsThread?.quitSafely()
        gpsThread = null
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        main.removeCallbacks(ticker)
        main.removeCallbacks(coachTick)
        main.removeCallbacks(indoorTick)
        steps?.stop()
        steps = null
    }

    private fun shutDown() {
        WaypointWidgets.setLive(this, null)
        cues = null
        coach?.shutdown()
        coach = null
        // A last "Recording finished" may still be speaking: let it end.
        speaker?.shutdownAfterSpeaking()
        speaker = null
        main.removeCallbacks(restOver)
        restEndsAt = 0L
        storageFull = false
        workoutLine = null
        if (current === this) current = null
        intervalState = null
        liveLabel = null
        routeLeft = null
        HeartRateSensor.disconnect()
        stopLocation()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        // Do not finish the journal here: if the system killed us it must stay resumable.
        stopLocation()
        super.onDestroy()
    }

    // ---- notification ----

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Recording", NotificationManager.IMPORTANCE_LOW),
            )
        }
    }

    private fun actionIntent(action: String, requestCode: Int, paused: Boolean? = null): PendingIntent {
        val i = Intent(this, RecordingService::class.java).setAction(action)
        if (paused != null) i.putExtra(EXTRA_PAUSED, paused)
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        return if (Build.VERSION.SDK_INT >= 26) {
            PendingIntent.getForegroundService(this, requestCode, i, flags)
        } else {
            PendingIntent.getService(this, requestCode, i, flags)
        }
    }

    /** What the notification shows, read from the recording. */
    private class Shown(
        val state: String,
        val distanceM: Double,
        val movingMs: Long,
        val elapsedMs: Long,
        val laps: Int,
        val pausedForMs: Long,
    )

    /**
     * The recording on the lock screen and in the shade (polish pass 1.7), in the system's own
     * colours so it reads in light and dark: the sport and its state, the time large (moving
     * time, which stops while paused, counted by the system so it never lags), then Distance,
     * Avg pace (Avg speed on a ride) and Heart rate (Lap without a sensor), with Pause and Lap,
     * or Resume and Finish when paused. Collapsed it is one line, "Run, 24:13, 2.41 mi". On the
     * lock screen only time and distance show; who a live share goes to stays hidden. Finish opens
     * the app on its Save screen. On Android 16 it asks to be a Live Update, with how far is left
     * of an interval workout as a progress bar.
     */
    private fun buildNotification(s: Shown?): Notification {
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        val sport = currentSportName()
        val word = when (s?.state) {
            "paused" -> "Paused"
            "auto_paused" -> "Auto-paused"
            null -> "Starting"
            else -> "Recording"
        }
        val running = s != null && s.state != "paused" && s.state != "auto_paused"
        val unit = if (imperial) "mi" else "km"
        val measures = measuresDistance()
        val dist = s?.takeIf { measures }?.let { "%.2f %s".format(Locale.US, if (imperial) it.distanceM / 1609.344 else it.distanceM / 1000.0, unit) }
            ?: workoutLine?.takeIf { s != null }
        val rest = resting()
        val restLeft = restEndsAt - System.currentTimeMillis()
        val clock = s?.let { clockText(it.movingMs) }
        val one = listOfNotNull(sport, clock, dist).joinToString(", ")
        val full = storageFull && s != null
        val notSaving = "Not saving. Free some space."
        val title = when {
            full -> "$sport · Storage full"
            rest -> "$sport · Resting"
            else -> "$sport · $word"
        }
        val b = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_waypoint)
            .setContentTitle(title)
            .setContentText(listOfNotNull(clock, dist).joinToString(", ").ifEmpty { "Recording" })
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .setCategory(NotificationCompat.CATEGORY_WORKOUT)
            // Your colour only on the small icon and the buttons; the card keeps the system's.
            .setColor(WaypointWidgets.color(this, "p", 0xFF327659.toInt()))
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            // On the lock screen: time and distance only.
            .setPublicVersion(
                NotificationCompat.Builder(this, CHANNEL)
                    .setSmallIcon(R.drawable.ic_stat_waypoint)
                    .setContentTitle(if (full) "$sport, storage full, not saving" else one)
                    .setColor(WaypointWidgets.color(this, "p", 0xFF327659.toInt()))
                    .setCategory(NotificationCompat.CATEGORY_WORKOUT)
                    .build(),
            )
        val base = SystemClock.elapsedRealtime() - (s?.movingMs ?: 0L)
        if (Build.VERSION.SDK_INT < 36 && s != null) {
            val big = RemoteViews(packageName, R.layout.notification_recording)
            big.setTextViewText(R.id.n_title, title)
            if (rest) {
                // The rest counts down; the workout's own time is in the slots below.
                big.setChronometer(R.id.n_clock, SystemClock.elapsedRealtime() + restLeft, null, true)
                big.setChronometerCountDown(R.id.n_clock, true)
            } else {
                big.setChronometer(R.id.n_clock, base, null, running)
            }
            big.setTextViewText(
                R.id.n_sub,
                when {
                    full -> notSaving
                    s.state == "paused" -> "Stopped. Paused for ${clockText(s.pausedForMs)}."
                    s.state == "auto_paused" -> "Stopped moving. Starts again when you move."
                    else -> if (rest) restNext?.let { "Next: $it" } ?: "" else ""
                },
            )
            val hr = HeartRateSensor.latestBpm()
            val slots = if (measures) {
                val (l2, v2) = averageText(s.distanceM, s.movingMs)
                listOf(
                    "Distance" to dist,
                    l2 to v2,
                    if (hr != null) "Heart rate" to "$hr bpm" else "Lap" to "${s.laps}",
                )
            } else {
                // No distance to show: the time so far, the sets done (strength) and heart rate.
                listOfNotNull(
                    "Time" to clockText(s.movingMs),
                    workoutLine?.let { "Sets" to it.substringBefore(' ') },
                    hr?.let { "Heart rate" to "$it bpm" },
                )
            }
            val ls = listOf(R.id.n_l1, R.id.n_l2, R.id.n_l3)
            val vs = listOf(R.id.n_v1, R.id.n_v2, R.id.n_v3)
            for (i in 0 until 3) {
                big.setTextViewText(ls[i], slots.getOrNull(i)?.first ?: "")
                big.setTextViewText(vs[i], slots.getOrNull(i)?.second ?: "")
            }
            // Never a share without you knowing: the card says so while it runs.
            val line = listOfNotNull(liveLabel, routeLeft).joinToString(" · ")
            big.setTextViewText(R.id.n_line, line)
            big.setViewVisibility(R.id.n_line, if (line.isEmpty()) android.view.View.GONE else android.view.View.VISIBLE)
            val small = RemoteViews(packageName, R.layout.notification_recording_small)
            small.setTextViewText(R.id.n_s_sport, if (rest) "Rest, " else "$sport, ")
            if (rest) {
                small.setChronometer(R.id.n_s_clock, SystemClock.elapsedRealtime() + restLeft, null, true)
                small.setChronometerCountDown(R.id.n_s_clock, true)
            } else {
                small.setChronometer(R.id.n_s_clock, base, null, running)
            }
            small.setTextViewText(R.id.n_s_rest, if (full) ", storage full" else dist?.let { ", $it" } ?: "")
            b.setStyle(NotificationCompat.DecoratedCustomViewStyle())
                .setCustomContentView(small)
                .setCustomBigContentView(big)
            b.setShowWhen(false)
        } else if (s != null && rest) {
            b.setWhen(restEndsAt).setUsesChronometer(true).setChronometerCountDown(true).setShowWhen(true)
            b.setContentText(listOfNotNull(restNext?.let { "Next: $it" }, dist).joinToString(" · "))
        } else if (s != null && running) {
            b.setWhen(System.currentTimeMillis() - s.movingMs).setUsesChronometer(true).setShowWhen(true)
            val avg = if (measures) averageText(s.distanceM, s.movingMs).second else null
            b.setContentText(listOfNotNull(dist, avg, liveLabel, routeLeft).joinToString(" · "))
        } else {
            b.setShowWhen(false)
        }
        if (full) b.setContentText(notSaving)
        if (paused) {
            b.addAction(R.drawable.ic_n_play, "Resume", actionIntent(ACTION_PAUSE, 1, false))
            b.addAction(R.drawable.ic_n_finish, "Finish", finishIntent())
        } else {
            b.addAction(R.drawable.ic_n_pause, "Pause", actionIntent(ACTION_PAUSE, 1, true))
            // Laps mark distance; a gym or court session has none.
            if (measures) b.addAction(R.drawable.ic_n_lap, "Lap", actionIntent(ACTION_LAP, 3))
        }
        coach?.state()?.let { st ->
            val count = st.optInt("count")
            if (count > 0 && !st.optBoolean("finished")) b.setProgress(count, st.optInt("index"), false)
        }
        if (Build.VERSION.SDK_INT >= 36) {
            // Live Updates (Android 16): promoted to the status bar chip and the top of the shade.
            b.addExtras(Bundle().apply {
                putBoolean("android.requestPromotedOngoing", true)
                putString("android.shortCriticalText", if (full) "Full" else if (rest) "Rest" else clock ?: sport)
            })
        }
        return b.build()
    }

    /** "24:13" or "1:02:03". */
    private fun clockText(ms: Long): String {
        val secs = (ms / 1000).coerceAtLeast(0)
        return if (secs >= 3600) {
            "%d:%02d:%02d".format(secs / 3600, secs / 60 % 60, secs % 60)
        } else {
            "%d:%02d".format(secs / 60, secs % 60)
        }
    }

    /**
     * The average, with its label: "Avg pace" "10:03 /mi" on foot, "Avg speed" "17.2 mph" on a
     * ride; a dash until there is enough distance to say.
     */
    private fun averageText(distanceM: Double, movingMs: Long): Pair<String, String> {
        val unitM = if (imperial) 1609.344 else 1000.0
        if (sportCode == 1) {
            val label = "Avg speed"
            if (distanceM < 50.0 || movingMs <= 0) return label to "–"
            val perHour = distanceM / unitM / (movingMs / 3_600_000.0)
            return label to "%.1f %s".format(Locale.US, perHour, if (imperial) "mph" else "km/h")
        }
        val label = "Avg pace"
        if (distanceM < 50.0 || movingMs <= 0) return label to "–"
        val s = ((movingMs / 1000.0) / (distanceM / unitM)).toInt()
        return label to "%d:%02d /%s".format(s / 60, s % 60, if (imperial) "mi" else "km")
    }

    /**
     * Finish from the notification opens Waypoint, which finishes the recording as holding Finish
     * does and shows the Save screen (Android does not let a background service open the app).
     */
    private fun finishIntent(): PendingIntent? {
        val i = packageManager.getLaunchIntentForPackage(packageName) ?: return null
        i.putExtra(EXTRA_LAUNCH, "finish")
            // Only Waypoint's own may finish a recording (LaunchTargets).
            .putExtra(MainActivity.EXTRA_LAUNCH_KEY, LaunchTargets.key(this))
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(this, 4, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    /**
     * Becomes a foreground service at once, as Android asks: with the full card when a recording
     * is running (a button press arrives here too, and must not blank the numbers), else a plain
     * one until it starts. False when Android refuses, which it can do on Android 14 and newer
     * when it restarts the service by itself without the app in front.
     */
    private fun goForeground(indoors: Boolean = indoor): Boolean {
        val n = buildNotification(if (active) read() else null)
        return try {
            when {
                // Android 14 and newer: a workout service needs Physical activity access, which the
                // app asks for before starting indoors (it also counts steps).
                indoors && Build.VERSION.SDK_INT >= 34 ->
                    startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_HEALTH)
                Build.VERSION.SDK_INT >= 29 && !indoors ->
                    startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
                else -> startForeground(NOTIF_ID, n)
            }
            true
        } catch (e: Exception) {
            // ForegroundServiceStartNotAllowedException or a SecurityException (no location access
            // while in the background). The journal stays; the app offers to carry on with it.
            Log.e(TAG, "could not run in the foreground: ${e.javaClass.simpleName}")
            false
        }
    }

    /** The recording's numbers now, or null when none is running. */
    private fun read(): Shown? = try {
        val st = coreCallObject("status", JSONObject().put("now_ms", System.currentTimeMillis()))
        if (!st.optBoolean("running")) {
            null
        } else {
            val s = st.getJSONObject("status")
            val state = s.getString("state")
            if (state == "paused" && pausedAt == 0L) pausedAt = System.currentTimeMillis()
            if (state != "paused") pausedAt = 0L
            Shown(
                state = state,
                distanceM = s.getDouble("distance_m"),
                movingMs = s.getLong("moving_ms"),
                elapsedMs = s.getLong("elapsed_ms"),
                laps = s.optInt("laps", 0) + 1,
                pausedForMs = if (pausedAt == 0L) 0L else System.currentTimeMillis() - pausedAt,
            )
        }
    } catch (e: Exception) {
        Log.e(TAG, "status failed: ${e.message}")
        null
    }

    /** When the rest under way ends (wall clock ms), 0 when not resting; and what comes next. */
    private var restEndsAt = 0L
    private var restNext: String? = null
    private val restOver = Runnable { onRestOver() }

    private fun resting() = restEndsAt > System.currentTimeMillis()

    private fun setRest(endsAt: Long?, next: String?) {
        main.removeCallbacks(restOver)
        val now = System.currentTimeMillis()
        restEndsAt = if (endsAt != null && endsAt > now) endsAt else 0L
        restNext = next
        if (restEndsAt > 0) main.postDelayed(restOver, restEndsAt - now)
        refreshNotification()
    }

    private fun onRestOver() {
        restEndsAt = 0L
        restBuzz()
        val next = restNext?.takeIf { it.isNotBlank() }
        if (cues != null) speaker?.say(if (next != null) "Rest over. $next." else "Rest over.")
        refreshNotification()
    }

    private fun restBuzz() = buzz(longArrayOf(0, 250, 150, 250))

    /** A vibration on the alarm channel, so it comes through with the phone on silent. */
    private fun buzz(pattern: LongArray) {
        try {
            val v: android.os.Vibrator = if (Build.VERSION.SDK_INT >= 31) {
                (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as android.os.VibratorManager).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as android.os.Vibrator
            }
            val effect = android.os.VibrationEffect.createWaveform(pattern, -1)
            // Like an alarm: a rest timer must come through in a gym with the phone on silent.
            if (Build.VERSION.SDK_INT >= 33) {
                v.vibrate(effect, android.os.VibrationAttributes.createForUsage(android.os.VibrationAttributes.USAGE_ALARM))
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(effect, android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_ALARM).build())
            }
        } catch (e: Exception) {
            Log.w(TAG, "vibration failed: ${e.message}")
        }
    }

    /**
     * Whether this recording measures distance: not for a gym or court sport, whose app-given
     * indoor sources are empty (Stage 5, section 3a). Such a recording never shows "0.00 km".
     */
    private fun measuresDistance(): Boolean {
        if (!indoor) return true
        val given = getSharedPreferences(SESSION_PREFS, Context.MODE_PRIVATE).getString(EXTRA_SOURCES, null)
        return given == null || given.isNotBlank()
    }

    /** When a pause by hand began, for "Paused for 0:42". */
    private var pausedAt = 0L

    private fun refreshNotification() {
        try {
            val s = read() ?: return
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_ID, buildNotification(s))
            val title = when (s.state) {
                "paused" -> "Paused"
                "auto_paused" -> "Auto-paused"
                else -> currentSportName()
            }
            val dist = if (imperial) s.distanceM / 1609.344 else s.distanceM / 1000.0
            val base = if (measuresDistance()) {
                "%.2f %s · %s".format(Locale.US, dist, if (imperial) "mi" else "km", averageText(s.distanceM, s.movingMs).second)
            } else {
                workoutLine ?: clockText(s.movingMs)
            }
            WaypointWidgets.setLive(
                this,
                JSONObject().put("sport", sportCode).put("title", title).put("paused", paused)
                    .put("elapsed_ms", s.movingMs).put("line", liveLabel?.let { "$it · $base" } ?: base),
            )
        } catch (e: Exception) {
            Log.e(TAG, "notification update failed: ${e.message}")
        }
    }
}
