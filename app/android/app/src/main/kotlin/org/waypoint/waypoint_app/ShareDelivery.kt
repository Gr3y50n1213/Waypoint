package org.waypoint.waypoint_app

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PersistableBundle
import android.provider.MediaStore
import androidx.core.content.FileProvider
import org.waypoint.core.CoreException
import java.io.File

/**
 * Hands a prepared file (in cacheDir/exports) to the person: the Android chooser, a "save as"
 * picker, the clipboard, one chosen app, or the Photos library. Files only ever come from the
 * exports folder, are shared read-only, and Save writes only where the person picks.
 */
class ShareDelivery(private val activity: Activity) {
    fun exportsDir(): File = File(activity.cacheDir, "exports").also { it.mkdirs() }

    /** The prepared file called [name], or null when the name is not acceptable or it is gone. */
    fun resolve(name: String?): File? {
        if (!ShareFiles.isPreparedName(name)) return null
        val f = File(exportsDir(), name!!)
        val inside = f.canonicalFile.parentFile == exportsDir().canonicalFile
        return if (inside && f.isFile) f else null
    }

    private fun uriFor(file: File): Uri =
        FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)

    private fun mime(file: File, broad: Boolean = false) =
        ShareFiles.mimeFor(ShareFiles.extensionOf(file.name), broad)

    /** The Android chooser, with the right type, a title and a preview, and read permission only. */
    fun share(file: File) {
        val uri = uriFor(file)
        val send = Intent(Intent.ACTION_SEND)
            .setType(mime(file, broad = true))
            .putExtra(Intent.EXTRA_STREAM, uri)
            .putExtra(Intent.EXTRA_TITLE, file.name)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        send.clipData = ClipData.newUri(activity.contentResolver, file.name, uri)
        activity.startActivity(Intent.createChooser(send, "Share"))
    }

    /** Hands the file to one app the person picks, to look at. */
    fun open(file: File) {
        val uri = uriFor(file)
        val view = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mime(file, broad = true))
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        view.clipData = ClipData.newUri(activity.contentResolver, file.name, uri)
        try {
            activity.startActivity(Intent.createChooser(view, "Open with"))
        } catch (e: android.content.ActivityNotFoundException) {
            throw CoreException("No app on this phone can open this file.")
        }
    }

    /**
     * Copies to the clipboard: a picture as a picture, a GPX or TCX as text (as a file when too
     * long for text), a FIT as a file. The clip is marked sensitive so Android hides its preview.
     * Returns "picture", "text" or "file".
     */
    fun copy(file: File): String {
        val ext = ShareFiles.extensionOf(file.name)
        val mode = ShareFiles.copyMode(ext, file.length())
        val clip = if (mode == "text") {
            ClipData.newPlainText(file.name, file.readText(Charsets.UTF_8))
        } else {
            ClipData.newUri(activity.contentResolver, file.name, uriFor(file))
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            clip.description.extras = PersistableBundle().apply {
                putBoolean("android.content.extra.IS_SENSITIVE", true)
            }
        }
        val cm = activity.getSystemService(Activity.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(clip)
        // A track copied as text is cleared after a minute, as other private copies are (full
        // review 2026-11-17), unless something else was copied meanwhile.
        if (mode == "text") {
            clip.getItemAt(0).text?.toString()?.let { clearCopyLater(cm, it) }
        }
        return mode
    }

    /** The "save as" picker for [file]: the person picks any folder, SD card, Drive or USB. */
    fun saveIntent(file: File): Intent =
        Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(mime(file))
            .putExtra(Intent.EXTRA_TITLE, file.name)

    /** Writes [file] to the place the person chose in the picker. */
    fun writeTo(file: File, uri: Uri) {
        val out = activity.contentResolver.openOutputStream(uri, "wt")
            ?: throw CoreException("Could not write the chosen file.")
        out.use { o -> file.inputStream().use { it.copyTo(o) } }
    }

    /**
     * Adds a picture to Pictures/Waypoint in the Photos library (Android 10 and later; no
     * permission needed). The picture is made by the app and holds no location data.
     */
    fun saveToPhotos(file: File) {
        val cr = activity.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, file.name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/Waypoint")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = cr.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw CoreException("Could not add the picture to Photos.")
        try {
            writeTo(file, uri)
            val done = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
            cr.update(uri, done, null, null)
        } catch (e: Exception) {
            cr.delete(uri, null, null)
            throw if (e is CoreException) e else CoreException("Could not add the picture to Photos.")
        }
    }

    /** Whether Save to Photos works without a permission prompt on this phone. */
    fun photosSupported(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
}

/** Clears a private text copy from the clipboard after a minute (ShareFiles.shouldClearCopy). */
fun clearCopyLater(cm: ClipboardManager, copied: String) {
    android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
        val clip = cm.primaryClip
        val current = clip?.getItemAt(0)?.text?.toString()
        if (ShareFiles.shouldClearCopy(clip == null, current, copied)) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                cm.clearPrimaryClip()
            } else {
                cm.setPrimaryClip(ClipData.newPlainText("", ""))
            }
        }
    }, MainActivity.CLIP_CLEAR_MS)
}
