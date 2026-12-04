package org.waypoint.waypoint_app

import java.io.File

/**
 * The pure parts of sharing: file names, file types, which way a file is copied and when a copy is
 * cleared. Kept free of Android classes so they stay small and checkable.
 */
object ShareFiles {
    /** The only kinds of file the app hands out. */
    val allowed = setOf("gpx", "tcx", "fit", "png")

    /** Above this many bytes a GPX or TCX is copied as a file, not as text (Binder limit). */
    const val TEXT_LIMIT = 200_000L

    private val unsafe = Regex("[^A-Za-z0-9._ -]")

    /**
     * A file name that only holds letters, digits and a few marks, so nothing can climb out of
     * the exports folder or confuse the program that opens it. Never empty, never starts with a dot.
     */
    fun cleanName(name: String, fallback: String, max: Int = 60): String =
        name.replace(unsafe, "_").trim().trimStart('.').take(max).trim().ifEmpty { fallback }

    fun extensionOf(name: String): String = name.substringAfterLast('.', "").lowercase()

    /**
     * The file type for [ext]. With [broad] a FIT goes out as a plain file type, because few apps
     * list the FIT type itself and the chooser would show almost nothing; saving uses the exact one.
     */
    fun mimeFor(ext: String, broad: Boolean = false): String = when (ext.lowercase()) {
        "gpx" -> "application/gpx+xml"
        "tcx" -> "application/vnd.garmin.tcx+xml"
        "fit" -> if (broad) "application/octet-stream" else "application/vnd.ant.fit"
        "png" -> "image/png"
        else -> "application/octet-stream"
    }

    fun isPicture(ext: String): Boolean = ext.lowercase() == "png"

    /**
     * A name the screen layer may ask for: a bare file name of an allowed kind, no folders, not
     * hidden. The app never accepts a path from the screen layer.
     */
    fun isPreparedName(name: String?): Boolean {
        if (name.isNullOrEmpty() || name.length > 120) return false
        if (name != File(name).name || name.startsWith(".") || name.contains('\u0000')) return false
        return extensionOf(name) in allowed
    }

    /**
     * Whether the clipboard is cleared when a private copy's minute is up. [hidden] is when
     * Android will not show the clipboard: an app in the background cannot read it, which is
     * exactly when someone has gone elsewhere to paste, so it is cleared then too. Otherwise
     * only the copy itself is cleared, never something copied since.
     */
    fun shouldClearCopy(hidden: Boolean, current: String?, copied: String): Boolean =
        hidden || current == copied

    /** How Copy puts [ext] on the clipboard: "picture", "text" or "file". */
    fun copyMode(ext: String, size: Long): String = when {
        isPicture(ext) -> "picture"
        ext.lowercase() in setOf("gpx", "tcx") && size <= TEXT_LIMIT -> "text"
        else -> "file"
    }
}
