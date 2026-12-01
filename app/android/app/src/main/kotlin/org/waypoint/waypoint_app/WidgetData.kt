package org.waypoint.waypoint_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.util.LruCache
import androidx.compose.ui.graphics.Color
import androidx.glance.color.ColorProvider
import androidx.glance.unit.ColorProvider
import org.json.JSONObject
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Reads the snapshot the app saves (widget_snapshot.dart) into the widgets' models, with the
 * person's accent colours for light and dark. Before the app has saved one, sensible defaults.
 */
internal class WidgetData(private val s: JSONObject?) {
    val unit: String = s?.optString("unit")?.ifEmpty { null } ?: "km"

    val palette = WidgetPalette(
        s?.optJSONObject("palette")?.optJSONObject("light"),
        s?.optJSONObject("palette")?.optJSONObject("dark"),
    )

    val sports: List<SportButton> = run {
        val a = s?.optJSONArray("sports")
        val out = mutableListOf<SportButton>()
        if (a != null) {
            for (i in 0 until a.length()) {
                val o = a.optJSONObject(i) ?: continue
                out.add(SportButton(o.optInt("code"), o.optString("label", "Run"), o.optInt("icon", WidgetIcons.PLAY)))
            }
        }
        // Before the app has saved anything: the first three sports, as the app lists them.
        out.ifEmpty { WidgetIcons.FIRST_SPORTS }
    }

    /** The sport the Quick start button begins: the first in the row (the app keeps it steady). */
    val first: SportButton get() = sports.first()

    val streak: StreakModel = run {
        val st = s?.optJSONObject("streak")
        StreakModel(
            weeks = st?.optInt("weeks") ?: 0,
            best = st?.optInt("best") ?: 0,
            thisWeek = (st?.optBoolean("this_week") ?: false) && weekIsCurrent(),
            message = st?.optString("message").orEmpty(),
        )
    }

    private fun weekIsCurrent(): Boolean = WaypointWidgets.current(s?.optJSONObject("week"))

    val week: WeekModel = run {
        val w = s?.optJSONObject("week")
        val lettersJson = w?.optJSONArray("letters")
        val letters = if (lettersJson != null && lettersJson.length() == 7) {
            (0 until 7).map { lettersJson.optString(it) }
        } else {
            WeekModel.DEFAULT_LETTERS
        }
        val startMs = w?.optLong("start_ms") ?: 0L
        // Days since the week began, by the calendar (not 24-hour steps, which a clock change breaks).
        val today = if (startMs > 0) {
            val zone = java.time.ZoneId.systemDefault()
            java.time.temporal.ChronoUnit.DAYS.between(
                java.time.Instant.ofEpochMilli(startMs).atZone(zone).toLocalDate(),
                java.time.LocalDate.now(zone),
            ).toInt().coerceIn(0, 6)
        } else {
            0
        }
        if (w == null || !weekIsCurrent()) {
            WeekModel.fresh(unit, letters, today, streak.weeks)
        } else {
            val per = w.optJSONArray("per_day")
            WeekModel(
                big = w.optString("big", "0"),
                unit = w.optString("unit", unit),
                line = w.optString("line"),
                goal = if (w.isNull("goal_fraction")) null else w.optDouble("goal_fraction").takeIf { it.isFinite() },
                goalText = if (w.isNull("goal_text")) null else w.optString("goal_text"),
                perDay = (0 until 7).map { per?.optDouble(it, 0.0) ?: 0.0 },
                today = w.optInt("today", today).coerceIn(0, 6),
                letters = letters,
                streakWeeks = streak.weeks,
                streakThisWeek = streak.thisWeek,
            )
        }
    }

    val load: LoadModel = run {
        val l = s?.optJSONObject("load")
        fun list(key: String): List<Float> {
            val a = l?.optJSONArray(key) ?: return emptyList()
            return (0 until a.length()).map { a.optDouble(it, 0.0).toFloat() }
        }
        LoadModel(
            word = l?.optString("word")?.ifEmpty { null } ?: "Still settling",
            learning = l?.optBoolean("learning", true) ?: true,
            fitness = l?.optInt("fitness") ?: 0,
            recent = l?.optInt("recent") ?: 0,
            change = if (l == null || l.isNull("change")) null else l.optInt("change"),
            fit = list("fit"),
            tired = list("tired"),
        )
    }

    val last: LastModel? = s?.optJSONObject("last")?.let { a ->
        LastModel(
            name = a.optString("name"),
            sport = a.optString("sport"),
            icon = a.optInt("icon", WidgetIcons.ACTIVITIES),
            whenText = WidgetSizes.ago(a.optLong("start_ms", 0L), java.time.LocalDate.now(), java.time.ZoneId.systemDefault())
                ?: a.optString("when"),
            distance = a.optString("distance"),
            detail = a.optString("detail"),
        )
    }

    companion object {
        fun live(o: JSONObject?): LiveModel? = o?.let {
            LiveModel(
                sport = it.optInt("sport"),
                title = it.optString("title", "Recording"),
                paused = it.optBoolean("paused"),
                elapsedMs = it.optLong("elapsed_ms"),
                line = it.optString("line"),
            )
        }
    }
}

/** The person's accent colours, each light and dark, so the widget follows the phone's theme. */
internal class WidgetPalette(private val light: JSONObject?, private val dark: JSONObject?) {
    fun int(key: String, night: Boolean): Int {
        val p = if (night) dark else light
        return if (p != null && p.has(key)) p.getInt(key) else (if (night) DARK else LIGHT)[key] ?: 0xFF888888.toInt()
    }

    fun color(key: String): ColorProvider = ColorProvider(day = Color(int(key, false)), night = Color(int(key, true)))

    val background get() = color("s1")
    val tonal get() = color("s2")
    val track get() = color("s3")
    val ink get() = color("ink")
    val muted get() = color("mut")
    val primary get() = color("p")
    val onPrimary get() = color("onp")
    val container get() = color("pc")
    val onContainer get() = color("onpc")
    val flame get() = color("fl")
    val positive get() = color("pos")

    private companion object {
        // Waypoint's own moss accent, for before the app has saved the person's colours.
        val LIGHT = mapOf(
            "p" to 0xFF327659.toInt(), "onp" to 0xFFFFFFFF.toInt(), "pc" to 0xFFCDE8D6.toInt(),
            "onpc" to 0xFF0B2A17.toInt(), "s1" to 0xFFFFFFFF.toInt(), "s2" to 0xFFEDF1EC.toInt(),
            "s3" to 0xFFDCE3DA.toInt(), "ink" to 0xFF151915.toInt(), "mut" to 0xFF5B635A.toInt(),
            "fl" to 0xFFE8590C.toInt(), "pos" to 0xFF2E7D4F.toInt(),
        )
        val DARK = mapOf(
            "p" to 0xFF8BC6AC.toInt(), "onp" to 0xFF0B2A17.toInt(), "pc" to 0xFF1F3D2C.toInt(),
            "onpc" to 0xFFCDE8D6.toInt(), "s1" to 0xFF151915.toInt(), "s2" to 0xFF1E231E.toInt(),
            "s3" to 0xFF2A302A.toInt(), "ink" to 0xFFE8ECE7.toInt(), "mut" to 0xFF9AA39A.toInt(),
            "fl" to 0xFFFF8A3D.toInt(), "pos" to 0xFF8FD19E.toInt(),
        )
    }
}

/**
 * Pictures the widgets need that text cannot be: Phosphor icons (the app's icon font, drawn
 * white and tinted by the widget, so they follow light and dark) and the goal ring.
 */
internal class WidgetDraw(private val ctx: Context) {
    private val density = ctx.resources.displayMetrics.density

    private fun px(dp: Float) = max(1, (dp * density).roundToInt())

    /**
     * Sport icons (from 0xF200): Material Symbols and ours, solid silhouettes, in the app's
     * regular weight. Drawn a little smaller than line icons: at full size they looked too
     * heavy on a widget, and the light weight too thin (owner, 2026-11-12).
     */
    private fun isSport(code: Int) = code in 0xF200..0xF2FF

    private fun faceFor(code: Int, fill: Boolean): Typeface =
        if (isSport(code)) sportFace() else face(fill)

    private fun sportFace(): Typeface = gears.getOrPut(false) {
        try {
            Typeface.createFromAsset(ctx.assets, "flutter_assets/assets/fonts/WaypointSport.ttf")
        } catch (_: Exception) {
            Typeface.DEFAULT
        }
    }

    private fun face(fill: Boolean): Typeface = faces.getOrPut(fill) {
        try {
            Typeface.createFromAsset(ctx.assets, "flutter_assets/assets/fonts/${if (fill) "Phosphor-Fill" else "Phosphor"}.ttf")
        } catch (_: Exception) {
            Typeface.DEFAULT
        }
    }

    /** The icon [code], white, [sizeDp] square. */
    fun glyph(code: Int, fill: Boolean, sizeDp: Float): Bitmap {
        val n = px(sizeDp)
        val key = "g$code-$fill-$n"
        cache.get(key)?.let { return it }
        val b = Bitmap.createBitmap(n, n, Bitmap.Config.ARGB_8888)
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFFFFFFFF.toInt()
            typeface = faceFor(code, fill)
            textSize = n.toFloat() * if (isSport(code)) 0.84f else 1f
            textAlign = Paint.Align.CENTER
        }
        val fm = p.fontMetrics
        Canvas(b).drawText(String(Character.toChars(code)), n / 2f, n / 2f - (fm.ascent + fm.descent) / 2f, p)
        cache.put(key, b)
        return b
    }

    /** A white ring [sizeDp] across: the part done ([fraction], from the top, clockwise). 1 is whole. */
    fun ring(sizeDp: Float, strokeDp: Float, fraction: Double): Bitmap {
        val n = px(sizeDp)
        val f = fraction.coerceIn(0.0, 1.0)
        val key = "r$n-${px(strokeDp)}-${(f * 200).roundToInt()}"
        cache.get(key)?.let { return it }
        val b = Bitmap.createBitmap(n, n, Bitmap.Config.ARGB_8888)
        if (f > 0.0) {
            val stroke = strokeDp * density
            val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = 0xFFFFFFFF.toInt()
                style = Paint.Style.STROKE
                strokeWidth = stroke
                strokeCap = if (f >= 1.0) Paint.Cap.BUTT else Paint.Cap.ROUND
            }
            val r = RectF(stroke / 2, stroke / 2, n - stroke / 2, n - stroke / 2)
            Canvas(b).drawArc(r, -90f, (360 * f).toFloat(), false, p)
        }
        cache.put(key, b)
        return b
    }

    /**
     * A white line through [values] (oldest first) [wDp] by [hDp], scaled to [top] (so two lines
     * share one scale); the widget tints it.
     */
    fun sparkline(wDp: Float, hDp: Float, values: List<Float>, top: Float): Bitmap {
        val w = px(wDp)
        val h = px(hDp)
        val b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        if (values.size < 2 || top <= 0f) return b
        val stroke = 2.5f * density
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFFFFFFFF.toInt()
            style = Paint.Style.STROKE
            strokeWidth = stroke
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        val path = android.graphics.Path()
        val usable = h - stroke * 2
        values.forEachIndexed { i, v ->
            val x = stroke + (w - 2 * stroke) * i / (values.size - 1)
            val y = h - stroke - usable * (v / top).coerceIn(0f, 1f)
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        Canvas(b).drawPath(path, p)
        return b
    }

    private companion object {
        val faces = java.util.concurrent.ConcurrentHashMap<Boolean, Typeface>()
        val gears = java.util.concurrent.ConcurrentHashMap<Boolean, Typeface>()

        // Small pictures, drawn once and reused while the app runs (about 4 MB at most).
        val cache = object : LruCache<String, Bitmap>(4 * 1024 * 1024) {
            override fun sizeOf(key: String, value: Bitmap) = value.byteCount
        }
    }
}
