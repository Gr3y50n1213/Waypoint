package org.waypoint.core

import org.json.JSONObject

/** Thin JNI bridge to the Rust core. All behaviour lives in Rust (`waypoint-ffi`). */
object NativeCore {
    init {
        System.loadLibrary("waypoint_ffi")
    }

    @JvmStatic
    external fun call(method: String, args: String): String
}

class CoreException(message: String) : Exception(message)

/** Calls the core and returns the `ok` payload, or throws [CoreException] with the core's message. */
fun coreCall(method: String, args: JSONObject = JSONObject()): Any {
    val reply = JSONObject(NativeCore.call(method, args.toString()))
    if (reply.has("err")) throw CoreException(reply.getString("err"))
    return reply.get("ok")
}

fun coreCallObject(method: String, args: JSONObject = JSONObject()): JSONObject =
    coreCall(method, args) as JSONObject
