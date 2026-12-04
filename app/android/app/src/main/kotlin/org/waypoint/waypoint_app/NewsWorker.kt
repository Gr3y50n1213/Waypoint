package org.waypoint.waypoint_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject
import org.waypoint.core.AccountStore

/**
 * News while Waypoint is closed: asks your server what is new (cheers, comments, follows, club
 * and event news, new messages) and shows it as notifications. Runs about every 15 minutes with a
 * network, and at once when a push wakes the phone (once push is set up). The server's answer
 * holds only who did what; locked words, like message text, are never in a notification.
 */
class NewsWorker(context: Context, params: WorkerParameters) : Worker(context, params) {

    override fun doWork(): Result {
        val ctx = applicationContext
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val base = prefs.getString(SERVER, null)?.trimEnd('/') ?: return Result.success()
        val token = try {
            AccountStore.load(ctx)?.let { JSONObject(it).optString("token") }?.takeIf { it.isNotEmpty() }
        } catch (e: Exception) {
            null
        } ?: return Result.success()
        if (!canNotify(ctx)) return Result.success()
        ensureChannels(ctx)
        return try {
            checkAlerts(ctx, base, token)
            checkMessages(ctx, base, token)
            Result.success()
        } catch (e: java.io.IOException) {
            Result.retry()
        } catch (e: Exception) {
            Result.success()
        }
    }

    private fun get(url: String, token: String): Pair<Int, String> {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 15_000
        c.readTimeout = 15_000
        c.instanceFollowRedirects = false
        c.setRequestProperty("Authorization", "Bearer $token")
        c.setRequestProperty("Accept", "application/json")
        return try {
            val code = c.responseCode
            val body = if (code in 200..299) c.inputStream.bufferedReader().use { it.readText().take(1_000_000) } else ""
            code to body
        } finally {
            c.disconnect()
        }
    }

    private fun checkAlerts(ctx: Context, base: String, token: String) {
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val last = prefs.getLong(LAST_ID, -1L)
        val (code, body) = get("$base/v1/notifications?after=${maxOf(0L, last)}", token)
        if (code != 200) return
        val list = JSONObject(body).optJSONArray("notifications") ?: JSONArray()
        var newest = last
        val fresh = mutableListOf<JSONObject>()
        for (i in 0 until list.length()) {
            val n = list.getJSONObject(i)
            val id = n.optLong("id")
            if (id > newest) newest = id
            if (id > last && !n.optBoolean("read")) fresh.add(n)
        }
        // The first check only learns where things are; it does not replay old news.
        if (last >= 0) {
            for (n in fresh.sortedBy { it.optLong("id") }.takeLast(MAX_SHOWN)) {
                val kind = n.optString("kind")
                val group = groupOf(kind) ?: continue
                if (!wanted(prefs, group)) continue
                show(ctx, NOTE_BASE + (n.optLong("id") % 10_000).toInt(), group, words(kind, n.optString("actor").ifEmpty { "Someone" }), "alerts")
            }
        }
        if (newest != last) prefs.edit().putLong(LAST_ID, maxOf(newest, 0L)).apply()
    }

    private fun checkMessages(ctx: Context, base: String, token: String) {
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val (code, body) = get("$base/v1/conversations", token)
        if (code != 200) return
        val list = JSONObject(body).optJSONArray("conversations") ?: JSONArray()
        val first = !prefs.contains(MSG_SEEN)
        val seen = JSONObject(prefs.getString(MSG_SEEN, "{}") ?: "{}")
        val now = JSONObject()
        for (i in 0 until list.length()) {
            val c = list.getJSONObject(i)
            val id = c.optString("id")
            val lastSeq = c.optLong("last_seq")
            val unread = c.optLong("unread")
            now.put(id, lastSeq)
            if (first || c.optBoolean("muted") || unread <= 0) continue
            if (lastSeq <= seen.optLong(id, 0L)) continue
            if (!wanted(prefs, "messages")) continue
            // The conversation open on screen shows the message itself; no notification for it.
            if (appVisible && id == openChat) continue
            val members = c.optJSONArray("members")
            val who = if (members != null && members.length() == 1) members.optString(0) else "your group"
            val text = if (unread == 1L) "New message from $who" else "$unread new messages from $who"
            // A tap opens that conversation (its id is 32 hex characters; anything else, the list).
            val open = if (CHAT_ID.matches(id)) "chat:$id" else "messages"
            show(ctx, MSG_BASE + (id.hashCode() and 0xffff), "messages", text, open)
        }
        prefs.edit().putString(MSG_SEEN, now.toString()).apply()
    }

    companion object {
        const val PREFS = "waypoint_settings"
        const val SERVER = "server.base"
        private const val LAST_ID = "news.last_id"
        private const val MSG_SEEN = "news.messages_seen"
        private const val MAX_SHOWN = 5
        private const val NOTE_BASE = 20_000
        private const val MSG_BASE = 40_000
        private val CHAT_ID = Regex("^[0-9a-f]{32}$")
        private const val PERIODIC = "waypoint-news"
        private const val NOW = "waypoint-news-now"

        /** Which switch in Notifications a kind belongs to (null: not shown). */
        fun groupOf(kind: String): String? = when (kind) {
            "cheer" -> "cheers"
            "comment" -> "comments"
            "follow", "follow_request", "follow_approved" -> "follows"
            "club_request", "club_join", "club_approved", "club_invite" -> "clubs"
            "rsvp" -> "events"
            "conversation" -> "messages"
            else -> null
        }

        /** The same words the app's Alerts page uses. */
        fun words(kind: String, who: String): String = when (kind) {
            "follow" -> "$who started following you"
            "follow_request" -> "$who asked to follow you"
            "follow_approved" -> "$who approved your request"
            "cheer" -> "$who cheered your activity"
            "comment" -> "$who commented on your post"
            "club_request" -> "$who asked to join your club"
            "club_join" -> "$who joined your club"
            "club_approved" -> "$who let you into the club"
            "club_invite" -> "$who invited you to a club"
            "conversation" -> "$who sent you a message"
            "rsvp" -> "$who answered your event"
            else -> "$who did something new"
        }

        /** A switch in You, Notifications: on unless turned off ("0"). */
        fun wanted(prefs: android.content.SharedPreferences, group: String): Boolean =
            prefs.getString("notify.$group", "1") != "0"

        fun canNotify(ctx: Context): Boolean =
            Build.VERSION.SDK_INT < 33 ||
                ContextCompat.checkSelfPermission(ctx, android.Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

        private fun channelOf(group: String) = when (group) {
            "messages" -> "news_messages"
            "clubs", "events" -> "news_clubs"
            else -> "news_social"
        }

        fun ensureChannels(ctx: Context) {
            if (Build.VERSION.SDK_INT < 26) return
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.createNotificationChannel(NotificationChannel("news_social", "Cheers, comments and followers", NotificationManager.IMPORTANCE_DEFAULT))
            nm.createNotificationChannel(NotificationChannel("news_clubs", "Clubs and events", NotificationManager.IMPORTANCE_DEFAULT))
            nm.createNotificationChannel(NotificationChannel("news_messages", "Messages", NotificationManager.IMPORTANCE_HIGH))
        }

        private fun show(ctx: Context, id: Int, group: String, text: String, open: String) {
            val launch = Intent(ctx, MainActivity::class.java)
                .putExtra(MainActivity.EXTRA_LAUNCH, open)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val tap = PendingIntent.getActivity(ctx, id, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val n = NotificationCompat.Builder(ctx, channelOf(group))
                .setSmallIcon(R.drawable.ic_stat_waypoint)
                .setContentTitle("Waypoint")
                .setContentText(text)
                .setAutoCancel(true)
                .setContentIntent(tap)
                .setCategory(if (group == "messages") NotificationCompat.CATEGORY_MESSAGE else NotificationCompat.CATEGORY_SOCIAL)
                // On a locked screen, only that there is news; the words after unlocking.
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setPublicVersion(
                    NotificationCompat.Builder(ctx, channelOf(group)).setSmallIcon(R.drawable.ic_stat_waypoint)
                        .setContentTitle("Waypoint").setContentText("Something new").build(),
                )
                .build()
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(id, n)
        }

        /** Checks about every 15 minutes while signed in (Android decides the exact time). */
        fun schedule(ctx: Context, on: Boolean) {
            val wm = WorkManager.getInstance(ctx)
            if (!on) {
                wm.cancelUniqueWork(PERIODIC)
                wm.cancelUniqueWork(NOW)
                return
            }
            val req = PeriodicWorkRequestBuilder<NewsWorker>(15, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .build()
            wm.enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.KEEP, req)
        }

        /**
         * Signed out: the news this account was shown goes from the screen, and where the check
         * had got to is forgotten, so whoever signs in next starts clean.
         */
        fun forget(ctx: Context) {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(LAST_ID).remove(MSG_SEEN).apply()
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            for (n in nm.activeNotifications) {
                if (n.id in NOTE_BASE until NOTE_BASE + 10_000 || n.id in MSG_BASE..MSG_BASE + 0xffff) nm.cancel(n.tag, n.id)
            }
        }

        /** Checks now (a push arrived, or the app asked). */
        /** The open app, told the moment a push arrives, so an open chat shows new messages at once. */
        @Volatile var onWake: (() -> Unit)? = null

        /** The conversation open on screen (set by the app), and whether the app is on screen. */
        @Volatile var openChat: String? = null
        @Volatile var appVisible: Boolean = false

        /** A push arrived: tell the open app, and check for news to notify about. */
        fun pushed(ctx: Context) {
            onWake?.invoke()
            now(ctx)
        }

        fun now(ctx: Context) {
            // Not expedited: on older Android that would need a foreground notification of its own.
            val req = OneTimeWorkRequestBuilder<NewsWorker>()
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .build()
            WorkManager.getInstance(ctx).enqueueUniqueWork(NOW, ExistingWorkPolicy.REPLACE, req)
        }
    }
}
