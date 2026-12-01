package org.waypoint.waypoint_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
import android.os.Build
import android.util.Base64
import org.json.JSONObject
import org.waypoint.core.coreCallObject
import java.io.File
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The automatic check for explicit photos (docs/design-content-check.md): shrinks a photo on
 * this phone to 320 × 320, padded with black at the right and bottom as NudeNet does, and asks
 * the core (ffi/src/content_api.rs). Nothing about the photo or the answer leaves the phone.
 *
 * What the check sees is made to match what people see (safety review 2026-11-17): the
 * orientation tag is applied (M5); flat borders are trimmed, the middle the Feed card shows is
 * checked as well, and long strips are checked in overlapping tiles (H2); a picture with
 * transparency is checked over black and over white (H3); videos are checked at frames spread
 * through them (H1). One "explicit" from any of these counts. A file that cannot be read, or any
 * failure while checking it (even running out of memory), answers `unreadable`: such a picture
 * is shown blurred, never plainly (M4). Only a model that cannot load ([ModelUnavailable]) lets
 * the picture show as before, so an older phone does not blur everything.
 */
object ContentCheck {
    private const val SIZE = 320
    private const val CLIP = 224
    /** The longest side a picture is decoded at for checking (tiles of long strips need more). */
    private const val MAX_DECODE = 2048
    private const val ASSETS = "flutter_assets/assets/models/"
    @Volatile private var loaded = false
    @Volatile private var violenceLoaded = false
    /** The violence model holds about 350 MB: it is let go two minutes after its last use. */
    private const val VIOLENCE_IDLE_MS = 120_000L
    private val unloader = java.util.concurrent.Executors.newSingleThreadScheduledExecutor()
    private var unload: java.util.concurrent.ScheduledFuture<*>? = null

    /** The answer for a picture that could not be read or checked: shown blurred. */
    private val UNREADABLE: Map<String, Any> = mapOf("unreadable" to true)

    /** A model could not be loaded on this phone: the check cannot run at all. */
    class ModelUnavailable(cause: Throwable) : Exception(cause.message ?: cause.javaClass.simpleName, cause)

    /**
     * The model file [name] in the app's own storage: copied from its assets on first use and
     * again after each app update, or [again] when a load failed (a damaged copy).
     */
    private fun file(context: Context, name: String, again: Boolean = false): File {
        val version = installVersion(context)
        return ModelFiles.ensure(File(context.filesDir, "models"), name, version, again) {
            context.assets.open(ASSETS + name)
        }
    }

    private fun installVersion(context: Context): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime.toString()
    } catch (e: Exception) {
        "0"
    }

    /** The install a model last failed to load for, per model: it is not copied again for it. */
    private val failedFor = mutableMapOf<String, String>()

    /**
     * Runs [step] with the model files, copying them afresh and trying once more if it fails. A
     * model that failed both times is not tried again until the app is updated, so each later
     * check does not copy it again (the violence model is about 100 MB; review LOW 2026-11-25).
     */
    private fun withModels(context: Context, model: String, step: (again: Boolean) -> Unit) {
        val version = installVersion(context)
        if (failedFor[model] == version) throw ModelUnavailable(IllegalStateException("$model failed to load"))
        try {
            step(false)
        } catch (first: Throwable) {
            try {
                step(true)
            } catch (t: Throwable) {
                failedFor[model] = version
                throw ModelUnavailable(t)
            }
        }
    }

    private fun load(context: Context) {
        if (loaded) return
        synchronized(this) {
            if (loaded) return
            withModels(context, "nudenet") { again ->
                coreCallObject("content_load", JSONObject().put("path", file(context, "nudenet-320n.onnx", again).absolutePath))
            }
            loaded = true
        }
    }

    private fun loadViolence(context: Context) {
        if (violenceLoaded) return
        synchronized(this) {
            if (violenceLoaded) return
            withModels(context, "violence") { again ->
                coreCallObject(
                    "content_load_violence",
                    JSONObject()
                        .put("path", file(context, "clip-violence.onnx", again).absolutePath)
                        .put("prompts", file(context, "clip-violence.prompts.json", again).absolutePath),
                )
            }
            violenceLoaded = true
        }
    }

    /** The orientation tag of the file at [path] (normal when it has none or cannot say). */
    private fun orientation(path: String): Int = try {
        ExifInterface(path).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
    } catch (t: Throwable) {
        ExifInterface.ORIENTATION_NORMAL
    }

    /**
     * The picture at [path], upright (its orientation tag applied, as the app shows it), decoded
     * with its short side at about [short] or more and its long side at most [MAX_DECODE]; null
     * when it cannot be read. Only the first frame of an animated file is read: the app shows
     * only that one too.
     */
    private fun decodeUpright(path: String, short: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val s = min(bounds.outWidth, bounds.outHeight)
        val l = max(bounds.outWidth, bounds.outHeight)
        var sample = 1
        while (s / (sample * 2) >= short) sample *= 2
        while (l / sample > MAX_DECODE) sample *= 2
        val bmp = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
        val up = PostMedia.upright(bmp, orientation(path))
        if (up !== bmp) bmp.recycle()
        return up
    }

    /** Whether any pixel of [b] is not fully opaque. */
    private fun transparent(b: Bitmap): Boolean {
        if (!b.hasAlpha()) return false
        val row = IntArray(b.width)
        for (y in 0 until b.height) {
            b.getPixels(row, 0, b.width, 0, y, b.width, 1)
            if (row.any { (it ushr 24) != 0xff }) return true
        }
        return false
    }

    /**
     * [b] as it can look on screen: as it is when opaque; over black and over white when it has
     * transparency (a picture can hide in its transparency and show only over a light page).
     */
    private fun backdrops(b: Bitmap): List<Bitmap> {
        if (!transparent(b)) return listOf(b)
        return listOf(Color.BLACK, Color.WHITE).map { colour ->
            Bitmap.createBitmap(b.width, b.height, Bitmap.Config.ARGB_8888).also {
                Canvas(it).apply {
                    drawColor(colour)
                    drawBitmap(b, 0f, 0f, null)
                }
            }
        }
    }

    /**
     * The parts of [b] to check (CheckViews.kt): without flat borders; for the nudity check the
     * middle the Feed card shows as well; and tiles along a long strip.
     */
    private fun views(b: Bitmap, card: Boolean): List<Rect> {
        val px = IntArray(b.width * b.height)
        b.getPixels(px, 0, b.width, 0, 0, b.width, b.height)
        val content = CheckViews.trim(px, b.width, b.height)
        return CheckViews.views(b.width, b.height, content, card).map { Rect(it[0], it[1], it[2], it[3]) }
    }

    private fun rgbOf(square: Bitmap, size: Int): ByteArray {
        val px = IntArray(size * size)
        square.getPixels(px, 0, size, 0, 0, size, size)
        val rgb = ByteArray(size * size * 3)
        for (i in px.indices) {
            val p = px[i]
            rgb[i * 3] = (p shr 16 and 0xff).toByte()
            rgb[i * 3 + 1] = (p shr 8 and 0xff).toByte()
            rgb[i * 3 + 2] = (p and 0xff).toByte()
        }
        return rgb
    }

    /** The nudity model on [src] of [b], shrunk to 320 on its long side and padded with black. */
    private fun nudityAt(b: Bitmap, src: Rect): Pair<Boolean, Double> {
        val scale = SIZE.toFloat() / max(src.width(), src.height())
        val square = Bitmap.createBitmap(SIZE, SIZE, Bitmap.Config.ARGB_8888)
        Canvas(square).apply {
            drawColor(Color.BLACK)
            drawBitmap(
                b,
                src,
                Rect(0, 0, max(1, (src.width() * scale).roundToInt()), max(1, (src.height() * scale).roundToInt())),
                Paint(Paint.FILTER_BITMAP_FLAG),
            )
        }
        val rgb = rgbOf(square, SIZE)
        square.recycle()
        val r = coreCallObject("content_nudity", JSONObject().put("rgb", Base64.encodeToString(rgb, Base64.NO_WRAP)))
        return r.getBoolean("explicit") to r.getDouble("score")
    }

    /** The violence model on [src] of [b]: its short side scaled to 224 and the middle square. */
    private fun violenceAt(b: Bitmap, src: Rect): Pair<Boolean, Double> {
        val scale = CLIP.toFloat() / min(src.width(), src.height())
        val w = (src.width() * scale).roundToInt()
        val h = (src.height() * scale).roundToInt()
        val square = Bitmap.createBitmap(CLIP, CLIP, Bitmap.Config.ARGB_8888)
        Canvas(square).drawBitmap(
            b,
            src,
            Rect((CLIP - w) / 2, (CLIP - h) / 2, (CLIP - w) / 2 + w, (CLIP - h) / 2 + h),
            Paint(Paint.FILTER_BITMAP_FLAG),
        )
        val rgb = rgbOf(square, CLIP)
        square.recycle()
        val r = coreCallObject("content_violence", JSONObject().put("rgb", Base64.encodeToString(rgb, Base64.NO_WRAP)))
        return r.getBoolean("violent") to r.getDouble("share")
    }

    /**
     * Runs [model] on every backdrop and view of [b] until one says yes. Returns whether one did
     * and the highest score seen.
     */
    private fun anyView(b: Bitmap, card: Boolean, model: (Bitmap, Rect) -> Pair<Boolean, Double>): Pair<Boolean, Double> {
        var best = 0.0
        for (shown in backdrops(b)) {
            try {
                for (v in views(shown, card)) {
                    if (v.width() <= 0 || v.height() <= 0) continue
                    val (yes, score) = model(shown, v)
                    best = max(best, score)
                    if (yes) return true to best
                }
            } finally {
                if (shown !== b) shown.recycle()
            }
        }
        return false to best
    }

    /**
     * `{violent, share}` for the photo at [path] (the violence and gore check, run only when
     * posting or reporting), or `{unreadable: true}` when it cannot be read or checked.
     */
    fun violence(context: Context, path: String): Map<String, Any> {
        val started = android.os.SystemClock.elapsedRealtime()
        synchronized(this) { unload?.cancel(false) }
        loadViolence(context)
        val result = try {
            val bmp = decodeUpright(path, CLIP)
            if (bmp == null) {
                UNREADABLE
            } else {
                try {
                    val (violent, share) = anyView(bmp, false, ::violenceAt)
                    mapOf("violent" to violent, "share" to share)
                } finally {
                    bmp.recycle()
                }
            }
        } catch (t: Throwable) {
            UNREADABLE
        }
        // Only how long it took, never anything about the photo or the answer.
        android.util.Log.i("WaypointContent", "violence checked in ${android.os.SystemClock.elapsedRealtime() - started} ms")
        scheduleUnload()
        return result
    }

    private fun scheduleUnload() = synchronized(this) {
        unload?.cancel(false)
        unload = unloader.schedule({
            synchronized(this) {
                coreCallObject("content_unload_violence", JSONObject())
                violenceLoaded = false
            }
        }, VIOLENCE_IDLE_MS, java.util.concurrent.TimeUnit.MILLISECONDS)
    }

    /** `{explicit, score}` for the photo at [path], or `{unreadable: true}` when it cannot be read or checked. */
    fun check(context: Context, path: String): Map<String, Any> {
        val started = android.os.SystemClock.elapsedRealtime()
        load(context)
        val result = try {
            val bmp = decodeUpright(path, SIZE)
            if (bmp == null) {
                UNREADABLE
            } else {
                try {
                    val (explicit, score) = anyView(bmp, true, ::nudityAt)
                    mapOf("explicit" to explicit, "score" to score)
                } finally {
                    bmp.recycle()
                }
            }
        } catch (t: Throwable) {
            UNREADABLE
        }
        // Only how long it took (to measure phones), never anything about the photo or the answer.
        android.util.Log.i("WaypointContent", "photo checked in ${android.os.SystemClock.elapsedRealtime() - started} ms")
        return result
    }

    /** The frame of [r] nearest [us] (decoded exactly, not the nearest key frame), at most 720 px. */
    private fun frameAt(r: MediaMetadataRetriever, us: Long): Bitmap? =
        if (Build.VERSION.SDK_INT >= 27) {
            r.getScaledFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST, 720, 720)
        } else {
            r.getFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST)
        }

    /**
     * Checks [count] frames spread evenly through the video at [path] (H1: a clip that opens on
     * something harmless is not let through), for nudity when [nudity] and for violence when
     * [violence], stopping at the first hit. `{found: "nudity" | "violence" | ""}`, or
     * `{unreadable: true}` when no frame can be read.
     */
    fun video(context: Context, path: String, count: Int, nudity: Boolean, violence: Boolean): Map<String, Any> {
        val started = android.os.SystemClock.elapsedRealtime()
        if (violence) synchronized(this) { unload?.cancel(false) }
        if (nudity) load(context)
        if (violence) loadViolence(context)
        val result = try {
            videoFrames(path, count.coerceIn(1, 12), nudity, violence)
        } catch (t: Throwable) {
            UNREADABLE
        }
        // Only how long it took, never anything about the video or the answer.
        android.util.Log.i("WaypointContent", "video checked in ${android.os.SystemClock.elapsedRealtime() - started} ms")
        if (violence) scheduleUnload()
        return result
    }

    private fun videoFrames(path: String, count: Int, nudity: Boolean, violence: Boolean): Map<String, Any> {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            val ms = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: return UNREADABLE
            if (ms <= 0) return UNREADABLE
            var read = 0
            for (i in 0 until count) {
                // The middle of each of [count] equal parts of the video.
                val f = frameAt(r, ms * 1000L * (2 * i + 1) / (2 * count)) ?: continue
                read++
                try {
                    if (nudity && anyView(f, true, ::nudityAt).first) return mapOf("found" to "nudity")
                    if (violence && anyView(f, false, ::violenceAt).first) return mapOf("found" to "violence")
                } finally {
                    f.recycle()
                }
            }
            return if (read == 0) UNREADABLE else mapOf("found" to "")
        } finally {
            r.release()
        }
    }
}
