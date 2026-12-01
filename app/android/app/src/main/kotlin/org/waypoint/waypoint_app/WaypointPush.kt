package org.waypoint.waypoint_app

import android.content.Context
import android.util.Log
import java.net.HttpURLConnection
import java.net.URL
import org.json.JSONObject
import org.unifiedpush.android.connector.FailedReason
import org.unifiedpush.android.connector.PushService
import org.unifiedpush.android.connector.UnifiedPush
import org.unifiedpush.android.connector.data.PushEndpoint
import org.unifiedpush.android.connector.data.PushMessage
import org.waypoint.core.AccountStore

/**
 * Waking the phone at once when there is news, through UnifiedPush: a free push app of the
 * person's choice (for example ntfy) that needs no Google account. Waypoint's server only ever
 * sends "something changed", never words; the phone then checks for news as it does every
 * 15 minutes anyway. Without a push app, Google's push service is used when this build has
 * Firebase settings (WaypointFcm); otherwise the 15-minute check is all there is.
 */
object WaypointPush {
    private const val TAG = "WaypointPush"
    private const val ENDPOINT = "push.endpoint"

    /** Which way wake-ups arrive: "unifiedpush", "relay" (Google, through the server's relay), or none. */
    const val KIND = "push.kind"

    /** Signed in: start (or keep) push if the phone has a push app. Signed out: stop. */
    fun set(ctx: Context, on: Boolean) {
        try {
            val prefs = ctx.getSharedPreferences(NewsWorker.PREFS, Context.MODE_PRIVATE)
            if (!on) {
                UnifiedPush.unregister(ctx)
                WaypointFcm.stop(ctx)
                prefs.edit().remove(ENDPOINT).remove(KIND).apply()
                return
            }
            if (UnifiedPush.getAckDistributor(ctx) == null) {
                // Only a push app that is installed; never one inside another app without asking.
                val apps = UnifiedPush.getDistributors(ctx).filter { it != ctx.packageName }
                if (apps.isEmpty()) {
                    // No push app: Google's push service, when this build has Firebase settings.
                    WaypointFcm.start(ctx)
                    return
                }
                UnifiedPush.saveDistributor(ctx, apps.first())
            }
            // A push app is in use, so Google's push is not needed.
            WaypointFcm.stop(ctx)
            UnifiedPush.register(ctx)
        } catch (e: Exception) {
            Log.w(TAG, "push setup failed: ${e.message}")
        }
    }

    /** The push app in use, or null when the phone has none (the 15-minute check still runs). */
    fun app(ctx: Context): String? = try {
        UnifiedPush.getAckDistributor(ctx)
    } catch (e: Exception) {
        null
    }

    /** Whether wake-ups currently come through Google's push service. */
    fun viaGoogle(ctx: Context): Boolean =
        ctx.getSharedPreferences(NewsWorker.PREFS, Context.MODE_PRIVATE).getString(KIND, null) == "relay"

    /** Tells your server where to send wake-ups, or that there is no longer anywhere. */
    fun tellServer(ctx: Context, endpoint: String?, kind: String = "unifiedpush") {
        val prefs = ctx.getSharedPreferences(NewsWorker.PREFS, Context.MODE_PRIVATE)
        val base = prefs.getString(NewsWorker.SERVER, null)?.trimEnd('/') ?: return
        val token = try {
            AccountStore.load(ctx)?.let { JSONObject(it).optString("token") }?.takeIf { it.isNotEmpty() }
        } catch (e: Exception) {
            null
        } ?: return
        Thread {
            try {
                val c = URL("$base/v1/push").openConnection() as HttpURLConnection
                c.connectTimeout = 15_000
                c.readTimeout = 15_000
                c.instanceFollowRedirects = false
                c.setRequestProperty("Authorization", "Bearer $token")
                if (endpoint == null) {
                    c.requestMethod = "DELETE"
                } else {
                    c.requestMethod = "PUT"
                    c.doOutput = true
                    c.setRequestProperty("Content-Type", "application/json")
                    val body = JSONObject().put("kind", kind).put("endpoint", endpoint).toString()
                    c.outputStream.use { it.write(body.toByteArray()) }
                }
                val code = c.responseCode
                c.disconnect()
                if (code in 200..299) {
                    val e = prefs.edit()
                    if (endpoint == null) e.remove(ENDPOINT).remove(KIND) else e.putString(ENDPOINT, endpoint).putString(KIND, kind)
                    e.apply()
                } else if (code == 503 && kind == "relay") {
                    // This server has no Google relay set up; the 15-minute check carries on.
                    Log.i(TAG, "the server has no Google push relay")
                    prefs.edit().remove(ENDPOINT).remove(KIND).apply()
                } else {
                    Log.w(TAG, "server refused the push address: $code")
                }
            } catch (e: Exception) {
                Log.w(TAG, "could not reach the server: ${e.message}")
            }
        }.start()
    }
}

/** Where the push app delivers: a new address, or a wake-up. */
class WaypointPushService : PushService() {
    override fun onNewEndpoint(endpoint: PushEndpoint, instance: String) {
        WaypointPush.tellServer(this, endpoint.url)
    }

    override fun onMessage(message: PushMessage, instance: String) {
        // The message itself says nothing; it only means "check for news now".
        NewsWorker.pushed(this)
    }

    override fun onRegistrationFailed(reason: FailedReason, instance: String) {
        Log.w("WaypointPush", "push registration failed: $reason")
    }

    override fun onUnregistered(instance: String) {
        WaypointPush.tellServer(this, null)
    }
}
