package org.waypoint.waypoint_app

import java.io.File
import java.io.InputStream

/**
 * The photo-check model files, copied out of the app's assets into its own storage, and copied
 * again after every app update (the stamp beside each file is the install's update time) or when
 * asked to after a failed load. An update with a retuned model or new prompts is then used on
 * phones that ran an older one, never only on fresh installs (review 2026-11-17).
 */
object ModelFiles {
    /** [dir]/[name], copied from [open] unless the copy there was made by this [version]. */
    fun ensure(dir: File, name: String, version: String, again: Boolean = false, open: () -> InputStream): File {
        val f = File(dir, name)
        val stamp = File(dir, "$name.version")
        val current = !again && f.exists() && stamp.exists() && stamp.readText() == version
        if (!current) {
            dir.mkdirs()
            stamp.delete()
            val tmp = File(dir, "$name.part")
            open().use { i -> tmp.outputStream().use { i.copyTo(it) } }
            if (!tmp.renameTo(f)) {
                f.delete()
                check(tmp.renameTo(f)) { "could not put $name in place" }
            }
            stamp.writeText(version)
        }
        return f
    }
}
