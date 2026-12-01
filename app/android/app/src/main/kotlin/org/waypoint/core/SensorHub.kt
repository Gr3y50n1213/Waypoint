package org.waypoint.core

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.util.Log
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Bluetooth sensors, as the Bluetooth SIG defines them, so any brand works with no maker's
 * approval: heart rate (straps, and watches that share it, such as the Fitbit Charge 6), running
 * footpods, cycling speed and cadence, power meters, and fitness machines (smart treadmills and
 * indoor bikes, FTMS). One connection per device, whatever it offers: a Garmin HRM-Pro gives heart
 * rate and running data, a Stryd a footpod and power. Messages are read by the Rust core
 * ("sensor_parse"), so there is one tested implementation for every kind.
 *
 * It lives in the app process next to the recording service, so values keep flowing with the screen
 * off. Each value is "fresh" for 5 seconds; after that it is not used, rather than repeated.
 *
 * Watches and bands that share heart rate (a Fitbit Charge 6) offer it only while sharing is on,
 * and their own app often holds a link to them already. So a link is kept once made: when the band
 * turns sharing on or off it says its services changed and the hub looks again; a link that is up
 * but has sent nothing for a while is subscribed again; pairing a linked device again refreshes it
 * rather than tearing the link down (which could end the band's sharing); and a link that drops is
 * waited for in the background, as long as it takes. States: connecting, connected, waiting (linked,
 * nothing coming), away (out of reach, reconnects by itself), unsupported, disconnected.
 *
 * NOT YET VERIFIED WITH EVERY KIND OF REAL DEVICE: heart rate from a Charge 6 pairs; footpods,
 * cadence and speed sensors, power meters and FTMS machines are written against the SIG
 * specifications and tested with their messages, not yet with the devices in hand.
 */
object SensorHub {
    private const val TAG = "WaypointSensors"
    private const val PREFS = "waypoint_sensors"
    private const val OLD_HR_PREFS = "waypoint_hr"
    const val FRESH_MS = 5000L

    /** Linked but nothing for this long: subscribe again, at most every [RETRY_MS]. */
    private const val QUIET_MS = 10_000L
    private const val RETRY_MS = 20_000L

    private fun u(short: String): UUID = UUID.fromString("0000$short-0000-1000-8000-00805f9b34fb")
    private val CCC = u("2902")

    /** Each kind: the service that offers it and the measurement it notifies. */
    private data class Kind(val name: String, val service: UUID, val measurement: UUID)
    private val KINDS = listOf(
        Kind("hr", u("180d"), u("2a37")),
        Kind("footpod", u("1814"), u("2a53")),
        Kind("cadence_speed", u("1816"), u("2a5b")),
        Kind("power", u("1818"), u("2a63")),
        Kind("treadmill", u("1826"), u("2acd")),
        Kind("bike", u("1826"), u("2ad2")),
        // Gym machines (Stage 5): distance on a rowing machine or cross trainer comes only from
        // the machine; a stair climber gives floors and heart rate, never a distance.
        Kind("rower", u("1826"), u("2ad1")),
        Kind("cross_trainer", u("1826"), u("2ace")),
        Kind("stair", u("1826"), u("2ad0")),
    )
    /** The fitness-machine kinds, which share one service and are told apart once connected. */
    private val MACHINES = setOf("treadmill", "bike", "rower", "cross_trainer", "stair")
    private val SERVICES = KINDS.map { it.service }.distinct()

    /** The road-bike wheel unless set (Settings, later): metres per turn, for speed sensors. */
    @Volatile var wheelM = 2.105

    /** One paired device and what it has sent lately. */
    private class Link(val address: String, var name: String) {
        var gatt: BluetoothGatt? = null
        @Volatile var state = "disconnected"
        val kinds = mutableSetOf<String>()

        /** What it has offered before: offering nothing now means waiting (sharing is off), not unsupported. */
        val known = mutableSetOf<String>()
        val pending = ArrayDeque<BluetoothGattCharacteristic>()
        @Volatile var subscribedAt = 0L
        @Volatile var lastValueAt = 0L
        @Volatile var refreshedAt = 0L
        // Latest values and when they came: "heart_bpm" to (value, ms); and by kind,
        // "treadmill/distance_m", so one source's total is never mixed with another's.
        val values = HashMap<String, Pair<Double, Long>>()
        val byKind = HashMap<String, Pair<Double, Long>>()
        var crank: JSONObject? = null
        var wheel: JSONObject? = null
    }

    private val links = HashMap<String, Link>()

    fun hasPermission(ctx: Context): Boolean {
        fun granted(p: String) = ContextCompat.checkSelfPermission(ctx, p) == PackageManager.PERMISSION_GRANTED
        return if (Build.VERSION.SDK_INT >= 31) {
            granted(Manifest.permission.BLUETOOTH_SCAN) && granted(Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            granted(Manifest.permission.ACCESS_FINE_LOCATION)
        }
    }

    fun permissionsToRequest(): Array<String> =
        if (Build.VERSION.SDK_INT >= 31) {
            arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }

    private fun adapter(ctx: Context): BluetoothAdapter? =
        (ctx.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    // ---- what is paired ----

    /** The paired devices: [{address, name, kinds}]. The strap paired before this existed comes along. */
    @Synchronized
    fun saved(ctx: Context): JSONArray {
        val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val list = JSONArray(p.getString("list", "[]"))
        val old = ctx.getSharedPreferences(OLD_HR_PREFS, Context.MODE_PRIVATE)
        val oldAddress = old.getString("address", null)
        if (oldAddress != null) {
            if ((0 until list.length()).none { list.getJSONObject(it).optString("address") == oldAddress }) {
                list.put(
                    JSONObject().put("address", oldAddress).put("name", old.getString("name", "Heart-rate strap"))
                        .put("kinds", JSONArray().put("hr")),
                )
                p.edit().putString("list", list.toString()).apply()
            }
            old.edit().clear().apply()
        }
        return list
    }

    @Synchronized
    private fun remember(ctx: Context, address: String, name: String, kinds: Collection<String>) {
        val list = saved(ctx)
        val out = JSONArray()
        var found = false
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            if (o.optString("address") == address) {
                found = true
                val merged = (0 until o.optJSONArray("kinds").let { it?.length() ?: 0 })
                    .map { o.getJSONArray("kinds").getString(it) }.toMutableSet().apply { addAll(kinds) }
                out.put(JSONObject().put("address", address).put("name", name).put("kinds", JSONArray(merged.toList())))
            } else {
                out.put(o)
            }
        }
        if (!found) out.put(JSONObject().put("address", address).put("name", name).put("kinds", JSONArray(kinds.toList())))
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString("list", out.toString()).apply()
    }

    // ---- finding ----

    /** Looks for sensors for [durationMs]: [{name, address, rssi, kinds}]. Blocks. */
    @SuppressLint("MissingPermission")
    fun scan(ctx: Context, durationMs: Long): JSONArray {
        if (!hasPermission(ctx)) throw CoreException("Bluetooth access is off for Waypoint")
        val ad = adapter(ctx) ?: throw CoreException("This device has no Bluetooth")
        if (!ad.isEnabled) throw CoreException("Turn Bluetooth on to find sensors")
        val scanner = ad.bluetoothLeScanner ?: throw CoreException("Bluetooth scanning is not available")
        val found = LinkedHashMap<String, JSONObject>()
        val cb = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val d = result.device
                val offered = result.scanRecord?.serviceUuids.orEmpty().map { it.uuid }
                val kinds = kindsOf(offered)
                found[d.address] = JSONObject()
                    .put("name", d.name ?: result.scanRecord?.deviceName ?: defaultName(kinds))
                    .put("address", d.address)
                    .put("rssi", result.rssi)
                    .put("kinds", JSONArray(kinds))
            }
        }
        val filters = SERVICES.map { ScanFilter.Builder().setServiceUuid(ParcelUuid(it)).build() }
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        scanner.startScan(filters, settings, cb)
        try {
            Thread.sleep(durationMs)
        } finally {
            scanner.stopScan(cb)
        }
        return JSONArray(found.values.sortedByDescending { it.optInt("rssi") })
    }

    /** The kinds a device offers by its advertised services (a fitness machine is told apart once connected). */
    fun kindsOf(services: List<UUID>): List<String> = buildList {
        for (k in KINDS) {
            if (k.service in services) add(if (k.name in MACHINES) "machine" else k.name)
        }
    }.distinct()

    private fun defaultName(kinds: List<String>) = when (kinds.firstOrNull()) {
        "hr" -> "Heart-rate sensor"
        "footpod" -> "Footpod"
        "cadence_speed" -> "Cadence or speed sensor"
        "power" -> "Power meter"
        "machine" -> "Fitness machine"
        else -> "Sensor"
    }

    // ---- connecting ----

    @SuppressLint("MissingPermission")
    @Synchronized
    fun connect(ctx: Context, address: String, name: String?, kinds: Collection<String> = emptyList()) {
        if (!hasPermission(ctx)) throw CoreException("Bluetooth access is off for Waypoint")
        val ad = adapter(ctx) ?: throw CoreException("This device has no Bluetooth")
        if (!BluetoothAdapter.checkBluetoothAddress(address)) throw CoreException("That is not a valid device address")
        val existing = links[address]
        if (existing?.gatt != null && existing.state != "disconnected") {
            // Already linked, or on its way: look again rather than tear the link down. Closing it could
            // drop the link (when no other app holds one) and end a band's heart-rate sharing.
            if (!name.isNullOrBlank()) existing.name = name
            existing.known.addAll(kinds)
            remember(ctx, address, existing.name, kinds)
            if (existing.state != "connecting") refresh(existing)
            return
        }
        close(address)
        val device = ad.getRemoteDevice(address)
        val link = Link(address, name ?: device.name ?: "Sensor")
        link.known.addAll(kinds)
        link.known.addAll(savedKinds(ctx, address))
        link.state = "connecting"
        links[address] = link
        // A direct connection first, which is quick; if it fails or the link drops later, gatt.connect()
        // waits for the device in the background (see onConnectionStateChange).
        link.gatt = device.connectGatt(ctx.applicationContext, false, callbackFor(ctx.applicationContext, link), android.bluetooth.BluetoothDevice.TRANSPORT_LE)
        remember(ctx, address, link.name, kinds)
    }

    /** The kinds a saved device offered before. */
    private fun savedKinds(ctx: Context, address: String): List<String> {
        val list = saved(ctx)
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            if (o.optString("address") != address) continue
            val k = o.optJSONArray("kinds") ?: return emptyList()
            return (0 until k.length()).map { k.getString(it) }
        }
        return emptyList()
    }

    /** Looks at a linked device's services again and subscribes to what it offers now. */
    @SuppressLint("MissingPermission")
    private fun refresh(l: Link) {
        val g = l.gatt ?: return
        l.refreshedAt = System.currentTimeMillis()
        try {
            g.discoverServices()
        } catch (e: Exception) {
            Log.w(TAG, "could not look at a sensor again: ${e.message}")
        }
    }

    /** Linked devices that have gone quiet: subscribe again (some stop sending without saying so). */
    private fun watch(now: Long) {
        for (l in links.values) {
            if (l.state != "connected" && l.state != "waiting") continue
            val since = maxOf(l.lastValueAt, l.subscribedAt, l.refreshedAt)
            if (now - since > QUIET_MS && now - l.refreshedAt > RETRY_MS) refresh(l)
        }
    }

    /** Reconnects every paired device not linked now. Best effort; never throws. */
    fun connectSaved(ctx: Context) {
        if (!hasPermission(ctx)) return
        val list = saved(ctx)
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            val address = o.optString("address")
            if (links[address].let { it != null && it.state != "disconnected" }) continue
            try {
                connect(ctx, address, o.optString("name"))
            } catch (e: Exception) {
                Log.w(TAG, "could not reconnect to a saved sensor: ${e.message}")
            }
        }
    }

    @SuppressLint("MissingPermission")
    @Synchronized
    private fun close(address: String) {
        val l = links.remove(address) ?: return
        try {
            l.gatt?.disconnect()
            l.gatt?.close()
        } catch (_: Exception) {
        }
        l.state = "disconnected"
    }

    /** Lets go of every device (the recording ended); they stay paired. */
    @Synchronized
    fun disconnectAll() {
        for (a in links.keys.toList()) close(a)
    }

    /** Unpairs one device. */
    @Synchronized
    fun forget(ctx: Context, address: String) {
        close(address)
        val list = saved(ctx)
        val out = JSONArray()
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            if (o.optString("address") != address) out.put(o)
        }
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString("list", out.toString()).apply()
    }

    // ---- what they say ----

    private fun fresh(l: Link, key: String, now: Long): Double? =
        l.values[key]?.takeIf { now - it.second <= FRESH_MS }?.first

    /** The freshest value of [key] from any device, or null. */
    @Synchronized
    fun latest(key: String): Double? {
        val now = System.currentTimeMillis()
        watch(now)
        return links.values.mapNotNull { l -> l.values[key]?.takeIf { now - it.second <= FRESH_MS } }
            .maxByOrNull { it.second }?.first
    }

    /** The freshest value of [key] from a sensor of one [kind] ("treadmill", "footpod"), or null. */
    @Synchronized
    fun latestFrom(kind: String, key: String): Double? {
        val now = System.currentTimeMillis()
        return links.values.mapNotNull { l -> l.byKind["$kind/$key"]?.takeIf { now - it.second <= FRESH_MS } }
            .maxByOrNull { it.second }?.first
    }

    /** Each paired device: name, address, kinds, connection state and its fresh values. */
    @Synchronized
    fun status(ctx: Context): JSONArray {
        val now = System.currentTimeMillis()
        watch(now)
        val list = saved(ctx)
        val out = JSONArray()
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            val l = links[o.optString("address")]
            val values = JSONObject()
            if (l != null) for (k in l.values.keys) fresh(l, k, now)?.let { values.put(k, it) }
            out.put(
                JSONObject(o.toString())
                    .put("state", shownState(l, now))
                    .put("kinds", JSONArray((l?.kinds?.takeIf { it.isNotEmpty() } ?: (0 until o.optJSONArray("kinds").let { it?.length() ?: 0 }).map { o.getJSONArray("kinds").getString(it) }.toSet()).toList()))
                    .put("values", values),
            )
        }
        return out
    }

    /** The state the screen shows: subscribed but nothing fresh for a while is waiting. */
    private fun shownState(l: Link?, now: Long): String {
        if (l == null) return "disconnected"
        if (l.state == "connected" && now - l.subscribedAt > FRESH_MS &&
            l.values.values.none { now - it.second <= FRESH_MS }
        ) {
            return "waiting"
        }
        return l.state
    }

    private fun handle(ctx: Context, l: Link, kind: String, value: ByteArray) {
        try {
            val hex = value.joinToString("") { "%02x".format(it) }
            val args = JSONObject().put("kind", kind).put("hex", hex).put("wheel_m", wheelM)
            l.crank?.let { args.put("crank", it) }
            l.wheel?.let { args.put("wheel", it) }
            val r = coreCallObject("sensor_parse", args)
            val now = System.currentTimeMillis()
            synchronized(this) {
                l.lastValueAt = now
                r.optJSONObject("crank")?.let { l.crank = it }
                r.optJSONObject("wheel")?.let { l.wheel = it }
                for (k in r.keys()) {
                    if (k == "crank" || k == "wheel") continue
                    val v = r.opt(k)
                    val d = when (v) {
                        is Number -> v.toDouble()
                        is Boolean -> if (v) 1.0 else 0.0
                        else -> continue
                    }
                    l.values[k] = d to now
                    l.byKind["$kind/$k"] = d to now
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "ignoring a $kind message: ${e.message}")
        }
    }

    @SuppressLint("MissingPermission")
    private fun enableNext(l: Link) {
        val g = l.gatt ?: return
        val c = l.pending.removeFirstOrNull()
        if (c == null) {
            l.subscribedAt = System.currentTimeMillis()
            l.state = "connected"
            return
        }
        g.setCharacteristicNotification(c, true)
        val d = c.getDescriptor(CCC)
        if (d == null) {
            enableNext(l)
            return
        }
        // Fitness machines and power meters may only indicate; ask for what the characteristic offers.
        val v = if (c.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0) {
            BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        } else {
            BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
        }
        if (Build.VERSION.SDK_INT >= 33) {
            g.writeDescriptor(d, v)
        } else {
            @Suppress("DEPRECATION")
            d.value = v
            @Suppress("DEPRECATION")
            g.writeDescriptor(d)
        }
    }

    private fun callbackFor(ctx: Context, l: Link) = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                l.state = "connecting" // until its notifications are on
                g.discoverServices()
            } else {
                val wanted = synchronized(this@SensorHub) {
                    l.values.clear()
                    l.byKind.clear()
                    l.subscribedAt = 0L
                    links[l.address] === l
                }
                if (!wanted) {
                    l.state = "disconnected"
                    return
                }
                // Out of reach, or the direct connection failed: wait for it in the background (an
                // automatic connection), however long it takes, until it is forgotten or let go.
                l.state = "away"
                try {
                    g.connect()
                } catch (e: Exception) {
                    Log.w(TAG, "could not wait for a sensor to come back: ${e.message}")
                }
            }
        }

        // Android 12 and newer: the device changed what it offers, as a band does when heart-rate
        // sharing is turned on or off. Look again and subscribe to what is there now.
        override fun onServiceChanged(g: BluetoothGatt) {
            refresh(l)
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                // Looking failed (the link is busy or dropping): the watch looks again soon.
                Log.w(TAG, "looking at a sensor's services failed: status $status")
                if (l.state == "connecting") l.state = "waiting"
                return
            }
            l.pending.clear()
            val kinds = mutableSetOf<String>()
            for (k in KINDS) {
                val c = g.getService(k.service)?.getCharacteristic(k.measurement) ?: continue
                kinds.add(k.name)
                l.pending.add(c)
            }
            l.kinds.clear()
            l.kinds.addAll(kinds)
            if (kinds.isEmpty()) {
                // A band that shares heart rate only while sharing is on offers nothing the rest of the
                // time: it stays linked and waits (onServiceChanged and the watch look again).
                l.state = if (l.known.isNotEmpty()) "waiting" else "unsupported"
                Log.w(TAG, "a paired device offers no sensor data now: ${l.state}") // no name: it may be a person's
                return
            }
            l.known.addAll(kinds)
            remember(ctx, l.address, l.name, kinds)
            // One descriptor write at a time: Android drops a second while one is under way.
            enableNext(l)
        }

        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                // The device refused (a band may ask on its screen first); the watch tries again.
                Log.w(TAG, "a sensor refused notifications: status $status")
            }
            enableNext(l)
        }

        private fun kindOf(c: BluetoothGattCharacteristic) = KINDS.firstOrNull { it.measurement == c.uuid }?.name

        // Android 13 and newer.
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) {
            kindOf(c)?.let { handle(ctx, l, it, value) }
        }

        // Android 12 and older.
        @Deprecated("Used on Android 12 and older")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION")
            val v = c.value ?: return
            kindOf(c)?.let { handle(ctx, l, it, v) }
        }
    }
}
