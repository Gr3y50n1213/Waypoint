package org.waypoint.core

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * Heart rate, as the app asked for it before every sensor kind went through [SensorHub]: a thin
 * layer over the hub, so the heart-rate card and the recording service keep their calls. A strap
 * paired before (the Fitbit Charge 6 on the A13) moves into the hub's list by itself.
 */
object HeartRateSensor {
    /** Latest usable heart rate from any paired device, or null when none is fresh. */
    fun latestBpm(): Int? = SensorHub.latest("heart_bpm")?.toInt()

    fun hasPermission(ctx: Context): Boolean = SensorHub.hasPermission(ctx)

    fun permissionsToRequest(): Array<String> = SensorHub.permissionsToRequest()

    /** Devices that offer heart rate: [{name, address, rssi}]. Blocks. */
    fun scan(ctx: Context, durationMs: Long): JSONArray {
        val all = SensorHub.scan(ctx, durationMs)
        val out = JSONArray()
        for (i in 0 until all.length()) {
            val o = all.getJSONObject(i)
            val kinds = o.optJSONArray("kinds")
            if (kinds != null && (0 until kinds.length()).any { kinds.getString(it) == "hr" }) out.put(o)
        }
        return out
    }

    fun connect(ctx: Context, address: String, name: String?) =
        SensorHub.connect(ctx, address, name, listOf("hr"))

    fun connectSaved(ctx: Context) = SensorHub.connectSaved(ctx)

    /** The paired device that gives heart rate: {address, name}, or null. */
    fun saved(ctx: Context): JSONObject? {
        val list = SensorHub.saved(ctx)
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            val kinds = o.optJSONArray("kinds") ?: continue
            if ((0 until kinds.length()).any { kinds.getString(it) == "hr" }) {
                return JSONObject().put("address", o.optString("address")).put("name", o.optString("name"))
            }
        }
        return null
    }

    fun forget(ctx: Context) {
        saved(ctx)?.let { SensorHub.forget(ctx, it.getString("address")) }
    }

    fun disconnect() = SensorHub.disconnectAll()

    /** {state, name, bpm} for the heart-rate device. */
    fun status(ctx: Context): JSONObject {
        val list = SensorHub.status(ctx)
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            val kinds = o.optJSONArray("kinds") ?: continue
            if ((0 until kinds.length()).any { kinds.getString(it) == "hr" }) {
                return JSONObject()
                    .put("state", o.optString("state"))
                    .put("name", o.optString("name"))
                    .put("bpm", latestBpm() ?: JSONObject.NULL)
            }
        }
        return JSONObject().put("state", "disconnected").put("name", JSONObject.NULL).put("bpm", JSONObject.NULL)
    }
}
