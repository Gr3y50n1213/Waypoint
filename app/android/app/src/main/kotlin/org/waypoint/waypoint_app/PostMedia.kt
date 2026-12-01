package org.waypoint.waypoint_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorSpace
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.SecureRandom
import org.json.JSONObject
import org.waypoint.core.CoreException
import org.waypoint.core.coreCall

/**
 * Photos and videos for posts. Everything here happens on the phone before anything is sent:
 * photos become a fresh WebP at most 2048 px on the long side (no camera data, no location, no
 * colour profile); videos become 720p HEVC (H.264 on a phone with no HEVC encoder in hardware)
 * of at most one minute, and their location, camera and dates are blanked by the Rust core
 * (`media::scrub_mp4`). Sealing happens after this.
 */
object PostMedia {
    private const val LONG_EDGE = 2048
    private const val MAX_PHOTO = 3 * 1024 * 1024
    private const val SHORT_SIDE = 720
    // 720p on a phone screen stays sharp at these rates. Measured with hardware encoders (VMAF,
    // four Xiph 720p clips from easy to the hardest, 2026-11-16): HEVC at 1.4 Mbps looks the same
    // as H.264 at 1.6 Mbps, files 16-29% smaller; at 1.2 Mbps it looks visibly softer. Every
    // Android phone can play HEVC (the system has a decoder of its own as well as the phone's),
    // and so can iPhones.
    private const val H264_BITRATE = 1_600_000
    private const val HEVC_BITRATE = 1_400_000
    const val MAX_VIDEO_MS = 60_000L
    private val qualities = intArrayOf(86, 80, 74, 68, 60)

    /** Where prepared items live until their post is sent (not the cache: it must survive). */
    fun dir(context: Context): File = File(context.filesDir, "post-media").also { it.mkdirs() }

    private fun newName(ext: String): String {
        val b = ByteArray(12)
        SecureRandom().nextBytes(b)
        return b.joinToString("") { "%02x".format(it) } + ext
    }

    // ---- photos ----

    /** Reads a chosen photo and writes the WebP to send. Returns its file, width and height. */
    fun photo(context: Context, uri: Uri): Map<String, Any> {
        val open = { context.contentResolver.openInputStream(uri) }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        (open() ?: throw CoreException("could not open that photo")).use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw CoreException("that file is not a photo Waypoint can read")
        val orientation = open()?.use {
            try {
                ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
            } catch (e: java.io.IOException) {
                ExifInterface.ORIENTATION_NORMAL
            }
        } ?: ExifInterface.ORIENTATION_NORMAL
        val opts = BitmapFactory.Options().apply {
            var n = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (n * 2) >= LONG_EDGE) n *= 2
            inSampleSize = n
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
        }
        val decoded = open()?.use { BitmapFactory.decodeStream(it, null, opts) }
            ?: throw CoreException("that file is not a photo Waypoint can read")
        val upright = upright(decoded, orientation)
        val sized = fit(upright, LONG_EDGE)
        try {
            return writeWebp(context, sized)
        } finally {
            if (sized !== upright) sized.recycle()
            if (upright !== decoded) upright.recycle()
            decoded.recycle()
        }
    }

    /** A picture the app drew (the map picture of a route), as a WebP to send. */
    fun fromImage(context: Context, bytes: ByteArray): Map<String, Any> {
        val b = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: throw CoreException("could not read the picture")
        try {
            return writeWebp(context, b)
        } finally {
            b.recycle()
        }
    }

    /**
     * Writes the picture as WebP (phase E2: about a quarter to a third smaller than JPEG at the
     * same quality; every app version can show it). Only the picture is kept: any colour
     * profile, camera data or XMP chunk is dropped ([WebpChunks.pictureOnly]).
     */
    private fun writeWebp(context: Context, picture: Bitmap): Map<String, Any> {
        @Suppress("DEPRECATION")
        val format = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) Bitmap.CompressFormat.WEBP_LOSSY else Bitmap.CompressFormat.WEBP
        val b = opaque(picture)
        try {
            for (q in qualities) {
                val out = ByteArrayOutputStream()
                if (!b.compress(format, q, out)) throw CoreException("could not write the photo")
                val plain = WebpChunks.pictureOnly(out.toByteArray()) ?: throw CoreException("could not write the photo")
                if (plain.size <= MAX_PHOTO) {
                    val f = File(dir(context), newName(".webp"))
                    f.writeBytes(plain)
                    return mapOf("path" to f.absolutePath, "width" to b.width, "height" to b.height)
                }
            }
        } finally {
            if (b !== picture) b.recycle()
        }
        throw CoreException("that photo is too detailed to make small enough")
    }

    /**
     * [b] with any transparency laid over plain white, so no posted picture keeps any: a picture
     * hidden in its transparency would look different to the photo check than on a light page
     * (safety review 2026-11-17, H3). An opaque picture is returned as it is.
     */
    private fun opaque(b: Bitmap): Bitmap {
        if (!b.hasAlpha()) return b
        val flat = Bitmap.createBitmap(b.width, b.height, Bitmap.Config.ARGB_8888)
        Canvas(flat).apply {
            drawColor(Color.WHITE)
            drawBitmap(b, 0f, 0f, null)
        }
        flat.setHasAlpha(false)
        return flat
    }

    private fun fit(b: Bitmap, longEdge: Int): Bitmap {
        val long = maxOf(b.width, b.height)
        if (long <= longEdge) return b
        val s = longEdge.toDouble() / long
        return Bitmap.createScaledBitmap(b, Math.round(b.width * s).toInt(), Math.round(b.height * s).toInt(), true)
    }

    /** [b] turned as its orientation tag says (the photo check uses this too). */
    internal fun upright(b: Bitmap, orientation: Int): Bitmap {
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

    // ---- videos ----

    /** Length and upright size of a chosen video. */
    fun videoInfo(context: Context, uri: Uri): Map<String, Any> {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(context, uri)
            val ms = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
                ?: throw CoreException("that video cannot be read")
            var w = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            var h = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            if (rot == 90 || rot == 270) { val t = w; w = h; h = t }
            if (w <= 0 || h <= 0) throw CoreException("that video cannot be read")
            return mapOf("uri" to uri.toString(), "durationMs" to ms, "width" to w, "height" to h)
        } finally {
            r.release()
        }
    }

    /** Small pictures along a video (for choosing which minute to keep). */
    fun frames(context: Context, uri: Uri, startMs: Long, endMs: Long, count: Int, height: Int): List<ByteArray> {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(context, uri)
            val out = ArrayList<ByteArray>()
            for (i in 0 until count) {
                val t = startMs + (endMs - startMs) * i / maxOf(1, count - 1)
                val f = frameAt(r, t * 1000, height) ?: continue
                val bytes = ByteArrayOutputStream()
                f.compress(Bitmap.CompressFormat.JPEG, 70, bytes)
                f.recycle()
                out.add(bytes.toByteArray())
            }
            return out
        } finally {
            r.release()
        }
    }

    private fun frameAt(r: MediaMetadataRetriever, us: Long, height: Int): Bitmap? {
        val f = r.getFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST_SYNC) ?: return null
        if (f.height <= height) return f
        val s = height.toDouble() / f.height
        val scaled = Bitmap.createScaledBitmap(f, maxOf(1, Math.round(f.width * s).toInt()), height, true)
        if (scaled !== f) f.recycle()
        return scaled
    }

    /**
     * Whether this phone has an HEVC encoder in hardware that takes [width] x [height]. The
     * software one Android ships is slow and gives a worse picture at the same size, so a phone
     * with only that one makes H.264 instead.
     */
    private fun hevcInHardware(width: Int, height: Int): Boolean = try {
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.any { info ->
            info.isEncoder && !isSoftware(info) &&
                info.supportedTypes.any { it.equals(MimeTypes.VIDEO_H265, ignoreCase = true) } &&
                info.getCapabilitiesForType(MimeTypes.VIDEO_H265).videoCapabilities
                    ?.let { it.isSizeSupported(width, height) || it.isSizeSupported(height, width) } == true
        }
    } catch (e: Exception) {
        false
    }

    private fun isSoftware(info: MediaCodecInfo): Boolean {
        if (Build.VERSION.SDK_INT >= 29) return info.isSoftwareOnly || !info.isHardwareAccelerated
        val n = info.name.lowercase()
        return n.startsWith("omx.google.") || n.startsWith("c2.android.") || ".sw." in n
    }

    /**
     * Makes the video to send: [startMs] to [endMs] (at most a minute), 720p on its short side
     * (never enlarged), HEVC (or H.264, see [hevcInHardware]) and AAC, then blanks its location,
     * camera and dates. An HEVC export that fails is made again in H.264 once. Calls [done] on
     * the main thread with the file, its size, length and a still for the Feed, or [failed].
     */
    fun prepareVideo(
        context: Context,
        uri: Uri,
        startMs: Long,
        endMs: Long,
        done: (Map<String, Any>) -> Unit,
        failed: (String) -> Unit,
    ) {
        val info = try { videoInfo(context, uri) } catch (e: CoreException) { failed(e.message ?: "that video cannot be read"); return }
        val end = minOf(endMs, startMs + MAX_VIDEO_MS, info["durationMs"] as Long)
        if (end <= startMs) { failed("choose a part of the video to keep"); return }
        val w = info["width"] as Int
        val h = info["height"] as Int
        val short = minOf(SHORT_SIDE, minOf(w, h))
        val out = File(dir(context), newName(".mp4"))
        val item = MediaItem.Builder()
            .setUri(uri)
            .setClippingConfiguration(
                MediaItem.ClippingConfiguration.Builder().setStartPositionMs(startMs).setEndPositionMs(end).build(),
            )
            .build()
        val edited = EditedMediaItem.Builder(item)
            .setEffects(Effects(listOf(), listOf(Presentation.createForShortSide(short))))
            .build()
        val main = Handler(Looper.getMainLooper())
        val outW = if (w <= h) short else Math.round(w.toDouble() * short / h).toInt()
        val outH = if (w <= h) Math.round(h.toDouble() * short / w).toInt() else short
        val hevc = hevcInHardware(outW, outH)
        fun export(mime: String) {
            val bitrate = if (mime == MimeTypes.VIDEO_H265) HEVC_BITRATE else H264_BITRATE
            val transformer = Transformer.Builder(context)
                .setVideoMimeType(mime)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(
                    DefaultEncoderFactory.Builder(context)
                        .setRequestedVideoEncoderSettings(VideoEncoderSettings.Builder().setBitrate(bitrate).build())
                        .build(),
                )
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                        Thread {
                            try {
                                // Location, camera model and dates, blanked in place by the core.
                                coreCall("account_media_scrub_mp4", JSONObject().put("path", out.absolutePath))
                                val still = still(context, out)
                                val result = mapOf(
                                    "path" to out.absolutePath,
                                    "durationMs" to (end - startMs),
                                    "width" to outW,
                                    "height" to outH,
                                    "poster" to still,
                                )
                                main.post { done(result) }
                            } catch (e: Exception) {
                                out.delete()
                                main.post { failed(e.message ?: "the video could not be prepared") }
                            }
                        }.start()
                    }

                    override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                        out.delete()
                        if (mime == MimeTypes.VIDEO_H265) {
                            // An encoder that said yes and then could not: H.264 always works.
                            main.post { export(MimeTypes.VIDEO_H264) }
                        } else {
                            failed("the video could not be prepared (${exportException.errorCodeName})")
                        }
                    }
                })
                .build()
            transformer.start(edited, out.absolutePath)
        }
        main.post { export(if (hevc) MimeTypes.VIDEO_H265 else MimeTypes.VIDEO_H264) }
    }

    /** The first picture of a prepared video, as the still shown before it plays. */
    private fun still(context: Context, video: File): String {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(video.absolutePath)
            val f = r.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC) ?: throw CoreException("no picture in the video")
            try {
                return writeWebp(context, f)["path"] as String
            } finally {
                f.recycle()
            }
        } finally {
            r.release()
        }
    }

    /** Deletes prepared files no post needs any more. [keep] are the paths still waiting. */
    fun clean(context: Context, keep: Set<String>, olderThanMs: Long) {
        val now = System.currentTimeMillis()
        dir(context).listFiles()?.forEach {
            if (it.absolutePath !in keep && now - it.lastModified() > olderThanMs) it.delete()
        }
    }
}
