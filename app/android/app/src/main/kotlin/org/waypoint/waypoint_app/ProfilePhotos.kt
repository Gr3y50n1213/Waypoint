package org.waypoint.waypoint_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ColorSpace
import android.os.Build
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import java.io.ByteArrayOutputStream
import java.io.File
import org.waypoint.core.CoreException

/**
 * Profile photos. Every photo is decoded and written again as a fresh JPEG: turned upright, cut to
 * the shape it is shown in, scaled down, and compressed. A re-encoded bitmap carries none of the
 * original file's data (camera and phone model, time, location, thumbnails, colour profiles), so
 * nothing but the picture leaves the phone. The server checks the same thing and refuses
 * anything else (server/src/photo.rs).
 */
object ProfilePhotos {
    /** What a photo is for: its pixel size, and the most bytes it may take. */
    enum class Kind(val width: Int, val height: Int, val maxBytes: Int) {
        // Shown at up to about 120 dp, so 384 px is sharp on a dense phone screen.
        AVATAR(384, 384, 90 * 1024),
        // Shown across a phone's width at three times as wide as tall.
        COVER(1080, 360, 240 * 1024);

        companion object {
            fun parse(name: String?): Kind = when (name) {
                "avatar" -> AVATAR
                "cover" -> COVER
                else -> throw CoreException("unknown photo kind")
            }
        }
    }

    /** From the highest quality that looks right down to the lowest that still looks fine. */
    private val qualities = intArrayOf(82, 76, 70, 64, 58, 52)

    /** Reads the picture at [uri] and returns the JPEG to keep and send. */
    fun recode(context: Context, uri: Uri, kind: Kind): ByteArray =
        recode({ context.contentResolver.openInputStream(uri) }, kind)

    /**
     * The same, from anything that can open the picture's bytes (called once per pass over the
     * file). Kept apart from Android's content system so a debug build can run it on test files.
     */
    fun recode(open: () -> java.io.InputStream?, kind: Kind): ByteArray {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        // Reading only the size returns no bitmap, so "nothing returned" is not a failure here.
        val first = open() ?: throw CoreException("could not open that picture")
        first.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw CoreException("that file is not a picture Waypoint can read")
        }
        val orientation = open()?.use {
            try {
                ExifInterface(it).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            } catch (e: java.io.IOException) {
                // A picture with unreadable camera data is still a picture; it is shown as stored.
                ExifInterface.ORIENTATION_NORMAL
            }
        } ?: ExifInterface.ORIENTATION_NORMAL

        // Decode at a size at least as large as needed, never the full camera frame.
        val opts = BitmapFactory.Options().apply {
            // A picture stored sideways is judged by its upright size.
            val sideways = orientation in ExifInterface.ORIENTATION_TRANSPOSE..ExifInterface.ORIENTATION_ROTATE_270 &&
                orientation != ExifInterface.ORIENTATION_NORMAL
            inSampleSize = if (sideways) {
                sampleSize(bounds.outHeight, bounds.outWidth, kind)
            } else {
                sampleSize(bounds.outWidth, bounds.outHeight, kind)
            }
            // Wide-gamut photos (Display P3) are converted to the standard colour space here. The
            // encoder would otherwise write the original colour profile into the file.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
            }
        }
        val decoded = open()?.use { BitmapFactory.decodeStream(it, null, opts) }
            ?: throw CoreException("that file is not a picture Waypoint can read")
        val upright = upright(decoded, orientation)
        val shaped = fill(upright, kind)
        try {
            return compress(shaped, kind)
        } finally {
            if (shaped !== upright) shaped.recycle()
            if (upright !== decoded) upright.recycle()
            decoded.recycle()
        }
    }

    /** The longest side of the picture the crop screen works on. */
    private const val PREVIEW_MAX = 2048

    /**
     * The picture at [uri], upright and written again as a fresh JPEG of at most [PREVIEW_MAX]
     * pixels a side, for the crop screen (polish pass, stage 5). Like [recode], re-encoding
     * leaves none of the original file's data behind. This copy stays on the phone; [crop] cuts
     * the part chosen.
     */
    fun preview(context: Context, uri: Uri): ByteArray {
        val open = { context.contentResolver.openInputStream(uri) }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        val first = open() ?: throw CoreException("could not open that picture")
        first.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw CoreException("that file is not a picture Waypoint can read")
        }
        val orientation = orientationOf(open)
        val opts = BitmapFactory.Options().apply {
            var n = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (n * 2) >= PREVIEW_MAX) n *= 2
            inSampleSize = n
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
            }
        }
        val decoded = open()?.use { BitmapFactory.decodeStream(it, null, opts) }
            ?: throw CoreException("that file is not a picture Waypoint can read")
        val upright = upright(decoded, orientation)
        val long = maxOf(upright.width, upright.height)
        val sized = if (long > PREVIEW_MAX) {
            val k = PREVIEW_MAX.toDouble() / long
            Bitmap.createScaledBitmap(
                upright,
                maxOf(1, Math.round(upright.width * k).toInt()),
                maxOf(1, Math.round(upright.height * k).toInt()),
                true,
            )
        } else {
            upright
        }
        try {
            val out = ByteArrayOutputStream()
            if (!sized.compress(Bitmap.CompressFormat.JPEG, 90, out)) {
                throw CoreException("could not write the picture")
            }
            return withoutProfile(out.toByteArray())
        } finally {
            if (sized !== upright) sized.recycle()
            if (upright !== decoded) upright.recycle()
            decoded.recycle()
        }
    }

    /**
     * Cuts the part of [jpeg] (a [preview]) chosen on the crop screen and writes it as the photo
     * to keep and send: turned by [turns] quarter turns clockwise, then the rectangle [x], [y],
     * [w], [h] in fractions of the turned picture, scaled to [kind] and compressed as [recode]
     * does. A width or height of 0 keeps the middle, cut to shape.
     */
    fun crop(jpeg: ByteArray, kind: Kind, x: Double, y: Double, w: Double, h: Double, turns: Int): ByteArray {
        val middle = w <= 0 || h <= 0
        if (!middle && !(w <= 1.0001 && h <= 1.0001)) throw CoreException("bad crop")
        val opts = BitmapFactory.Options().apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
            }
        }
        val decoded = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, opts)
            ?: throw CoreException("that file is not a picture Waypoint can read")
        val q = ((turns % 4) + 4) % 4
        val turned = if (q == 0) {
            decoded
        } else {
            val m = Matrix().apply { postRotate(90f * q) }
            Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, m, true)
        }
        val r = if (middle) {
            cropRect(turned.width, turned.height, kind)
        } else {
            cropPixels(turned.width, turned.height, x, y, w, h)
        }
        val cut = Bitmap.createBitmap(turned, r[0], r[1], r[2], r[3])
        val sized = if (cut.width > kind.width) {
            Bitmap.createScaledBitmap(cut, kind.width, kind.height, true)
        } else {
            cut
        }
        try {
            return compress(sized, kind)
        } finally {
            if (sized !== cut) sized.recycle()
            if (cut !== turned) cut.recycle()
            if (turned !== decoded) turned.recycle()
            decoded.recycle()
        }
    }

    /** The crop in whole pixels, kept inside the picture and at least one pixel big. */
    internal fun cropPixels(width: Int, height: Int, x: Double, y: Double, w: Double, h: Double): IntArray {
        val cw = Math.round(w * width).toInt().coerceIn(1, width)
        val ch = Math.round(h * height).toInt().coerceIn(1, height)
        val cx = Math.round(x * width).toInt().coerceIn(0, width - cw)
        val cy = Math.round(y * height).toInt().coerceIn(0, height - ch)
        return intArrayOf(cx, cy, cw, ch)
    }

    /** The camera's turn for the picture, or normal when it cannot be read. */
    private fun orientationOf(open: () -> java.io.InputStream?): Int = open()?.use {
        try {
            ExifInterface(it).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (e: java.io.IOException) {
            ExifInterface.ORIENTATION_NORMAL
        }
    } ?: ExifInterface.ORIENTATION_NORMAL

    /** The largest power-of-two reduction that keeps the picture at least as big as the target. */
    internal fun sampleSize(w: Int, h: Int, kind: Kind): Int {
        var n = 1
        while (w / (n * 2) >= kind.width && h / (n * 2) >= kind.height) n *= 2
        return n
    }

    private fun upright(b: Bitmap, orientation: Int): Bitmap {
        val m = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> m.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> m.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> m.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> m.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> m.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { m.postRotate(90f); m.postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_TRANSVERSE -> { m.postRotate(270f); m.postScale(-1f, 1f) }
            else -> return b
        }
        return Bitmap.createBitmap(b, 0, 0, b.width, b.height, m, true)
    }

    /** Cuts the middle to the target shape and scales it to the target size. */
    internal fun cropRect(w: Int, h: Int, kind: Kind): IntArray {
        val target = kind.width.toDouble() / kind.height
        val have = w.toDouble() / h
        return if (have > target) {
            val cw = Math.round(h * target).toInt()
            intArrayOf((w - cw) / 2, 0, cw, h)
        } else {
            val ch = Math.round(w / target).toInt()
            intArrayOf(0, (h - ch) / 2, w, ch)
        }
    }

    private fun fill(b: Bitmap, kind: Kind): Bitmap {
        val r = cropRect(b.width, b.height, kind)
        val cut = Bitmap.createBitmap(b, r[0], r[1], r[2], r[3])
        // Never enlarge a small picture; the screen scales it.
        if (cut.width <= kind.width) return cut
        val scaled = Bitmap.createScaledBitmap(cut, kind.width, kind.height, true)
        if (scaled !== cut && cut !== b) cut.recycle()
        return scaled
    }

    /**
     * Removes the colour-profile block the encoder adds. It holds no personal data, but a picture
     * with nothing but picture data is what the server accepts, and an untagged picture is read
     * as standard colour (the picture was converted to it before it was written).
     */
    internal fun withoutProfile(jpeg: ByteArray): ByteArray {
        val out = ByteArrayOutputStream(jpeg.size)
        out.write(jpeg, 0, 2)
        var i = 2
        while (i + 4 <= jpeg.size && jpeg[i] == 0xFF.toByte()) {
            val code = jpeg[i + 1].toInt() and 0xFF
            if (code == 0xDA) break // the picture data follows; the rest is copied as it is
            val len = ((jpeg[i + 2].toInt() and 0xFF) shl 8) or (jpeg[i + 3].toInt() and 0xFF)
            val profile = code == 0xE2 && len >= 14 &&
                String(jpeg, i + 4, 11, Charsets.ISO_8859_1) == "ICC_PROFILE"
            if (!profile) out.write(jpeg, i, 2 + len)
            i += 2 + len
        }
        out.write(jpeg, i, jpeg.size - i)
        return out.toByteArray()
    }

    private fun compress(b: Bitmap, kind: Kind): ByteArray {
        for (q in qualities) {
            val out = ByteArrayOutputStream()
            if (!b.compress(Bitmap.CompressFormat.JPEG, q, out)) {
                throw CoreException("could not write the picture")
            }
            val plain = withoutProfile(out.toByteArray())
            if (plain.size <= kind.maxBytes) return plain
        }
        throw CoreException("that picture is too detailed to make small enough")
    }

    // ---- the copy kept on this phone, so the owner sees their photos even when none are on the server ----

    private fun file(context: Context, owner: String, kind: Kind): File {
        if (owner.isEmpty() || !owner.all { it.isLetterOrDigit() }) throw CoreException("bad owner")
        return File(File(context.filesDir, "profile"), "${owner}_${kind.name.lowercase()}.jpg")
    }

    fun load(context: Context, owner: String, kind: Kind): ByteArray? {
        val f = file(context, owner, kind)
        return if (f.isFile) f.readBytes() else null
    }

    fun store(context: Context, owner: String, kind: Kind, bytes: ByteArray) {
        val f = file(context, owner, kind)
        f.parentFile?.mkdirs()
        val tmp = File(f.parentFile, f.name + ".tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(f)) throw CoreException("could not save the picture")
    }

    fun remove(context: Context, owner: String, kind: Kind) {
        val f = file(context, owner, kind)
        if (f.exists() && !f.delete()) throw CoreException("could not remove the picture")
    }
}
