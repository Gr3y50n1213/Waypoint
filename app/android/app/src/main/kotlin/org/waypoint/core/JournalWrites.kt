package org.waypoint.core

/**
 * Whether a recording could not be written because the phone's storage is full, so its card and
 * the Record screen can say it is not being saved. The message is the core's error, for example
 * "i/o error: No space left on device (os error 28)".
 */
object JournalWrites {
    /** With less than this free, any input or output failure is taken to be a full phone. */
    private const val LOW_BYTES = 1L shl 20

    fun storageFull(message: String?, freeBytes: Long): Boolean {
        if (message == null) return false
        // 28: no space left on the device. 122: the storage quota is used up.
        if ("(os error 28)" in message || "(os error 122)" in message) return true
        return "i/o error" in message && freeBytes < LOW_BYTES
    }
}
