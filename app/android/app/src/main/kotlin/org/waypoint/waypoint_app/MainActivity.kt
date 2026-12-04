package org.waypoint.waypoint_app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.view.HapticFeedbackConstants
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.waypoint.core.AccountStore
import org.waypoint.core.CoreException
import org.waypoint.core.DbKey
import org.waypoint.core.HeartRateSensor
import org.waypoint.core.QrScannerEvents
import org.waypoint.core.QrScannerFactory
import org.waypoint.core.RecordingService
import org.waypoint.core.coreCall
import org.waypoint.core.coreCallObject
import java.io.File
import java.util.concurrent.Executors

/**
 * Bridge between the Flutter UI and the native side. The UI never sees the database key:
 * this class adds it to store calls. Core calls run on a worker thread.
 */
class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    /**
     * Calls that wait on the world (a sensor scan, a fresh location fix: 6 to 20 seconds) run
     * here, one at a time, so the recording's numbers, Stop, Finish and Save never queue behind
     * them on [worker] (review 2026-11-17).
     */
    private val waitWorker = Executors.newSingleThreadExecutor()
    private val contentWorker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingNotificationsResult: MethodChannel.Result? = null
    private var pendingStepsResult: MethodChannel.Result? = null
    private var pendingImportResult: MethodChannel.Result? = null
    private var pendingImportKind = "activity"
    private var pendingBluetoothResult: MethodChannel.Result? = null
    private var pendingCameraResult: MethodChannel.Result? = null
    private val scannerEvents = QrScannerEvents()
    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingExportResult: MethodChannel.Result? = null
    private var pendingExportFormat = "fit"
    private var pendingSaveText = ""
    private var pendingPhotoResult: MethodChannel.Result? = null
    private var pendingPhotoKind = ProfilePhotos.Kind.AVATAR
    private var pendingMediaResult: MethodChannel.Result? = null
    private var pendingHealthResult: MethodChannel.Result? = null
    private var pendingHealthWrite = false
    private var pendingArchiveResult: MethodChannel.Result? = null
    private var pendingDeliverResult: MethodChannel.Result? = null
    private var pendingDeliverFile: File? = null

    /** The Strava archive being read, open while its batches come in (read where it is). */
    private var archiveFile: android.os.ParcelFileDescriptor? = null

    companion object {
        private const val CHANNEL = "org.waypoint/native"
        private const val REQ_PERMISSIONS = 1001
        private const val REQ_IMPORT = 1002
        private const val REQ_BLUETOOTH = 1003
        private const val REQ_SAVE_TEXT = 1004
        private const val REQ_CAMERA = 1005
        private const val REQ_PHOTO = 1006
        private const val REQ_MEDIA = 1007
        private const val REQ_STEPS = 1008
        private const val REQ_HEALTH = 1009
        private const val REQ_ARCHIVE = 1010
        private const val REQ_EXPORT_ALL = 1011
        private const val REQ_DELIVER_SAVE = 1012
        private const val REQ_NOTIFICATIONS = 1013
        /** How long something copied for sharing stays on the clipboard (ShareDelivery too). */
        const val CLIP_CLEAR_MS = 60_000L

        /** Where a widget or notification wants the app opened ("record:0", "log", "alerts"...). */
        const val EXTRA_LAUNCH = "org.waypoint.launch"
        /** This install's launch key, which a widget's Start button carries (LaunchTargets). */
        const val EXTRA_LAUNCH_KEY = "org.waypoint.launch_key"
        private val healthRationale = setOf(
            "androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE",
            "android.intent.action.VIEW_PERMISSION_USAGE",
        )

        /** Account steps only the Android layer may call (they handle the raw master key). */
        private val hiddenAccountMethods = setOf("account_master_export", "account_master_import")
    }

    private var pendingLaunch: String? = null
    /** The app has asked where it was opened from, so it hears later taps itself. */
    private var launchTaken = false
    private var phoneChannel: MethodChannel? = null

    private fun launchOf(intent: Intent?): String? =
        if (intent?.action in healthRationale) "health"
        else LaunchTargets.accept(
            intent?.getStringExtra(EXTRA_LAUNCH),
            intent?.getStringExtra(EXTRA_LAUNCH_KEY),
            LaunchTargets.key(this),
        )

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        // Only a new start acts on what its intent asks (LaunchTargets.fresh).
        pendingLaunch =
            if (LaunchTargets.fresh(savedInstanceState != null, intent.flags)) launchOf(intent) else null
        super.onCreate(savedInstanceState)
        // Exported tracks and pictures are temporary copies for sharing: those older than ten
        // minutes go when the app starts, not only at the next export (security check, L9). So
        // does a copy of an imported file left by an app closed in the middle of the import.
        if (savedInstanceState == null) {
            val old = System.currentTimeMillis() - 10 * 60_000L
            for (dir in listOf("exports", "import")) {
                File(cacheDir, dir).listFiles()?.filter { it.lastModified() < old }?.forEach { it.delete() }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val t = launchOf(intent) ?: return
        val ch = phoneChannel
        // While the app is still starting, the tap waits until the app asks for it.
        if (ch == null || !launchTaken) pendingLaunch = t else ch.invokeMethod("launch", t)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Widgets, news notifications and being opened from them.
        // A push wakes the open app at once (an open chat fetches new messages).
        val main = android.os.Handler(mainLooper)
        NewsWorker.onWake = { main.post { phoneChannel?.invokeMethod("news", null) } }
        phoneChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "org.waypoint/phone").also {
            it.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "liveLabel" -> {
                            org.waypoint.core.RecordingService.liveLabel = call.argument<String>("text")
                            result.success(null)
                        }
                        // A strength workout: the rest countdown and the sets line on the card.
                        "workoutRest" -> {
                            org.waypoint.core.RecordingService.rest(
                                call.argument<Number>("ends_ms")?.toLong(),
                                call.argument<String>("next"),
                            )
                            result.success(null)
                        }
                        "workoutLine" -> {
                            org.waypoint.core.RecordingService.workoutLine = call.argument<String>("text")
                            result.success(null)
                        }
                        // Following a route: how far is left, for the recording card.
                        "routeLeft" -> {
                            org.waypoint.core.RecordingService.routeLeft = call.argument<String>("text")
                            result.success(null)
                        }
                        // Off route or back on it, said by voice cues when they are on.
                        "routeCue" -> {
                            org.waypoint.core.RecordingService.routeCue(call.argument<Boolean>("off") == true)
                            result.success(null)
                        }
                        // A turn coming up on a followed route: a buzz, and said when voice cues are on.
                        "routeTurn" -> {
                            val text = call.argument<String>("text")?.take(80)
                            if (text != null) {
                                org.waypoint.core.RecordingService.routeTurn(text, call.argument<Boolean>("now") == true)
                            }
                            result.success(null)
                        }
                        // Settings, Voice cues: the voice the phone will use, and a sample.
                        "voiceInfo" -> {
                            voiceSample(null, 1f) { result.success(it) }
                        }
                        "voiceSample" -> {
                            val rate = org.waypoint.core.Speaker.RATES[(call.argument<Int>("rate") ?: 1).coerceIn(0, 2)]
                            voiceSample(call.argument<String>("text"), rate) { result.success(it) }
                        }
                        "widgetsSave" -> {
                            WaypointWidgets.save(this, call.argument<String>("json") ?: "{}")
                            result.success(null)
                        }
                        "news" -> {
                            val on = call.argument<Boolean>("on") == true
                            val server = call.argument<String>("server") ?: ""
                            val p = getSharedPreferences(NewsWorker.PREFS, MODE_PRIVATE).edit()
                            if (on && server.startsWith("https://")) p.putString(NewsWorker.SERVER, server) else p.remove(NewsWorker.SERVER)
                            p.apply()
                            NewsWorker.schedule(this, on && server.startsWith("https://"))
                            WaypointPush.set(this, on && server.startsWith("https://"))
                            if (call.argument<Boolean>("forget") == true) NewsWorker.forget(this)
                            // One check now as well, so news from before this start is caught up.
                            if (on && server.startsWith("https://")) NewsWorker.now(this)
                            result.success(null)
                        }
                        "pushApp" -> result.success(WaypointPush.app(this)?.let { app ->
                            try {
                                packageManager.getApplicationLabel(packageManager.getApplicationInfo(app, 0)).toString()
                            } catch (e: Exception) {
                                app
                            }
                        } ?: if (WaypointPush.viaGoogle(this)) "Google’s push service" else null)
                        "chatOpen" -> {
                            NewsWorker.openChat = call.argument<String>("id")
                            result.success(null)
                        }
                        "launchTake" -> {
                            launchTaken = true
                            result.success(pendingLaunch)
                            pendingLaunch = null
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("phone", e.message ?: "failed", null)
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result -> handle(call, result) }
        // The camera view for reading pairing codes, and the codes it reads.
        flutterEngine.platformViewsController.registry
            .registerViewFactory("org.waypoint/scanner", QrScannerFactory(this, scannerEvents))
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "org.waypoint/scanner_events")
            .setStreamHandler(scannerEvents)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "permissions" -> result.success(permissionState())
            // Health Connect (HealthConnectBridge.kt).
            "hcStatus" -> result.success(HealthConnectBridge.status(this))
            "hcIcon" -> runOnWorker(result) {
                HealthConnectBridge.icon(this, (resources.displayMetrics.density * 40).toInt().coerceIn(48, 192))
            }
            "hcGranted" -> runOnWorker(result) { HealthConnectBridge.granted(this) }
            // The automatic check for explicit photos, on this phone (ContentCheck.kt), on a
            // thread of its own so a Feed of photos never holds up syncing or saving.
            "contentCheck" -> {
                val path = call.argument<String>("path") ?: ""
                onContentWorker(result) { ContentCheck.check(this, path) }
            }
            "contentViolence" -> {
                val path = call.argument<String>("path") ?: ""
                onContentWorker(result) { ContentCheck.violence(this, path) }
            }
            "contentVideo" -> {
                val path = call.argument<String>("path") ?: ""
                val frames = call.argument<Int>("frames") ?: 4
                val nudity = call.argument<Boolean>("nudity") ?: true
                val violence = call.argument<Boolean>("violence") ?: false
                onContentWorker(result) { ContentCheck.video(this, path, frames, nudity, violence) }
            }
            "hcRoutesPossible" -> runOnWorker(result) { HealthConnectBridge.routesPossible(this) }
            "hcRequest" -> {
                if (pendingHealthResult != null) {
                    result.error("busy", "already asking", null)
                } else {
                    pendingHealthResult = result
                    // Reading, or (write: true) writing finished workouts, with the route if asked.
                    val write = call.argument<Boolean>("write") ?: false
                    pendingHealthWrite = write
                    val intent = if (write) {
                        HealthWriteBack.requestIntent(this, call.argument<Boolean>("route") ?: false)
                    } else {
                        HealthConnectBridge.requestIntent(this)
                    }
                    try {
                        launchHealthRequest(intent)
                    } catch (e: Exception) {
                        pendingHealthResult = null
                        android.util.Log.w("WaypointHealth", "permission screen: ${e.javaClass.simpleName}")
                        result.error("no_screen", "Health Connect could not show its question.", null)
                    }
                }
            }
            "hcWriteSettings" -> runOnWorker(result) { HealthWriteBack.settings(this).toString() }
            "hcWriteSet" -> {
                HealthWriteBack.set(this, call.argument<Boolean>("on") ?: false, call.argument<Boolean>("route") ?: false)
                result.success(null)
            }
            "hcInstall" -> result.success(
                listOf(HealthConnectBridge.installIntent(), HealthConnectBridge.installWebIntent()).any { i ->
                    try {
                        startActivity(i)
                        true
                    } catch (e: android.content.ActivityNotFoundException) {
                        false
                    }
                },
            )
            // Health Connect's own page for Waypoint's permissions.
            "hcManage" -> result.success(HealthConnectBridge.openManage(this))
            "hcSessions" -> {
                val since = (call.argument<Number>("since_ms") ?: 0).toLong()
                runOnWorker(result) { HealthConnectBridge.sessions(this, since).toString() }
            }
            "storeSourceIds" -> runOnWorker(result) { coreCallObject("store_source_ids", storeArgs()).toString() }
            // The Strava archive (ffi/src/archive.rs): chosen once, then read in batches.
            "archivePick" -> {
                if (pendingArchiveResult != null) {
                    result.error("busy", "already choosing", null)
                } else {
                    pendingArchiveResult = result
                    startActivityForResult(
                        Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType("*/*")
                            .putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream"),
                            ),
                        REQ_ARCHIVE,
                    )
                }
            }
            "archiveScan" -> {
                val path = call.argument<String>("path") ?: ""
                runOnWorker(result) { coreCallObject("archive_scan", JSONObject().put("path", path)).toString() }
            }
            "archiveImport" -> {
                val path = call.argument<String>("path") ?: ""
                val from = call.argument<Int>("from") ?: 0
                val count = call.argument<Int>("count") ?: 25
                runOnWorker(result) {
                    coreCallObject(
                        "archive_import",
                        storeArgs().put("path", path).put("from", from).put("count", count),
                    ).toString()
                }
            }
            "archiveClose" -> {
                try {
                    archiveFile?.close()
                } catch (e: java.io.IOException) {
                    // Already closed.
                }
                archiveFile = null
                result.success(null)
            }
            "hcImport" -> {
                val id = call.argument<String>("id") ?: ""
                runOnWorker(result) { HealthConnectBridge.import(this, id, storeArgs()).toString() }
            }
            "requestPermissions" -> requestPermissions(result)
            "requestNotifications" -> requestNotifications(result)
            // Android's notification settings for Waypoint, where a blocked app is allowed again.
            "openNotificationSettings" -> {
                val i = android.content.Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(i)
                result.success(null)
            }
            "hrRequestPermission" -> requestHrPermission(result)
            // Routing can take seconds: on its own thread, so recording checks never wait for it.
            "route" -> {
                val pts = (call.argument<List<List<Double>>>("points") ?: emptyList()).map { it[0] to it[1] }
                val sport = call.argument<Int>("sport") ?: 0
                Thread {
                    val r = try {
                        org.waypoint.core.WaypointRouting.route(this, pts, sport).toString()
                    } catch (e: Exception) {
                        org.json.JSONObject().put("error", e.message ?: "Routing failed.").toString()
                    }
                    mainHandler.post { result.success(r) }
                }.start()
            }
            "loop" -> {
                val lat = call.argument<Double>("lat") ?: 0.0
                val lon = call.argument<Double>("lon") ?: 0.0
                val length = call.argument<Int>("length") ?: 5000
                val sport = call.argument<Int>("sport") ?: 0
                val dir = call.argument<Int>("direction")
                Thread {
                    val r = try {
                        org.waypoint.core.WaypointRouting.loop(this, lat, lon, length, sport, dir).toString()
                    } catch (e: Exception) {
                        org.json.JSONObject().put("error", e.message ?: "Routing failed.").toString()
                    }
                    mainHandler.post { result.success(r) }
                }.start()
            }
            // Passkeys (ADR 0012): the answer, or an error with a short code (WaypointPasskeys).
            "passkeySupported" -> result.success(org.waypoint.core.WaypointPasskeys.supported())
            "passkeyCreate", "passkeyGet" -> {
                val json = call.argument<String>("request") ?: "{}"
                val done = { answer: String?, error: String? ->
                    mainHandler.post {
                        if (answer != null) result.success(answer) else result.error("passkey", error ?: "failed", null)
                    }
                    Unit
                }
                if (call.method == "passkeyCreate") {
                    org.waypoint.core.WaypointPasskeys.create(this, json, done)
                } else {
                    org.waypoint.core.WaypointPasskeys.get(this, json, done)
                }
            }
            "stepsRequestPermission" -> requestStepsPermission(result)
            "indoorRequestPermission" -> requestIndoorPermission(result)
            "cameraPermission" -> result.success(hasCamera())
            "requestCameraPermission" -> requestCameraPermission(result)
            "importFile" -> startImport(result, "activity")
            "importMap" -> startImport(result, "map")
            "importRoute" -> startImport(result, "route")
            "exportAll" -> startExportAll(result, call.argument<String>("format") ?: "fit")
            "saveText" -> startSaveText(
                result,
                call.argument<String>("name") ?: "waypoint.txt",
                call.argument<String>("text") ?: "",
            )
            "copySensitive" -> {
                copySensitive(call.argument<String>("text") ?: "")
                result.success(null)
            }
            // Keeps a secret (recovery key, pairing code) off screenshots, screen recordings and
            // the recent-apps preview while it is shown.
            "secureScreen" -> {
                val flag = android.view.WindowManager.LayoutParams.FLAG_SECURE
                if (call.argument<Boolean>("on") == true) window.addFlags(flag) else window.clearFlags(flag)
                result.success(null)
            }
            "profilePhotoPick" -> startPhotoPick(result, call.argument<String>("kind"))
            "mediaPick" -> startMediaPick(
                result,
                call.argument<Int>("max") ?: 1,
                call.argument<Boolean>("photosOnly") ?: false,
            )
            "mediaVideoPrepare" -> PostMedia.prepareVideo(
                this,
                Uri.parse(call.argument<String>("uri") ?: ""),
                (call.argument<Number>("startMs") ?: 0).toLong(),
                (call.argument<Number>("endMs") ?: PostMedia.MAX_VIDEO_MS).toLong(),
                { result.success(it) },
                { result.error("core", it, null) },
            )
            "haptic" -> result.success(playHaptic(call.argument<String>("kind") ?: ""))
            "openGeo" -> {
                val lat = call.argument<Double>("lat") ?: 0.0
                val lon = call.argument<Double>("lon") ?: 0.0
                val label = Uri.encode(call.argument<String>("label") ?: "")
                val i = Intent(Intent.ACTION_VIEW, Uri.parse("geo:$lat,$lon?q=$lat,$lon($label)"))
                result.success(
                    try {
                        startActivity(i)
                        true
                    } catch (e: android.content.ActivityNotFoundException) {
                        false
                    },
                )
            }
            // Share sheet: hands a prepared file (see "prepareActivityFile") to the person.
            "deliver" -> deliver(result, call.argument<String>("name"), call.argument<String>("action"))
            "freshLocation", "hrScan", "sensorsScan" -> runOnWorker(result, waitWorker) { dispatch(call) }
            else -> runOnWorker(result) { dispatch(call) }
        }
    }

    /**
     * Plays one of the app's haptics through the system, which also honours the phone's own
     * touch-feedback setting. Newer, more precise constants are used where the phone has them.
     * Returns false for an unknown kind.
     */
    private fun playHaptic(kind: String): Boolean {
        val api = Build.VERSION.SDK_INT
        val constant = when (kind) {
            "tap" -> HapticFeedbackConstants.CONTEXT_CLICK
            "confirm", "success" ->
                if (api >= 30) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.VIRTUAL_KEY
            "select" ->
                if (api >= 34) HapticFeedbackConstants.SEGMENT_TICK else HapticFeedbackConstants.CLOCK_TICK
            "toggleOn" ->
                if (api >= 34) HapticFeedbackConstants.TOGGLE_ON else HapticFeedbackConstants.CLOCK_TICK
            "toggleOff" ->
                if (api >= 34) HapticFeedbackConstants.TOGGLE_OFF else HapticFeedbackConstants.CLOCK_TICK
            "longPress", "heavy" -> HapticFeedbackConstants.LONG_PRESS
            "reject" ->
                if (api >= 30) HapticFeedbackConstants.REJECT else HapticFeedbackConstants.LONG_PRESS
            "threshold" ->
                if (api >= 34) HapticFeedbackConstants.GESTURE_THRESHOLD_ACTIVATE
                else HapticFeedbackConstants.CLOCK_TICK
            else -> return false
        }
        return window.decorView.performHapticFeedback(constant)
    }

    /** Runs [block] off the main thread and returns its value, or an error, to Flutter. */
    private fun runOnWorker(
        result: MethodChannel.Result,
        on: java.util.concurrent.Executor = worker,
        block: () -> Any?,
    ) {
        on.execute {
            try {
                val v = block()
                mainHandler.post { result.success(v) }
            } catch (e: CoreException) {
                mainHandler.post { result.error("core", e.message, null) }
            } catch (e: Exception) {
                mainHandler.post { result.error("native", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    /**
     * Runs the photo check on its own thread (ContentCheck.kt), so a Feed of photos never holds
     * up syncing or saving. Nothing it throws, not even running out of memory, ends the thread:
     * a model that cannot load answers "content-model" (the check cannot run on this phone); any
     * other failure "content" (counted as a picture that could not be checked).
     */
    private fun onContentWorker(result: MethodChannel.Result, block: () -> Any?) {
        contentWorker.execute {
            try {
                val v = block()
                mainHandler.post { result.success(v) }
            } catch (e: ContentCheck.ModelUnavailable) {
                mainHandler.post { result.error("content-model", e.message, null) }
            } catch (t: Throwable) {
                mainHandler.post { result.error("content", t.message ?: t.javaClass.simpleName, null) }
            }
        }
    }

    private fun dispatch(call: MethodCall): Any? {
        val now = System.currentTimeMillis()
        val journal = RecordingService.journalFile(this)
        return when (call.method) {
            "start" -> {
                val i = Intent(this, RecordingService::class.java)
                    .setAction(RecordingService.ACTION_START)
                    .putExtra(RecordingService.EXTRA_SPORT, call.argument<Int>("sport") ?: 0)
                    .putExtra(RecordingService.EXTRA_AUTO_PAUSE, call.argument<Boolean>("autoPause") ?: true)
                    .putExtra(RecordingService.EXTRA_CUES, call.argument<Boolean>("cues") ?: false)
                    .putExtra(RecordingService.EXTRA_VOICE, call.argument<String>("voice") ?: "")
                    .putExtra(RecordingService.EXTRA_IMPERIAL, call.argument<Boolean>("imperial") ?: false)
                    .putExtra(RecordingService.EXTRA_INDOOR, call.argument<Boolean>("indoor") ?: false)
                    .putExtra(RecordingService.EXTRA_SPORT_NAME, call.argument<String>("sportName"))
                    .putExtra(RecordingService.EXTRA_SOURCES, call.argument<String>("sources") ?: "")
                call.argument<String>("intervals")?.takeIf { it.isNotEmpty() }?.let {
                    i.putExtra(RecordingService.EXTRA_INTERVALS, it)
                }
                ContextCompat.startForegroundService(this, i)
                null
            }
            "stop" -> {
                RecordingService.markSaving() // cleared by the service when the save is done
                send(RecordingService.ACTION_STOP)
            }
            "finish" -> send(RecordingService.ACTION_FINISH)
            "analyzePending" -> {
                if (journal.exists() && !RecordingService.isSaving()) {
                    try {
                        coreCallObject("analyze_journal", JSONObject().put("path", journal.absolutePath)).toString()
                    } catch (e: CoreException) {
                        null
                    }
                } else null
            }
            "saving" -> RecordingService.isSaving()
            "mapsDir" -> mapsDir().absolutePath
            "routingDir" -> org.waypoint.core.WaypointRouting.dataDir(this).absolutePath
            "recover" -> send(RecordingService.ACTION_RECOVER)
            "pause" -> {
                val i = Intent(this, RecordingService::class.java)
                    .setAction(RecordingService.ACTION_PAUSE)
                    .putExtra(RecordingService.EXTRA_PAUSED, call.argument<Boolean>("paused") ?: true)
                ContextCompat.startForegroundService(this, i)
                null
            }
            "lap" -> send(RecordingService.ACTION_LAP)
            "status" -> {
                val st = coreCallObject("status", JSONObject().put("now_ms", now))
                // A running interval workout, from the recording service, goes with the numbers.
                RecordingService.intervalState?.let { iv ->
                    st.optJSONObject("status")?.put("interval", JSONObject(iv))
                }
                // Storage full: new points are not being written, and the screen says so.
                if (RecordingService.storageFull) st.optJSONObject("status")?.put("storage_full", true)
                st.toString()
            }
            "pending" -> {
                val running = coreCallObject("status", JSONObject().put("now_ms", now))
                    .optBoolean("running")
                if (!running && journal.exists() && !RecordingService.isSaving()) {
                    try {
                        coreCallObject("journal_info", JSONObject().put("path", journal.absolutePath))
                            // So carrying it on asks for the access this recording needs.
                            .put("indoor", RecordingService.sessionIndoor(this))
                            .toString()
                    } catch (e: CoreException) {
                        null // unreadable journal: nothing to offer
                    }
                } else null
            }
            "discardPending" -> {
                journal.delete()
                null
            }
            "savePending" -> {
                val info = coreCallObject("journal_info", JSONObject().put("path", journal.absolutePath))
                val name = call.argument<String>("name")
                    ?: "${RecordingService.sportName(info.getInt("sport"))} (recovered)"
                val saved = coreCallObject(
                    "store_save_journal",
                    storeArgs().put("journal", journal.absolutePath).put("name", name),
                )
                journal.delete()
                HealthWriteBack.afterSave(this, saved.getString("id"), storeArgs())
                saved.toString()
            }
            "store" -> {
                val method = call.argument<String>("method") ?: throw CoreException("missing method")
                val allowed = listOf("store_", "route_", "manual_", "activity_", "log_", "sync_", "workout_", "exercise_", "strength_", "places_")
                if (allowed.none { method.startsWith(it) }) throw CoreException("not a store method")
                val args = JSONObject(call.argument<String>("args") ?: "{}")
                // Merge the database location and key; the UI never sees them.
                val merged = storeArgs()
                for (k in args.keys()) merged.put(k, args.get(k))
                coreCall(method, merged).toString()
            }
            "lastLocation" -> lastLocation()
            "freshLocation" -> freshLocation()
            "networkUnmetered" -> isUnmetered()
            "hrPermission" -> HeartRateSensor.hasPermission(this)
            "stepsPermission" -> org.waypoint.core.StepCadence.permitted(this) &&
                org.waypoint.core.StepCadence.available(this)
            "indoorPermission" -> indoorPermitted()
            "hrScan" -> HeartRateSensor.scan(this, 6000).toString()
            "hrConnect" -> {
                HeartRateSensor.connect(
                    this,
                    call.argument<String>("address") ?: throw CoreException("missing address"),
                    call.argument<String>("name"),
                )
                null
            }
            "hrDisconnect" -> {
                HeartRateSensor.disconnect()
                null
            }
            "hrForget" -> {
                HeartRateSensor.forget(this)
                null
            }
            "hrStatus" -> HeartRateSensor.status(this).toString()
            "hrSaved" -> HeartRateSensor.saved(this)?.toString()
            // Every Bluetooth sensor kind (SensorHub).
            "sensorsScan" -> org.waypoint.core.SensorHub.scan(this, 8000).toString()
            "sensorsConnect" -> {
                org.waypoint.core.SensorHub.connect(
                    this,
                    call.argument<String>("address") ?: throw CoreException("missing address"),
                    call.argument<String>("name"),
                    call.argument<List<String>>("kinds") ?: emptyList(),
                )
                null
            }
            "sensorsStatus" -> org.waypoint.core.SensorHub.status(this).toString()
            // An indoor activity's distance was set to what the treadmill said: learn the step length.
            "indoorLearn" -> org.waypoint.core.IndoorStride.learn(
                this,
                (call.argument<Number>("startMs") ?: throw CoreException("missing startMs")).toLong(),
                (call.argument<Number>("factor") ?: throw CoreException("missing factor")).toDouble(),
            )
            // You, Your data, Delete data on this phone: everything, as Settings, Clear storage
            // does (files, databases, settings, keys). Android closes the app when it is done.
            "erasePhone" -> {
                val am = getSystemService(android.content.Context.ACTIVITY_SERVICE) as android.app.ActivityManager
                if (!am.clearApplicationUserData()) throw CoreException("This phone would not clear Waypoint's data")
                null
            }
            // When Waypoint was first installed here: with no saved settings, an old install means
            // its data was cleared, and the app says so (erase_phone.dart).
            "installedAt" -> packageManager.getPackageInfo(packageName, 0).firstInstallTime
            // Settings, Appearance, App icon in your colour: the accent's name, or null for black on white.
            "setAppIcon" -> {
                AppIcon.set(this, call.argument<String>("accent"))
                null
            }
            "sensorsForget" -> {
                org.waypoint.core.SensorHub.forget(this, call.argument<String>("address") ?: throw CoreException("missing address"))
                null
            }
            "prepareRouteFile" -> prepareRouteFile(call.argument<String>("id") ?: throw CoreException("missing id"))
            // True when Android may stop Waypoint in the background to save battery.
            "batteryRestricted" -> {
                val pm = getSystemService(POWER_SERVICE) as android.os.PowerManager
                pm.isIgnoringBatteryOptimizations(packageName).not()
            }
            // Asks Android to let Waypoint keep recording in the background (a system prompt).
            "requestBatteryExemption" -> {
                try {
                    startActivity(
                        Intent(android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                            .setData(Uri.parse("package:$packageName")),
                    )
                } catch (e: android.content.ActivityNotFoundException) {
                    // Some phones hide the direct prompt; open the battery list instead.
                    startActivity(Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                }
                null
            }
            "battery" -> {
                val bm = getSystemService(BATTERY_SERVICE) as android.os.BatteryManager
                val pct = bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)
                if (pct in 0..100) pct else null
            }
            "keepAwake" -> {
                val on = call.argument<Boolean>("on") ?: false
                runOnUiThread {
                    if (on) {
                        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                }
                null
            }
            // Account steps run in the Rust core; only these names may be called this way.
            "account" -> {
                val method = call.argument<String>("method") ?: throw CoreException("missing method")
                if (!method.startsWith("account_") || method in hiddenAccountMethods) {
                    throw CoreException("not an account method")
                }
                val args = JSONObject(call.argument<String>("args") ?: "{}")
                val reply = coreCall(method, args).toString()
                // Once the master key is open, keep it in the Keystore so syncing survives a
                // restart. It goes from the core to the Keystore here and never reaches the UI.
                if (method == "account_unlock" || method == "account_recover_finish" || method == "account_pair_finish" || method == "account_passkey_unlock") {
                    AccountStore.saveMaster(this, coreCallObject("account_master_export").getString("hex"))
                }
                if (method == "account_forget") AccountStore.clear(this)
                reply
            }
            "accountRestoreKey" -> {
                val hex = AccountStore.loadMaster(this)
                if (hex == null) {
                    false
                } else {
                    coreCall("account_master_import", JSONObject().put("hex", hex))
                    true
                }
            }
            // The model, never the name the owner gave the device: that often holds a person's
            // name, and the server would then hold it in plain text.
            "deviceName" -> "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
            // Record's GPS tile: whether location is on, and how good the last fix is. Asking keeps
            // a light GPS listener running for 30 s, so the answer is fresh while Record is open.
            "gpsState" -> gpsState().toString()
            "profilePhotoCrop" -> ProfilePhotos.crop(
                call.argument<ByteArray>("bytes") ?: throw CoreException("missing picture"),
                ProfilePhotos.Kind.parse(call.argument<String>("kind")),
                call.argument<Double>("x") ?: 0.0,
                call.argument<Double>("y") ?: 0.0,
                call.argument<Double>("w") ?: 1.0,
                call.argument<Double>("h") ?: 1.0,
                call.argument<Int>("turns") ?: 0,
            )
            "profilePhotoLoad" -> ProfilePhotos.load(
                this,
                call.argument<String>("owner") ?: "",
                ProfilePhotos.Kind.parse(call.argument<String>("kind")),
            )
            "profilePhotoStore" -> {
                ProfilePhotos.store(
                    this,
                    call.argument<String>("owner") ?: "",
                    ProfilePhotos.Kind.parse(call.argument<String>("kind")),
                    call.argument<ByteArray>("bytes") ?: throw CoreException("missing picture"),
                )
                null
            }
            "profilePhotoRemove" -> {
                ProfilePhotos.remove(
                    this,
                    call.argument<String>("owner") ?: "",
                    ProfilePhotos.Kind.parse(call.argument<String>("kind")),
                )
                null
            }
            "mediaFrames" -> PostMedia.frames(
                this,
                Uri.parse(call.argument<String>("uri") ?: ""),
                (call.argument<Number>("startMs") ?: 0).toLong(),
                (call.argument<Number>("endMs") ?: 0).toLong(),
                call.argument<Int>("count") ?: 8,
                call.argument<Int>("height") ?: 96,
            )
            "mediaFromImage" -> PostMedia.fromImage(this, call.argument<ByteArray>("bytes") ?: throw CoreException("missing picture"))
            "mediaDirs" -> mapOf(
                "out" to PostMedia.dir(this).absolutePath,
                "cache" to java.io.File(cacheDir, "post-media").also { it.mkdirs() }.absolutePath,
            )
            "mediaClean" -> {
                PostMedia.clean(this, (call.argument<List<String>>("keep") ?: emptyList()).toSet(), (call.argument<Number>("olderThanMs") ?: 0).toLong())
                null
            }
            "accountLoad" -> AccountStore.load(this)
            "accountSave" -> {
                AccountStore.save(this, call.argument<String>("json") ?: throw CoreException("missing json"))
                null
            }
            "accountClear" -> {
                AccountStore.clear(this)
                null
            }
            "prefsGet" -> {
                val p = getSharedPreferences("waypoint_settings", MODE_PRIVATE)
                val o = JSONObject()
                p.all.forEach { (k, v) -> o.put(k, v.toString()) }
                o.toString()
            }
            "prefsSet" -> {
                getSharedPreferences("waypoint_settings", MODE_PRIVATE).edit()
                    .putString(call.argument<String>("key") ?: throw CoreException("missing key"), call.argument<String>("value") ?: "")
                    .apply()
                null
            }
            "preparePicture" -> preparePicture(
                call.argument<ByteArray>("png") ?: throw CoreException("missing image"),
                call.argument<String>("name") ?: "waypoint",
            )
            "prepareActivityFile" -> prepareActivityFile(
                call.argument<String>("id") ?: throw CoreException("missing id"),
                call.argument<String>("format") ?: "gpx",
            )
            else -> throw CoreException("unknown native method '${call.method}'")
        }
    }

    private fun send(action: String): Any? {
        ContextCompat.startForegroundService(this, Intent(this, RecordingService::class.java).setAction(action))
        return null
    }

    private fun storeArgs(): JSONObject =
        JSONObject().put("db", RecordingService.dbFile(this).absolutePath).put("key_hex", DbKey.hex(this))

    // ---- sharing ----

    /** A fresh, empty exports folder: earlier temporary copies are deleted. */
    private fun freshExportsDir(): File {
        val dir = File(cacheDir, "exports").also { it.mkdirs() }
        dir.listFiles()?.forEach { it.delete() } // exports are temporary copies
        return dir
    }

    /** Writes an activity as a GPX, TCX or FIT file in the exports folder; returns its name. */
    private fun prepareActivityFile(id: String, format: String): Map<String, Any?> {
        if (format !in setOf("gpx", "tcx", "fit")) throw CoreException("unknown format")
        val dir = freshExportsDir()
        val summary = coreCallObject("store_get", storeArgs().put("id", id))
        val safe = ShareFiles.cleanName(summary.getString("name"), "activity")
        val out = File(dir, "$safe.$format")
        coreCall("store_export", storeArgs().put("id", id).put("format", format).put("out", out.absolutePath).put("share", true))
        return mapOf("name" to out.name)
    }

    /** Writes a saved route as a GPX file in the exports folder; returns its name. */
    private fun prepareRouteFile(id: String): Map<String, Any?> {
        val dir = freshExportsDir()
        val route = coreCallObject("route_get", storeArgs().put("id", id))
        val safe = ShareFiles.cleanName(route.getJSONObject("summary").getString("name"), "route")
        val out = File(dir, "$safe.gpx")
        coreCall("route_export", storeArgs().put("id", id).put("out", out.absolutePath))
        return mapOf("name" to out.name)
    }

    /** Writes a picture made by the app (PNG bytes) in the exports folder; returns its name. */
    private fun preparePicture(png: ByteArray, name: String): Map<String, Any?> {
        val dir = freshExportsDir()
        val out = File(dir, ShareFiles.cleanName(name, "waypoint") + ".png")
        out.writeBytes(png)
        return mapOf("name" to out.name)
    }

    /**
     * Hands a prepared file to the person. [action] is share, open, copy, save or photos. Replies
     * with "started" (share, open), "picture", "text" or "file" (copy), "saved" or "photos", or
     * "cancelled" when the person closed the save picker.
     */
    private fun deliver(result: MethodChannel.Result, name: String?, action: String?) {
        val d = ShareDelivery(this)
        val file = d.resolve(name)
        if (file == null) {
            result.error("core", "That file is no longer available. Try again.", null)
            return
        }
        try {
            when (action) {
                "share" -> {
                    d.share(file)
                    result.success("started")
                }
                "open" -> {
                    d.open(file)
                    result.success("started")
                }
                "copy" -> runOnWorker(result) { d.copy(file) }
                "save" -> startDeliverSave(result, d, file)
                "photos" -> {
                    if (!ShareFiles.isPicture(ShareFiles.extensionOf(file.name))) {
                        result.error("core", "Only pictures can be saved to Photos.", null)
                    } else if (d.photosSupported()) {
                        runOnWorker(result) {
                            d.saveToPhotos(file)
                            "photos"
                        }
                    } else {
                        // Before Android 10 a Photos save needs a storage permission: the
                        // "save as" picker does the same job without one.
                        startDeliverSave(result, d, file)
                    }
                }
                else -> result.error("core", "unknown action", null)
            }
        } catch (e: CoreException) {
            result.error("core", e.message, null)
        } catch (e: Exception) {
            result.error("native", e.message ?: "Something went wrong.", null)
        }
    }

    private fun startDeliverSave(result: MethodChannel.Result, d: ShareDelivery, file: File) {
        if (pendingDeliverResult != null) {
            result.error("busy", "A file is already being saved", null)
            return
        }
        pendingDeliverResult = result
        pendingDeliverFile = file
        startActivityForResult(d.saveIntent(file), REQ_DELIVER_SAVE)
    }

    /**
     * The phone's last known position, if any app has recently found one. Does not turn the GPS
     * on and never sends anything anywhere. Returns JSON {"lat","lon","age_s"} or null.
     */
    /** True on Wi-Fi or any connection that is not metered, so big downloads cost nothing. */
    private fun isUnmetered(): Boolean {
        val cm = getSystemService(android.net.ConnectivityManager::class.java) ?: return false
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        return caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED) &&
            caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    /** A new position fix, or null when none arrives within 20 seconds. Runs on [waitWorker]. */
    private fun freshLocation(): String? {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) !=
            PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw CoreException("Location access is off for Waypoint")
        }
        if (Build.VERSION.SDK_INT < 30) return lastLocation()
        val lm = getSystemService(LOCATION_SERVICE) as android.location.LocationManager
        val enabled = lm.getProviders(true)
        val provider = when {
            android.location.LocationManager.NETWORK_PROVIDER in enabled -> android.location.LocationManager.NETWORK_PROVIDER
            android.location.LocationManager.GPS_PROVIDER in enabled -> android.location.LocationManager.GPS_PROVIDER
            else -> return lastLocation()
        }
        val done = java.util.concurrent.CountDownLatch(1)
        var got: android.location.Location? = null
        val cancel = android.os.CancellationSignal()
        @Suppress("MissingPermission")
        lm.getCurrentLocation(provider, cancel, mainExecutor) { l ->
            got = l
            done.countDown()
        }
        if (!done.await(20, java.util.concurrent.TimeUnit.SECONDS)) cancel.cancel()
        val l = got ?: return lastLocation()
        return JSONObject()
            .put("lat", l.latitude)
            .put("lon", l.longitude)
            .put("age_s", 0)
            .toString()
    }

    private fun lastLocation(): String? {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw CoreException("Location access is off for Waypoint")
        }
        val lm = getSystemService(LOCATION_SERVICE) as android.location.LocationManager
        var best: android.location.Location? = null
        for (p in lm.getProviders(true)) {
            @Suppress("MissingPermission")
            val l = try { lm.getLastKnownLocation(p) } catch (_: SecurityException) { null } ?: continue
            if (best == null || l.time > best.time) best = l
        }
        val l = best ?: return null
        return JSONObject()
            .put("lat", l.latitude)
            .put("lon", l.longitude)
            .put("age_s", (System.currentTimeMillis() - l.time) / 1000)
            .toString()
    }

    // ---- import ----

    private fun startImport(result: MethodChannel.Result, kind: String) {
        if (pendingImportResult != null) {
            result.error("busy", "An import is already in progress", null)
            return
        }
        pendingImportResult = result
        pendingImportKind = kind
        val i = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
        startActivityForResult(i, REQ_IMPORT)
    }

    /**
     * Copies [text] marked as sensitive (Android 13 and newer hide it from the clipboard preview)
     * and clears it after a minute ([clearCopyLater]).
     */
    private fun copySensitive(text: String) {
        val cm = getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager
        val clip = android.content.ClipData.newPlainText("Waypoint", text)
        clip.description.extras = android.os.PersistableBundle().apply {
            putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
        cm.setPrimaryClip(clip)
        clearCopyLater(cm, text)
    }

    /** Export all: the system "save as" picker for one .zip, written once a place is chosen. */
    private fun startExportAll(result: MethodChannel.Result, format: String) {
        if (pendingExportResult != null) {
            result.error("busy", "An export is already running", null)
            return
        }
        if (format !in setOf("fit", "gpx", "tcx")) {
            result.error("core", "unknown format", null)
            return
        }
        pendingExportResult = result
        pendingExportFormat = format
        val day = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).format(java.util.Date())
        val i = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/zip")
            .putExtra(Intent.EXTRA_TITLE, "Waypoint activities $day.zip")
        startActivityForResult(i, REQ_EXPORT_ALL)
    }

    /**
     * Writes every activity into one .zip at [uri]: a file per activity with a track (FIT, GPX or
     * TCX), named by date and name, and activities.csv with every activity, typed-in ones too.
     * Each file goes through a temporary copy that is deleted at once. Returns how many
     * activities went in.
     */
    private fun writeExportZip(uri: Uri, format: String): Int {
        val list = coreCall("store_list", storeArgs()) as org.json.JSONArray
        val tmp = File(cacheDir, "exports").also { it.mkdirs() }
        tmp.listFiles()?.forEach { it.delete() }
        val stamp = java.text.SimpleDateFormat("yyyy-MM-dd HHmm", java.util.Locale.US)
        val used = HashSet<String>()
        val csv = StringBuilder("date,name,sport,distance_m,moving_s,elapsed_s,climb_m,avg_hr,typed_in,file,notes\n")
        // A spreadsheet must never run a cell as a formula: text starting =, +, -, @ or a tab
        // gets a leading apostrophe, and every text cell is quoted.
        fun cell(s: String): String {
            val t = if (s.isNotEmpty() && s[0] in "=+-@\t\r") "'$s" else s
            return "\"" + t.replace("\"", "\"\"") + "\""
        }
        var count = 0
        val out = contentResolver.openOutputStream(uri) ?: throw CoreException("could not write the chosen file")
        java.util.zip.ZipOutputStream(java.io.BufferedOutputStream(out)).use { zip ->
            for (k in 0 until list.length()) {
                val o = list.getJSONObject(k)
                val id = o.getString("id")
                val s = o.getJSONObject("summary")
                val name = s.optString("name")
                val start = s.optLong("start_ms")
                val manual = s.optBoolean("manual")
                val when_ = stamp.format(java.util.Date(start))
                var file = ""
                if (!manual && s.optInt("point_count") > 0) {
                    // Only letters, digits and a few marks in file names: nothing can climb out
                    // of the archive or confuse the program that opens it.
                    val safe = name.replace(Regex("[^A-Za-z0-9._ -]"), "_").trim().take(60).ifEmpty { "activity" }
                    var base = "$when_ $safe"
                    var n = 2
                    while (!used.add(base)) base = "$when_ $safe $n".also { n++ }
                    val part = File(tmp, "part.$format")
                    try {
                        coreCall("store_export", storeArgs().put("id", id).put("format", format).put("out", part.absolutePath))
                        file = "$base.$format"
                        zip.putNextEntry(java.util.zip.ZipEntry("activities/$file"))
                        part.inputStream().use { it.copyTo(zip) }
                        zip.closeEntry()
                    } catch (e: CoreException) {
                        file = ""
                    } finally {
                        part.delete()
                    }
                }
                val hr = if (s.isNull("avg_hr")) "" else Math.round(s.optDouble("avg_hr")).toString()
                csv.append(listOf(
                    cell(java.text.SimpleDateFormat("yyyy-MM-dd HH:mm", java.util.Locale.US).format(java.util.Date(start))),
                    cell(name),
                    cell(s.optString("sport")),
                    Math.round(s.optDouble("distance_m", 0.0)).toString(),
                    Math.round(s.optDouble("moving_s", 0.0)).toString(),
                    Math.round(s.optDouble("elapsed_s", 0.0)).toString(),
                    Math.round(s.optDouble("elevation_gain_m", 0.0)).toString(),
                    hr,
                    if (manual) "yes" else "no",
                    cell(if (file.isEmpty()) "" else "activities/$file"),
                    cell(s.optString("notes")),
                ).joinToString(",")).append("\n")
                count++
            }
            zip.putNextEntry(java.util.zip.ZipEntry("activities.csv"))
            zip.write(csv.toString().toByteArray(Charsets.UTF_8))
            zip.closeEntry()
            // Your privacy zones and the areas made for you (ADR 0032, point 13), labelled. A list
            // that does not read is left out, and the README says so.
            val places = try {
                (coreCall("places_list", storeArgs()) as org.json.JSONObject).toString(2)
            } catch (e: CoreException) {
                null
            }
            if (places != null) {
                zip.putNextEntry(java.util.zip.ZipEntry("places.json"))
                zip.write(places.toByteArray(Charsets.UTF_8))
                zip.closeEntry()
            }
            zip.putNextEntry(java.util.zip.ZipEntry("README.txt"))
            zip.write((
                "Your Waypoint activities, exported on this phone.\n\n" +
                    "activities/ holds one ${format.uppercase()} file for each activity with a GPS track or sensor data.\n" +
                    "activities.csv lists every activity, typed-in ones too: open it in any spreadsheet.\n" +
                    (if (places != null)
                        "places.json holds your privacy zones and the areas made for you: each saved centre (moved a little from the real spot), how far it hides around it, and when it was made.\n"
                    else
                        "Your privacy zones could not be read, so places.json is not included.\n") +
                    "Photos, posts and comments are not included.\n"
                ).toByteArray(Charsets.UTF_8))
            zip.closeEntry()
        }
        return count
    }

    /** Opens the system "save as" picker and writes [text] where the person chooses. */
    private fun startSaveText(result: MethodChannel.Result, name: String, text: String) {
        if (pendingSaveResult != null) {
            result.error("busy", "A file is already being saved", null)
            return
        }
        pendingSaveResult = result
        pendingSaveText = text
        val i = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TITLE, name)
        startActivityForResult(i, REQ_SAVE_TEXT)
    }

    /**
     * Opens the system photo picker. Waypoint receives only the one picture chosen, so it needs no
     * permission to read photos. The reply is an upright, re-encoded copy for the crop screen
     * (ProfilePhotos.preview), or null when cancelled.
     */
    private fun startPhotoPick(result: MethodChannel.Result, kind: String?) {
        if (pendingPhotoResult != null) {
            result.error("busy", "A picture is already being chosen", null)
            return
        }
        pendingPhotoKind = try {
            ProfilePhotos.Kind.parse(kind)
        } catch (e: CoreException) {
            result.error("core", e.message, null)
            return
        }
        pendingPhotoResult = result
        val i = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Intent(android.provider.MediaStore.ACTION_PICK_IMAGES)
        } else {
            Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).setType("image/*")
        }
        startActivityForResult(i, REQ_PHOTO)
    }

    /**
     * Opens the system photo picker for photos and videos. Waypoint receives only what is
     * chosen, so it needs no permission for the library. Photos are re-encoded at once; videos
     * are returned as their address and length, to be cut and made smaller when chosen.
     */
    private fun startMediaPick(result: MethodChannel.Result, max: Int, photosOnly: Boolean) {
        if (pendingMediaResult != null) {
            result.error("busy", "Photos are already being chosen", null)
            return
        }
        pendingMediaResult = result
        val i = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Intent(android.provider.MediaStore.ACTION_PICK_IMAGES).apply {
                if (photosOnly) type = "image/*"
                val limit = android.provider.MediaStore.getPickImagesMaxLimit()
                if (max > 1) putExtra(android.provider.MediaStore.EXTRA_PICK_IMAGES_MAX, minOf(max, limit))
            }
        } else {
            Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).apply {
                type = if (photosOnly) "image/*" else "*/*"
                if (!photosOnly) putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, max > 1)
            }
        }
        startActivityForResult(i, REQ_MEDIA)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_ARCHIVE) {
            val result = pendingArchiveResult ?: return
            pendingArchiveResult = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(null)
                return
            }
            try {
                archiveFile?.close()
                val pfd = contentResolver.openFileDescriptor(uri, "r") ?: throw java.io.IOException("could not open")
                archiveFile = pfd
                var name = "archive"
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) name = c.getString(0) ?: name
                }
                // The core reads the file through this process's own handle to it: nothing is copied.
                result.success(mapOf("path" to "/proc/self/fd/${pfd.fd}", "name" to name))
            } catch (e: Exception) {
                result.error("native", e.message ?: "could not open the archive", null)
            }
            return
        }
        if (requestCode == REQ_HEALTH) {
            finishHealthRequest()
            return
        }
        if (requestCode == REQ_MEDIA) {
            val result = pendingMediaResult ?: return
            pendingMediaResult = null
            val uris = ArrayList<Uri>()
            data?.clipData?.let { c -> for (k in 0 until c.itemCount) uris.add(c.getItemAt(k).uri) }
            if (uris.isEmpty()) data?.data?.let { uris.add(it) }
            if (resultCode != RESULT_OK || uris.isEmpty()) {
                result.success(emptyList<Any>()) // cancelled
                return
            }
            runOnWorker(result) {
                uris.map { uri ->
                    val mime = contentResolver.getType(uri) ?: ""
                    try {
                        if (mime.startsWith("video/")) {
                            PostMedia.videoInfo(this, uri) + ("kind" to "video")
                        } else {
                            PostMedia.photo(this, uri) + ("kind" to "photo")
                        }
                    } catch (e: CoreException) {
                        mapOf("kind" to "error", "message" to (e.message ?: "could not read that item"))
                    }
                }
            }
            return
        }
        if (requestCode == REQ_PHOTO) {
            val result = pendingPhotoResult ?: return
            pendingPhotoResult = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(null) // cancelled
                return
            }
            // The crop screen works on an upright, re-encoded copy; profilePhotoCrop cuts it.
            runOnWorker(result) { ProfilePhotos.preview(this, uri) }
            return
        }
        if (requestCode == REQ_DELIVER_SAVE) {
            val result = pendingDeliverResult ?: return
            val file = pendingDeliverFile
            pendingDeliverResult = null
            pendingDeliverFile = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null || file == null) {
                result.success("cancelled")
                return
            }
            runOnWorker(result) {
                ShareDelivery(this).writeTo(file, uri)
                "saved"
            }
            return
        }
        if (requestCode == REQ_EXPORT_ALL) {
            val result = pendingExportResult ?: return
            pendingExportResult = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(null) // cancelled
                return
            }
            val format = pendingExportFormat
            runOnWorker(result) { writeExportZip(uri, format) }
            return
        }
        if (requestCode == REQ_SAVE_TEXT) {
            val result = pendingSaveResult ?: return
            pendingSaveResult = null
            val text = pendingSaveText
            pendingSaveText = ""
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(false) // cancelled
                return
            }
            runOnWorker(result) {
                contentResolver.openOutputStream(uri)?.use { it.write(text.toByteArray(Charsets.UTF_8)) }
                    ?: throw CoreException("could not write the chosen file")
                true
            }
            return
        }
        if (requestCode != REQ_IMPORT) return
        val result = pendingImportResult ?: return
        pendingImportResult = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            result.success(null) // cancelled
            return
        }
        val kind = pendingImportKind
        runOnWorker(result) {
            when (kind) {
                "map" -> importMapUri(uri)
                "route" -> importUri(uri, "route_import")
                else -> importUri(uri, "import_file")
            }
        }
    }

    /** The first bytes of a fitness file: FIT has ".FIT" at byte 8; GPX and TCX are XML. */
    private fun looksLike(f: File, ext: String): Boolean {
        val head = ByteArray(512)
        val n = f.inputStream().use { it.read(head) }
        if (n <= 0) return false
        if (ext == "fit") {
            return n >= 12 && head[8] == '.'.code.toByte() && head[9] == 'F'.code.toByte() &&
                head[10] == 'I'.code.toByte() && head[11] == 'T'.code.toByte()
        }
        val text = String(head, 0, n, Charsets.UTF_8).trimStart('\uFEFF', ' ', '\n', '\r', '\t')
        if (!text.startsWith("<")) return false
        val tag = if (ext == "tcx") "<TrainingCenterDatabase" else "<gpx"
        return text.contains(tag, ignoreCase = true) || text.startsWith("<?xml")
    }

    private fun importUri(uri: Uri, coreMethod: String): String {
        var name = "import"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) name = c.getString(0) ?: name
        }
        val safe = name.replace(Regex("[^A-Za-z0-9._ -]"), "_")
        // Only fitness files: a route is a .gpx, an activity a .gpx, .tcx or .fit, and the start
        // of the file must look like one, whatever its name says.
        val ext = safe.substringAfterLast('.', "").lowercase()
        val allowed = if (coreMethod == "route_import") setOf("gpx") else setOf("gpx", "tcx", "fit")
        if (ext !in allowed) {
            throw CoreException(
                if (coreMethod == "route_import") "Routes can be added from .gpx files only."
                else "Activities can be added from .gpx, .tcx or .fit files only.",
            )
        }
        val dir = File(cacheDir, "import").also { it.mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val tmp = File(dir, safe)
        // Copied in pieces and stopped past 128 MB, so a huge file never fills the phone.
        val limit = 128L shl 20
        contentResolver.openInputStream(uri)?.use { input ->
            tmp.outputStream().use { out ->
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > limit) {
                        out.close()
                        tmp.delete()
                        throw CoreException("That file is too large to import (over 128 MB).")
                    }
                    out.write(buf, 0, n)
                }
            }
        } ?: throw CoreException("could not open the chosen file")
        if (!looksLike(tmp, ext)) {
            tmp.delete()
            throw CoreException("That is not a ${ext.uppercase()} file. Choose the file your watch or app exported.")
        }
        try {
            return coreCallObject(
                coreMethod,
                storeArgs().put("path", tmp.absolutePath).put("now_ms", System.currentTimeMillis()),
            ).toString()
        } finally {
            tmp.delete()
        }
    }

    // ---- camera, for reading a pairing code ----

    private fun hasCamera(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun requestCameraPermission(result: MethodChannel.Result) {
        if (hasCamera()) {
            result.success(true)
            return
        }
        pendingCameraResult?.success(false)
        pendingCameraResult = result
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.CAMERA), REQ_CAMERA)
    }

    // ---- Bluetooth heart-rate strap ----

    /** Physical activity, for cadence from the step counter (Android 10 and later ask). */
    private fun requestStepsPermission(result: MethodChannel.Result) {
        if (!org.waypoint.core.StepCadence.available(this)) {
            result.success(false)
            return
        }
        if (org.waypoint.core.StepCadence.permitted(this)) {
            result.success(true)
            return
        }
        pendingStepsResult?.success(false)
        pendingStepsResult = result
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.ACTIVITY_RECOGNITION), REQ_STEPS)
    }

    /**
     * Recording indoors: Android 14 and newer run it as a workout service, which needs Physical
     * activity access. It is asked for whether or not there is a step counter (a tablet without
     * one still records indoors, with a machine, a footpod or time alone); before Android 14
     * nothing is needed (review 2026-11-17).
     */
    private fun indoorPermitted(): Boolean =
        Build.VERSION.SDK_INT < 34 || org.waypoint.core.StepCadence.permitted(this)

    private fun requestIndoorPermission(result: MethodChannel.Result) {
        if (indoorPermitted()) {
            result.success(true)
            return
        }
        pendingStepsResult?.success(false)
        pendingStepsResult = result
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.ACTIVITY_RECOGNITION), REQ_STEPS)
    }

    private fun requestHrPermission(result: MethodChannel.Result) {
        if (HeartRateSensor.hasPermission(this)) {
            result.success(true)
            return
        }
        pendingBluetoothResult?.success(false)
        pendingBluetoothResult = result
        ActivityCompat.requestPermissions(this, HeartRateSensor.permissionsToRequest(), REQ_BLUETOOTH)
    }

    // ---- offline maps ----

    private fun mapsDir(): File = File(filesDir, "maps").also { it.mkdirs() }

    /**
     * Copies a chosen PMTiles map file into the app's private maps folder. The PMTiles signature
     * is read before anything is copied, so a wrong file is refused without filling the phone.
     */
    private fun importMapUri(uri: Uri): String {
        var name = "map.pmtiles"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) name = c.getString(0) ?: name
        }
        val safe = name.replace(Regex("[^A-Za-z0-9._ -]"), "_")
        if (!safe.lowercase().endsWith(".pmtiles")) {
            throw CoreException("Choose a map file ending in .pmtiles")
        }
        val tmp = File(mapsDir(), "$safe.part")
        try {
            contentResolver.openInputStream(uri)?.use { input ->
                val head = ByteArray(7)
                var got = 0
                while (got < head.size) {
                    val n = input.read(head, got, head.size - got)
                    if (n < 0) break
                    got += n
                }
                if (got < head.size || String(head, Charsets.US_ASCII) != "PMTiles") {
                    throw CoreException("That file is not a PMTiles map")
                }
                tmp.outputStream().use { out ->
                    out.write(head)
                    input.copyTo(out)
                }
            } ?: throw CoreException("could not open the chosen file")
            val dest = File(mapsDir(), safe)
            if (!tmp.renameTo(dest)) throw CoreException("could not save the map file")
            return JSONObject().put("name", safe).toString()
        } finally {
            tmp.delete()
        }
    }

    // ---- permissions ----

    private fun permissionState(): Map<String, Boolean> {
        fun granted(p: String) =
            ContextCompat.checkSelfPermission(this, p) == PackageManager.PERMISSION_GRANTED
        return mapOf(
            "location" to granted(Manifest.permission.ACCESS_FINE_LOCATION),
            // Off in Android's settings counts too, not only the Android 13 permission.
            "notifications" to (
                (Build.VERSION.SDK_INT < 33 || granted(Manifest.permission.POST_NOTIFICATIONS)) &&
                    androidx.core.app.NotificationManagerCompat.from(this).areNotificationsEnabled()
                ),
        )
    }

    private fun requestPermissions(result: MethodChannel.Result) {
        val wanted = mutableListOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION,
        )
        if (Build.VERSION.SDK_INT >= 33) wanted.add(Manifest.permission.POST_NOTIFICATIONS)
        pendingPermissionResult?.error("superseded", "Another permission request started", null)
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(this, wanted.toTypedArray(), REQ_PERMISSIONS)
    }

    /**
     * The notification permission alone (Android 13 and newer), for an indoor recording, which
     * needs no location: its card holds Pause and Finish. Asked, never required.
     */
    private fun requestNotifications(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(null)
            return
        }
        pendingNotificationsResult?.success(null)
        pendingNotificationsResult = result
        ActivityCompat.requestPermissions(
            this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIFICATIONS,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_PERMISSIONS) {
            pendingPermissionResult?.success(permissionState())
            pendingPermissionResult = null
        }
        if (requestCode == REQ_NOTIFICATIONS) {
            pendingNotificationsResult?.success(null)
            pendingNotificationsResult = null
        }
        if (requestCode == REQ_CAMERA) {
            pendingCameraResult?.success(hasCamera())
            pendingCameraResult = null
        }
        if (requestCode == REQ_BLUETOOTH) {
            pendingBluetoothResult?.success(HeartRateSensor.hasPermission(this))
            pendingBluetoothResult = null
        }
        if (requestCode == REQ_STEPS) {
            pendingStepsResult?.success(org.waypoint.core.StepCadence.permitted(this))
            pendingStepsResult = null
        }
        if (requestCode == REQ_HEALTH) finishHealthRequest()
    }

    /**
     * Shows Health Connect's question. On Android 14 and newer, health permissions are ordinary
     * runtime permissions and the library hands back a "request permissions" intent that only a
     * ComponentActivity knows how to run; FlutterActivity is a plain Activity, so Android is asked
     * directly. Older phones: Health Connect's own screen.
     */
    private fun launchHealthRequest(intent: Intent) {
        if (intent.action == ActivityResultContracts.RequestMultiplePermissions.ACTION_REQUEST_PERMISSIONS) {
            val wanted = intent.getStringArrayExtra(
                ActivityResultContracts.RequestMultiplePermissions.EXTRA_PERMISSIONS,
            ) ?: emptyArray()
            ActivityCompat.requestPermissions(this, wanted, REQ_HEALTH)
        } else {
            startActivityForResult(intent, REQ_HEALTH)
        }
    }

    /** Back from the question: answer with what Health Connect allows now, whatever was shown. */
    private fun finishHealthRequest() {
        val result = pendingHealthResult ?: return
        pendingHealthResult = null
        val write = pendingHealthWrite
        runOnWorker(result) {
            if (write) HealthWriteBack.granted(this) else HealthConnectBridge.granted(this)
        }
    }

    override fun onResume() {
        super.onResume()
        NewsWorker.appVisible = true
    }

    private var gpsFix: android.location.Location? = null
    private var gpsListening = false
    private val gpsStop = Runnable { stopGps() }
    private val gpsListener = android.location.LocationListener { gpsFix = it }

    private fun stopGps() {
        if (!gpsListening) return
        gpsListening = false
        try {
            (getSystemService(LOCATION_SERVICE) as android.location.LocationManager).removeUpdates(gpsListener)
        } catch (_: Exception) {
        }
    }

    /** {enabled, permitted, accuracy_m, age_ms}: the last fix's accuracy and age when there is one. */
    private fun gpsState(): JSONObject {
        val lm = getSystemService(LOCATION_SERVICE) as android.location.LocationManager
        val enabled = if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled else lm.isProviderEnabled(android.location.LocationManager.GPS_PROVIDER)
        val permitted = ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_FINE_LOCATION) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        val out = JSONObject().put("enabled", enabled).put("permitted", permitted)
        if (!enabled || !permitted) return out
        val main = android.os.Handler(mainLooper)
        main.post {
            if (!gpsListening) {
                try {
                    lm.requestLocationUpdates(android.location.LocationManager.GPS_PROVIDER, 2000L, 0f, gpsListener, mainLooper)
                    gpsListening = true
                } catch (e: SecurityException) {
                    gpsListening = false
                }
            }
            main.removeCallbacks(gpsStop)
            main.postDelayed(gpsStop, 30_000)
        }
        val fix = gpsFix
        // Only where the fix is good, never where it is: nothing about the place leaves here.
        if (fix != null && fix.hasAccuracy()) {
            out.put("accuracy_m", fix.accuracy.toDouble())
                .put("age_ms", (android.os.SystemClock.elapsedRealtimeNanos() - fix.elapsedRealtimeNanos) / 1_000_000)
        }
        return out
    }

    /** The voice for Settings, Voice cues: kept while the page may play more samples. */
    private var sampleSpeaker: org.waypoint.core.Speaker? = null
    private var sampleRate = 1f

    /**
     * Says [text] (a sample of what cues sound like) at [rate] with the voice a recording would
     * use, and replies with that voice in words ("English (US), high quality"). With no text it
     * only replies, once the voice is ready.
     */
    private fun voiceSample(text: String?, rate: Float, reply: (String) -> Unit) {
        if (sampleSpeaker == null || sampleRate != rate) {
            sampleSpeaker?.shutdown()
            sampleSpeaker = org.waypoint.core.Speaker(this, rate)
            sampleRate = rate
        }
        val sp = sampleSpeaker!!
        if (text != null) sp.say(text)
        val main = android.os.Handler(mainLooper)
        var tries = 0
        fun answer() {
            val v = sp.voice
            if (v != null || tries++ > 30) {
                reply(org.waypoint.core.Speaker.describe(v, org.waypoint.core.Speaker.language()))
            } else {
                main.postDelayed({ answer() }, 100)
            }
        }
        answer()
    }

    override fun onPause() {
        NewsWorker.appVisible = false
        stopGps()
        super.onPause()
    }

    override fun onDestroy() {
        // Swiped away: the app stops sending live share, so the recording card stops saying it
        // shares (the recording itself carries on in its service).
        org.waypoint.core.RecordingService.liveLabel = null
        sampleSpeaker?.shutdown()
        sampleSpeaker = null
        NewsWorker.onWake = null
        NewsWorker.openChat = null
        worker.shutdown()
        waitWorker.shutdown()
        super.onDestroy()
    }
}
