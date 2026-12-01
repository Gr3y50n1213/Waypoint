package org.waypoint.waypoint_app

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager

/**
 * Which icon the home screen shows (ADR 0020). The manifest has one launcher alias per icon:
 * IconDefault (black on white) and one per accent. Exactly one is on at a time.
 */
object AppIcon {
    private val ALIASES = listOf("Default", "Moss", "Blue", "TrailOrange", "Teal", "Clay", "Gold", "Plum", "Slate")

    /** [accent] is an accent's name (wp_palette.dart), or null for the default icon. */
    fun set(ctx: Context, accent: String?) {
        // "Trail orange" -> "TrailOrange", the alias's name.
        val want = accent?.split(" ")?.joinToString("") { w -> w.replaceFirstChar { it.uppercase() } }
            ?.takeIf { it in ALIASES } ?: "Default"
        val pm = ctx.packageManager
        fun component(alias: String) = ComponentName(ctx.packageName, "org.waypoint.waypoint_app.Icon$alias")
        fun isOn(alias: String) = when (pm.getComponentEnabledSetting(component(alias))) {
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
            PackageManager.COMPONENT_ENABLED_STATE_DEFAULT -> alias == "Default" // as the manifest says
            else -> false
        }
        // The new one first, so the home screen is never left without Waypoint; nothing restarts.
        if (!isOn(want)) {
            pm.setComponentEnabledSetting(component(want), PackageManager.COMPONENT_ENABLED_STATE_ENABLED, PackageManager.DONT_KILL_APP)
        }
        for (alias in ALIASES) {
            if (alias != want && isOn(alias)) {
                pm.setComponentEnabledSetting(component(alias), PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
            }
        }
    }
}
