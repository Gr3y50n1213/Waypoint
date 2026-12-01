package org.waypoint.waypoint_app

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.updateAll
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * The home-screen widgets' data (HomeWidgets.kt draws them): the app works out the numbers with
 * the same code as the Log and saves a small summary here after every save, sync and start, with
 * the person's accent colours. The recording service hands over the recording in progress for
 * Quick start's live view. Nothing in them shows where you went.
 */
object WaypointWidgets {
    private const val PREFS = "waypoint_widgets"
    private const val SNAPSHOT = "snapshot"
    private const val TAG = "WaypointWidgets"

    /** The recording in progress, for Quick start's live view; null when idle. */
    @Volatile
    var live: JSONObject? = null
        private set

    /** When the running recording's time was zero, on the clock that counts from boot (for the widget's own ticking clock). */
    @Volatile
    var liveBase: Long = 0L
        private set

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val changes = MutableStateFlow(0L)

    /**
     * Goes up with every new snapshot, recording change and system refresh. Each widget watches
     * it, so a running widget redraws with the new numbers (Glance keeps a widget's session alive
     * and would otherwise keep what it drew).
     */
    val version: StateFlow<Long> = changes

    /** Something changed (or the system asks for a refresh, about hourly): redraw on the next update. */
    fun touch() {
        changes.value = changes.value + 1
    }

    private fun all(): List<GlanceAppWidget> = listOf(QuickStartGlance(), WeekGlance(), LastGlance(), StreakGlance(), LoadGlance())

    fun save(ctx: Context, json: String) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(SNAPSHOT, json).apply()
        refreshAll(ctx)
    }

    fun refreshAll(ctx: Context) = refresh(ctx, all())

    /** Called by the recording service when a recording starts, changes, or ends (null). */
    fun setLive(ctx: Context, state: JSONObject?) {
        val changed = (live?.toString() ?: "") != (state?.toString() ?: "")
        if (state != null) liveBase = SystemClock.elapsedRealtime() - state.optLong("elapsed_ms")
        live = state
        if (changed) refresh(ctx, listOf(QuickStartGlance()))
    }

    private fun refresh(ctx: Context, widgets: List<GlanceAppWidget>) {
        touch()
        val app = ctx.applicationContext
        scope.launch {
            for (w in widgets) {
                try {
                    w.updateAll(app)
                } catch (e: Exception) {
                    Log.w(TAG, "widget update failed: ${e.javaClass.simpleName}")
                }
            }
        }
    }

    fun snapshot(ctx: Context): JSONObject? = try {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(SNAPSHOT, null)?.let { JSONObject(it) }
    } catch (_: Exception) {
        null
    }

    /** One of the person's accent colours (light or dark to match the phone), or [fallback] before the app has saved them. */
    fun color(ctx: Context, key: String, fallback: Int): Int {
        val night = (ctx.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
        val p = snapshot(ctx)?.optJSONObject("palette")?.optJSONObject(if (night) "dark" else "light")
        return if (p != null && p.has(key)) p.getInt(key) else fallback
    }

    /**
     * Whether a week summary is still this week: before the next week's start as the app worked
     * it out on the calendar (a week with a clock change is an hour longer or shorter).
     */
    fun current(week: JSONObject?, now: Long = System.currentTimeMillis()): Boolean {
        if (week == null) return false
        return WidgetSizes.weekIsCurrent(week.optLong("start_ms"), week.optLong("end_ms", 0L), now)
    }
}
