package org.waypoint.waypoint_app

/** Where a widget or notification may ask the app to open ("record:0", "log", "alerts"...). */
object LaunchTargets {
    // Any sport code (one or two digits): the app checks it is a sport it knows. A fixed range
    // here once dropped every sport added after the first seven (review 2026-11-17).
    private val targets =
        Regex("^((record|start):[0-9]{1,2}|finish|log|progress|last|alerts|messages|health|load|chat:[0-9a-f]{32})$")

    fun ok(target: String): Boolean = targets.matches(target)

    /**
     * Whether a newly created activity may act on the target in its intent. Android hands the
     * same intent over again when it rebuilds the activity (after closing the app to save
     * memory) or opens it again from Recents: the tap is long past, and acting on it again could
     * start or finish a recording nobody asked for. A new tap reaches a running app through
     * onNewIntent.
     */
    fun fresh(restored: Boolean, flags: Int): Boolean =
        !restored && (flags and android.content.Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0

    /**
     * What to open for [target]. MainActivity is exported, so any app can send it a target:
     * starting a recording ("start:N") or finishing one ("finish") needs this install's own
     * launch key, which only Waypoint's widgets and recording notification carry. Without it,
     * "start:N" opens the Record screen with that sport chosen, and the person starts it
     * themselves; "finish" does nothing.
     */
    fun accept(target: String?, key: String?, mine: String): String? {
        if (target == null || !ok(target)) return null
        val starts = target.startsWith("start:")
        if (!starts && target != "finish") return target
        val given = key?.toByteArray() ?: ByteArray(0)
        val trusted = mine.isNotEmpty() && java.security.MessageDigest.isEqual(given, mine.toByteArray())
        return when {
            trusted -> target
            starts -> "record:" + target.removePrefix("start:")
            else -> null
        }
    }

    /** This install's launch key: random, kept in the app's private settings. */
    fun key(ctx: android.content.Context): String {
        val prefs = ctx.getSharedPreferences("waypoint_launch", android.content.Context.MODE_PRIVATE)
        prefs.getString("key", null)?.let { return it }
        val bytes = ByteArray(16).also { java.security.SecureRandom().nextBytes(it) }
        val made = bytes.joinToString("") { "%02x".format(it) }
        prefs.edit().putString("key", made).apply()
        return made
    }
}
