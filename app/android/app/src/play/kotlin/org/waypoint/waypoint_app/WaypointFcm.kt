package org.waypoint.waypoint_app

import android.content.Context
import android.util.Log
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailabilityLight
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Waking the phone through Google's push service (Firebase Cloud Messaging), for phones without
 * a UnifiedPush app. Used only when this build was made with the project's Firebase settings
 * (android/app/google-services.json, read by build.gradle.kts); without them this does nothing
 * and nothing about Firebase runs. Firebase is started here by hand, never automatically, and
 * only for push: no analytics, no other Firebase service.
 *
 * The phone's FCM token goes to its own Waypoint server as a "relay" target. The server asks
 * its relay (which holds the Google key) to send an empty data message; Google learns only that
 * this phone was woken, never by whom or why. The phone then checks for news itself.
 */
object WaypointFcm {
    private const val TAG = "WaypointFcm"

    /** Whether this build has Firebase settings. */
    fun configured(ctx: Context): Boolean = ctx.getString(R.string.wp_fcm_app_id).isNotEmpty()

    private fun googlePlay(ctx: Context): Boolean = try {
        GoogleApiAvailabilityLight.getInstance().isGooglePlayServicesAvailable(ctx) == ConnectionResult.SUCCESS
    } catch (e: Exception) {
        false
    }

    /** Starts Firebase for push alone, once. Returns false when it cannot be used here. */
    private fun ready(ctx: Context): Boolean {
        if (!configured(ctx) || !googlePlay(ctx)) return false
        return try {
            if (FirebaseApp.getApps(ctx).isEmpty()) {
                val options = FirebaseOptions.Builder()
                    .setApplicationId(ctx.getString(R.string.wp_fcm_app_id))
                    .setApiKey(ctx.getString(R.string.wp_fcm_api_key))
                    .setProjectId(ctx.getString(R.string.wp_fcm_project_id))
                    .setGcmSenderId(ctx.getString(R.string.wp_fcm_sender_id))
                    .build()
                FirebaseApp.initializeApp(ctx.applicationContext, options)
            }
            true
        } catch (e: Exception) {
            Log.w(TAG, "Firebase could not start: ${e.message}")
            false
        }
    }

    /** Signed in, no UnifiedPush app: ask Google for a token and give it to the server. */
    fun start(ctx: Context) {
        if (!ready(ctx)) return
        try {
            val m = FirebaseMessaging.getInstance()
            m.isAutoInitEnabled = true
            m.token.addOnCompleteListener { task ->
                if (task.isSuccessful && !task.result.isNullOrEmpty()) {
                    WaypointPush.tellServer(ctx, task.result, kind = "relay")
                } else {
                    Log.w(TAG, "no push token: ${task.exception?.message}")
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "push token failed: ${e.message}")
        }
    }

    /** Signed out, or a UnifiedPush app took over: drop the token so Google stops waking us. */
    fun stop(ctx: Context) {
        if (FirebaseApp.getApps(ctx).isEmpty()) return
        try {
            val m = FirebaseMessaging.getInstance()
            m.isAutoInitEnabled = false
            m.deleteToken()
            if (WaypointPush.viaGoogle(ctx)) WaypointPush.tellServer(ctx, null, kind = "relay")
        } catch (e: Exception) {
            Log.w(TAG, "push stop failed: ${e.message}")
        }
    }
}

/** Where Google delivers: a new token, or a wake-up. */
class WaypointFcmService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        // Only while Google push is the way in use; a UnifiedPush app or signing out stops it.
        if (WaypointPush.viaGoogle(this)) WaypointPush.tellServer(this, token, kind = "relay")
    }

    override fun onMessageReceived(message: RemoteMessage) {
        // The message carries nothing; it only means "check for news now".
        NewsWorker.pushed(this)
    }
}
