package org.waypoint.waypoint_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.SystemClock
import android.util.TypedValue
import android.widget.RemoteViews
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.remember
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.LocalSize
import androidx.glance.action.Action
import androidx.glance.action.clickable
import androidx.glance.appwidget.AndroidRemoteViews
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.action.actionStartService
import androidx.glance.appwidget.appWidgetBackground
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.semantics.contentDescription
import androidx.glance.semantics.semantics
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextAlign
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import org.waypoint.core.RecordingService

/*
 * Home-screen widgets (ADR 0015), written with Jetpack Glance: real text, Material 3 shapes, the
 * person's accent light and dark. Four of them: Quick start (and the recording, live), This week,
 * Last activity and Streak. Each is drawn at the exact size the home screen gives it, with a
 * layout per shape (WidgetSizes.shape) and every part sized to fill it (WidgetMetrics, tested at
 * every size a widget can be set to); the provider files stop resizing where no layout fits.
 * The numbers come from the app (widget_snapshot.dart); none of them shows where you went.
 */

// ---- shared pieces ----

private fun opens(ctx: Context, launch: String): Action = actionStartActivity(
    Intent(ctx, MainActivity::class.java)
        .putExtra(MainActivity.EXTRA_LAUNCH, launch)
        .putExtra(MainActivity.EXTRA_LAUNCH_KEY, LaunchTargets.key(ctx))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
)

/** Pause, Resume or Lap straight to the running recording, without opening the app. */
private fun control(ctx: Context, action: String, paused: Boolean? = null): Action {
    val i = Intent(ctx, RecordingService::class.java).setAction(action)
    if (paused != null) i.putExtra(RecordingService.EXTRA_PAUSED, paused)
    return actionStartService(i, isForegroundService = true)
}

private fun night(ctx: Context) =
    (ctx.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

/** The size this widget has now, in dp. */
private class Space(val w: Float, val h: Float) {
    val shape = WidgetSizes.shape(w, h)
}

@Composable
private fun space(): Space {
    val s = LocalSize.current
    return Space(s.width.value, s.height.value)
}

/**
 * Text size [size] (designed in sp at the standard text size), growing with the phone's text
 * size by at most 15 % so it never spills out of the layout it was sized for.
 */
@Composable
private fun scaled(size: Float): Float {
    val scale = LocalContext.current.resources.configuration.fontScale.coerceAtLeast(0.5f)
    return size * minOf(scale, 1.15f) / scale
}

/** The widget's card: the person's surface colour, the launcher's corner radius, padding inside. */
@Composable
private fun Card(pal: WidgetPalette, shape: WidgetShape, onClick: Action?, description: String?, content: @Composable () -> Unit) {
    var m = GlanceModifier.fillMaxSize().appWidgetBackground()
        .background(ImageProvider(R.drawable.widget_card), colorFilter = ColorFilter.tint(pal.background))
    if (Build.VERSION.SDK_INT >= 31) m = m.cornerRadius(android.R.dimen.system_app_widget_background_radius)
    if (onClick != null) m = m.clickable(onClick)
    if (description != null) m = m.semantics { contentDescription = description }
    Box(modifier = m.padding(WidgetMetrics.pad(shape).dp), contentAlignment = Alignment.Center) { content() }
}

@Composable
private fun Words(
    text: String,
    size: Float,
    color: ColorProvider,
    bold: Boolean = false,
    lines: Int = 1,
    align: TextAlign = TextAlign.Start,
    modifier: GlanceModifier = GlanceModifier,
) = Text(
    text = text,
    modifier = modifier,
    maxLines = lines,
    style = TextStyle(
        color = color,
        fontSize = scaled(size).sp,
        fontWeight = if (bold) FontWeight.Bold else FontWeight.Normal,
        textAlign = align,
    ),
)

@Composable
private fun Glyph(draw: WidgetDraw, code: Int, size: Float, color: ColorProvider, fill: Boolean = false) = Image(
    provider = ImageProvider(draw.glyph(code, fill, size)),
    contentDescription = null,
    modifier = GlanceModifier.size(size.dp),
    colorFilter = ColorFilter.tint(color),
)

/** A round button: [color] fill, centred content. */
@Composable
private fun Round(size: Float, color: ColorProvider, onClick: Action, description: String, content: @Composable () -> Unit) = Box(
    modifier = GlanceModifier.size(size.dp)
        .background(ImageProvider(R.drawable.widget_circle), colorFilter = ColorFilter.tint(color))
        .clickable(onClick)
        .semantics { contentDescription = description },
    contentAlignment = Alignment.Center,
) { content() }

/** The goal ring: the track, the part done in the accent, and [inside] in the middle. */
@Composable
private fun GoalRing(draw: WidgetDraw, pal: WidgetPalette, size: Float, fraction: Double, inside: @Composable () -> Unit) {
    val stroke = (size * 0.09f).coerceIn(4f, 12f)
    Box(modifier = GlanceModifier.size(size.dp), contentAlignment = Alignment.Center) {
        Image(ImageProvider(draw.ring(size, stroke, 1.0)), null, GlanceModifier.size(size.dp), colorFilter = ColorFilter.tint(pal.track))
        Image(ImageProvider(draw.ring(size, stroke, fraction)), null, GlanceModifier.size(size.dp), colorFilter = ColorFilter.tint(pal.primary))
        inside()
    }
}

/** The recording's time, counting by itself (no update needed each second). */
@Composable
private fun Clock(live: LiveModel, base: Long, pal: WidgetPalette, size: Float) {
    val ctx = LocalContext.current
    // Paused, the time stands still at what was recorded; running, it counts from when it started.
    val start = if (live.paused) SystemClock.elapsedRealtime() - live.elapsedMs else base
    val rv = RemoteViews(ctx.packageName, R.layout.widget_clock).apply {
        setChronometer(R.id.w_clock, start, null, !live.paused)
        setTextViewTextSize(R.id.w_clock, TypedValue.COMPLEX_UNIT_SP, scaled(size))
        if (Build.VERSION.SDK_INT >= 31) {
            setColorInt(R.id.w_clock, "setTextColor", pal.int("ink", false), pal.int("ink", true))
        } else {
            setTextColor(R.id.w_clock, pal.int("ink", night(ctx)))
        }
    }
    AndroidRemoteViews(remoteViews = rv)
}

private fun Float.cap(lo: Float, hi: Float) = coerceIn(lo, maxOf(lo, hi))

// ---- Quick start ----

class QuickStartGlance : GlanceAppWidget() {
    // The exact size, so every part can be sized to fill it.
    override val sizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val draw = WidgetDraw(context)
        provideContent {
            val v = WaypointWidgets.version.collectAsState().value
            val data = remember(v) { WidgetData(WaypointWidgets.snapshot(context)) }
            val live = remember(v) { WidgetData.live(WaypointWidgets.live) }
            if (live == null) QuickStart(context, data, draw) else Recording(context, data, live, WaypointWidgets.liveBase, draw)
        }
    }
}

/** What a bigger Quick start tells you under its button: the week and streak, then the last activity. */
private fun quickStats(d: WidgetData): List<String> = listOfNotNull(
    "This week ${d.week.big} ${d.week.unit}" + when (d.streak.weeks) {
        0 -> ""
        1 -> " · 1-week streak"
        else -> " · ${d.streak.weeks}-week streak"
    },
    d.last?.let { a ->
        val time = if (a.whenText == "Today" || a.whenText == "Yesterday") a.whenText.lowercase() else a.whenText
        "Last: ${a.name}, $time"
    },
)

@Composable
private fun QuickStart(ctx: Context, d: WidgetData, draw: WidgetDraw) {
    val pal = d.palette
    val sp = space()
    val m = WidgetMetrics.quick(sp.shape, sp.w, sp.h, d.sports.size)
    val go = d.first
    val start = opens(ctx, "start:${go.code}")
    val label = "Start ${go.label.lowercase()}"
    val others = d.sports.drop(1).take(m.others)
    val stats = quickStats(d).take(m.stats)
    val other: @Composable (SportButton) -> Unit = { o ->
        Round(m.other, pal.tonal, opens(ctx, "start:${o.code}"), "Start ${o.label.lowercase()}") {
            Glyph(draw, o.icon, m.other * 0.5f, pal.ink)
        }
    }
    Card(pal, sp.shape, null, null) {
        when (sp.shape) {
            WidgetShape.TINY -> Round(m.button, pal.primary, start, label) { Glyph(draw, go.icon, m.icon, pal.onPrimary) }
            WidgetShape.COLUMN -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                // A tall capsule when the column has room (fewer sports), else the circle.
                Box(
                    GlanceModifier.width(m.button.dp).height(m.buttonH.dp)
                        .background(ImageProvider(R.drawable.widget_pill), colorFilter = ColorFilter.tint(pal.primary))
                        .clickable(start)
                        .semantics { contentDescription = label },
                    contentAlignment = Alignment.Center,
                ) { Glyph(draw, go.icon, m.icon, pal.onPrimary) }
                Spacer(GlanceModifier.height(8.dp))
                Words(go.label, m.label, pal.ink, bold = true, align = TextAlign.Center)
                for (o in others) {
                    Spacer(GlanceModifier.height(8.dp))
                    other(o)
                }
            }
            WidgetShape.ROW -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    GlanceModifier.defaultWeight().height(m.button.dp)
                        .background(ImageProvider(R.drawable.widget_pill), colorFilter = ColorFilter.tint(pal.primary))
                        .clickable(start)
                        .semantics { contentDescription = label },
                    contentAlignment = Alignment.Center,
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Glyph(draw, go.icon, m.icon, pal.onPrimary)
                        Spacer(GlanceModifier.width(8.dp))
                        Words(label, m.label, pal.onPrimary, bold = true)
                    }
                }
                for (o in others) {
                    Spacer(GlanceModifier.width(8.dp))
                    other(o)
                }
            }
            WidgetShape.SQUARE -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                if (m.flank) {
                    // Wider than tall: a sport either side of Start.
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        others.getOrNull(0)?.let { other(it); Spacer(GlanceModifier.width(12.dp)) }
                        Round(m.button, pal.primary, start, label) { Glyph(draw, go.icon, m.icon, pal.onPrimary) }
                        others.getOrNull(1)?.let { Spacer(GlanceModifier.width(12.dp)); other(it) }
                    }
                } else {
                    Round(m.button, pal.primary, start, label) { Glyph(draw, go.icon, m.icon, pal.onPrimary) }
                }
                Spacer(GlanceModifier.height(8.dp))
                Words(label, m.label, pal.ink, bold = true, align = TextAlign.Center)
                if (!m.flank && others.isNotEmpty()) {
                    Spacer(GlanceModifier.height(8.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        others.forEachIndexed { i, o ->
                            if (i > 0) Spacer(GlanceModifier.width(10.dp))
                            other(o)
                        }
                    }
                }
                if (stats.isNotEmpty()) {
                    Spacer(GlanceModifier.height(6.dp))
                    for (s in stats) Words(s, m.statsSp, pal.muted, align = TextAlign.Center)
                }
            }
            WidgetShape.WIDE -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Round(m.button, pal.primary, start, label) { Glyph(draw, go.icon, m.icon, pal.onPrimary) }
                Spacer(GlanceModifier.width(16.dp))
                Column(GlanceModifier.defaultWeight()) {
                    Words(label, m.label, pal.ink, bold = true)
                    for (s in stats) Words(s, m.statsSp, pal.muted)
                    if (others.isNotEmpty()) {
                        Spacer(GlanceModifier.height(10.dp))
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            others.forEachIndexed { i, o ->
                                if (i > 0) Spacer(GlanceModifier.width(8.dp))
                                other(o)
                            }
                        }
                    }
                }
            }
        }
    }
}

/** Quick start while recording: the time, how far, and Pause or Resume, Lap, and Finish when paused. */
@Composable
private fun Recording(ctx: Context, d: WidgetData, live: LiveModel, base: Long, draw: WidgetDraw) {
    val pal = d.palette
    val sp = space()
    val p = WidgetMetrics.pad(sp.shape)
    val iw = sp.w - 2 * p
    val ih = sp.h - 2 * p
    val openApp = opens(ctx, "record:${live.sport}")
    val pause = control(ctx, RecordingService.ACTION_PAUSE, !live.paused)
    val pauseWords = if (live.paused) "Resume" else "Pause"
    val pauseIcon = if (live.paused) WidgetIcons.PLAY else WidgetIcons.PAUSE
    val pauseButton: @Composable (Float) -> Unit = { s ->
        Round(s, pal.primary, pause, pauseWords) { Glyph(draw, pauseIcon, s * 0.48f, pal.onPrimary, fill = true) }
    }
    // Finish only once paused, as in the app; until then, Lap.
    val second: @Composable (Float) -> Unit = { s ->
        if (live.paused) {
            Round(s, pal.tonal, opens(ctx, "finish"), "Finish") { Glyph(draw, WidgetIcons.FINISH, s * 0.48f, pal.ink) }
        } else {
            Round(s, pal.tonal, control(ctx, RecordingService.ACTION_LAP), "Lap") { Glyph(draw, WidgetIcons.LAP, s * 0.48f, pal.ink) }
        }
    }
    Card(pal, sp.shape, openApp, live.title) {
        when (sp.shape) {
            WidgetShape.TINY -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                val b = (minOf(iw, ih) * 0.6f).cap(32f, 60f)
                Clock(live, base, pal, (minOf(iw, ih) * 0.2f).cap(12f, 18f))
                Spacer(GlanceModifier.height(4.dp))
                pauseButton(b)
            }
            WidgetShape.COLUMN -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                val b = (iw * 0.7f).cap(36f, 64f)
                Words(live.title, 12f, pal.muted, align = TextAlign.Center)
                Clock(live, base, pal, (iw * 0.22f).cap(14f, 24f))
                Spacer(GlanceModifier.height(8.dp))
                pauseButton(b)
                Spacer(GlanceModifier.height(8.dp))
                second(b)
            }
            WidgetShape.ROW -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                val b = (ih * 0.75f).cap(36f, 72f)
                Column(GlanceModifier.defaultWeight()) {
                    Clock(live, base, pal, (ih * 0.32f).cap(18f, 34f))
                    Words(live.line, 12f, pal.muted)
                }
                pauseButton(b)
                Spacer(GlanceModifier.width(8.dp))
                second(b)
            }
            WidgetShape.SQUARE -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                val b = (ih * 0.32f).cap(40f, 80f)
                Words(live.title, 12f, pal.muted, align = TextAlign.Center)
                Clock(live, base, pal, (ih * 0.2f).cap(22f, 46f))
                Words(live.line, 11f, pal.muted, lines = 2, align = TextAlign.Center)
                Spacer(GlanceModifier.height(8.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    pauseButton(b)
                    Spacer(GlanceModifier.width(12.dp))
                    second(b)
                }
            }
            WidgetShape.WIDE -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                val b = (ih * 0.46f).cap(48f, 96f)
                Column(GlanceModifier.defaultWeight()) {
                    Words(live.title, 13f, pal.muted)
                    Clock(live, base, pal, (ih * 0.24f).cap(28f, 56f))
                    Words(live.line, 12f, pal.muted, lines = 2)
                }
                pauseButton(b)
                Spacer(GlanceModifier.width(12.dp))
                second(b)
            }
        }
    }
}

// ---- This week ----

class WeekGlance : GlanceAppWidget() {
    override val sizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val draw = WidgetDraw(context)
        provideContent {
            val v = WaypointWidgets.version.collectAsState().value
            Week(context, remember(v) { WidgetData(WaypointWidgets.snapshot(context)) }, draw)
        }
    }
}

@Composable
private fun Week(ctx: Context, d: WidgetData, draw: WidgetDraw) {
    val pal = d.palette
    val w = d.week
    val sp = space()
    val m = WidgetMetrics.week(sp.shape, sp.w, sp.h, w.goal != null, w.big.length)
    val said = "This week: ${w.big} ${w.unit}. ${w.goalText ?: w.line}"
    // Opens Your week (ADR 0022) over Progress.
    val number: @Composable () -> Unit = {
        Row(verticalAlignment = Alignment.Bottom) {
            Words(w.big, m.big, pal.ink, bold = true)
            Spacer(GlanceModifier.width(4.dp))
            Words(w.unit, m.unit, pal.muted, modifier = GlanceModifier.padding(bottom = (m.big * 0.14f).dp))
        }
    }
    Card(pal, sp.shape, opens(ctx, "week"), said) {
        when (sp.shape) {
            WidgetShape.TINY, WidgetShape.COLUMN -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Words(w.big, m.big, pal.ink, bold = true, align = TextAlign.Center)
                Words(w.unit, m.unit, pal.muted, align = TextAlign.Center)
            }
            WidgetShape.ROW -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                if (w.goal != null) {
                    GoalRing(draw, pal, m.ring, w.goal) {}
                    Spacer(GlanceModifier.width(12.dp))
                }
                Column(GlanceModifier.defaultWeight()) {
                    Words(w.big, m.big, pal.ink, bold = true)
                    Words(w.goalText ?: "${w.unit} · ${w.line}", m.small, pal.muted)
                }
                if (m.barsH > 0f) {
                    Spacer(GlanceModifier.width(10.dp))
                    DayBars(pal, w, m.barsH, m.barW, m.letters)
                }
            }
            WidgetShape.SQUARE -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                Words("This week", 12f, pal.muted, align = TextAlign.Center)
                Spacer(GlanceModifier.height(4.dp))
                if (w.goal != null) {
                    GoalRing(draw, pal, m.ring, w.goal) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Words(w.big, m.big, pal.ink, bold = true, align = TextAlign.Center)
                            Words(w.unit, m.unit, pal.muted, align = TextAlign.Center)
                        }
                    }
                } else {
                    Words(w.big, m.big, pal.ink, bold = true, align = TextAlign.Center)
                    Words(w.unit, m.unit, pal.muted, align = TextAlign.Center)
                    if (m.barsH > 0f) {
                        Spacer(GlanceModifier.height(8.dp))
                        DayBars(pal, w, m.barsH, m.barW, letters = false)
                    }
                }
                Spacer(GlanceModifier.height(4.dp))
                Words(w.goalText ?: w.line, m.small, pal.muted, align = TextAlign.Center)
            }
            WidgetShape.WIDE -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Column(GlanceModifier.defaultWeight()) {
                    Words("This week", 12f, pal.muted)
                    number()
                    Words(w.goalText ?: w.line, 12f, pal.muted)
                    Spacer(GlanceModifier.height(6.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Glyph(draw, WidgetIcons.FIRE, 15f, if (w.streakThisWeek) pal.flame else pal.muted, fill = w.streakThisWeek)
                        Spacer(GlanceModifier.width(4.dp))
                        Words(
                            when (w.streakWeeks) {
                                0 -> "Start a streak this week"
                                1 -> "1-week streak"
                                else -> "${w.streakWeeks}-week streak"
                            },
                            12f,
                            pal.ink,
                        )
                    }
                }
                Spacer(GlanceModifier.width(10.dp))
                DayBars(pal, w, m.barsH, m.barW, m.letters)
            }
        }
    }
}

/**
 * Seven bars, one per day in the person's week order, [tall] dp high: each a full-height track
 * filled from the bottom by that day's share of the week's biggest day, so an empty week still
 * reads as seven days (not as blank space). Today's track is tinted and its letter bold.
 * Seven children only: a Glance row holds at most ten, so the gaps are each day's own padding.
 */
@Composable
private fun DayBars(pal: WidgetPalette, w: WeekModel, tall: Float, barW: Float, letters: Boolean) {
    val heights = WidgetSizes.bars(w.perDay)
    Row(verticalAlignment = Alignment.Bottom) {
        for (i in 0 until 7) {
            val today = i == w.today
            Column(GlanceModifier.padding(horizontal = 2.5.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Box(
                    GlanceModifier.width(barW.dp).height(tall.dp).background(
                        ImageProvider(R.drawable.widget_pill),
                        colorFilter = ColorFilter.tint(if (today) pal.container else pal.track),
                    ),
                    contentAlignment = Alignment.BottomCenter,
                ) {
                    if (w.perDay[i] > 0) {
                        Box(
                            GlanceModifier.width(barW.dp).height((tall * heights[i]).coerceAtLeast(barW).dp)
                                .background(ImageProvider(R.drawable.widget_pill), colorFilter = ColorFilter.tint(pal.primary)),
                        ) {}
                    }
                }
                if (letters) {
                    Spacer(GlanceModifier.height(3.dp))
                    Words(w.letters[i], 10f, if (today) pal.ink else pal.muted, bold = today, align = TextAlign.Center)
                }
            }
        }
    }
}

// ---- Last activity ----

class LastGlance : GlanceAppWidget() {
    override val sizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val draw = WidgetDraw(context)
        provideContent {
            val v = WaypointWidgets.version.collectAsState().value
            Last(context, remember(v) { WidgetData(WaypointWidgets.snapshot(context)) }, draw)
        }
    }
}

@Composable
private fun Last(ctx: Context, d: WidgetData, draw: WidgetDraw) {
    val pal = d.palette
    val sp = space()
    val a = d.last
    if (a == null) {
        Card(pal, sp.shape, opens(ctx, "record:${d.first.code}"), "No activities yet") {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Words("No activities yet", 14f, pal.ink, bold = true, align = TextAlign.Center)
                Words("Record your first", 12f, pal.muted, align = TextAlign.Center)
            }
        }
        return
    }
    val m = WidgetMetrics.last(sp.shape, sp.w, sp.h, a.distance.length)
    val said = "Last activity: ${a.name}, ${a.distance}, ${a.whenText}"
    val badge: @Composable () -> Unit = {
        Box(
            GlanceModifier.size(m.badge.dp).background(ImageProvider(R.drawable.widget_circle), colorFilter = ColorFilter.tint(pal.container)),
            contentAlignment = Alignment.Center,
        ) { Glyph(draw, a.icon, m.badge * 0.52f, pal.onContainer) }
    }
    Card(pal, sp.shape, opens(ctx, "last"), said) {
        when (sp.shape) {
            WidgetShape.TINY, WidgetShape.COLUMN -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                badge()
                Words(a.distance, m.distance, pal.ink, bold = true, align = TextAlign.Center)
            }
            WidgetShape.ROW -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                badge()
                Spacer(GlanceModifier.width(12.dp))
                Column(GlanceModifier.defaultWeight()) {
                    Words(a.distance, m.distance, pal.ink, bold = true)
                    Words(a.whenText, m.small, pal.muted)
                }
                if (m.side) {
                    Spacer(GlanceModifier.width(10.dp))
                    Column(GlanceModifier.defaultWeight()) {
                        Words(a.name, m.name, pal.ink, bold = true)
                        if (a.detail.isNotEmpty()) Words(a.detail, m.small, pal.muted)
                    }
                }
            }
            WidgetShape.SQUARE -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    badge()
                    Spacer(GlanceModifier.width(8.dp))
                    Words(a.whenText, m.small, pal.muted, modifier = GlanceModifier.defaultWeight())
                }
                Spacer(GlanceModifier.height(6.dp))
                Words(a.name, m.name, pal.ink, bold = true)
                Words(a.distance, m.distance, pal.ink, bold = true)
                if (a.detail.isNotEmpty()) Words(a.detail, m.small, pal.muted)
            }
            WidgetShape.WIDE -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                badge()
                Spacer(GlanceModifier.width(14.dp))
                Column(GlanceModifier.defaultWeight()) {
                    Words("${a.name} · ${a.whenText}", m.small, pal.muted)
                    Words(a.distance, m.distance, pal.ink, bold = true)
                    if (a.detail.isNotEmpty()) Words(a.detail, m.small, pal.muted)
                }
            }
        }
    }
}

// ---- Streak ----

class StreakGlance : GlanceAppWidget() {
    override val sizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val draw = WidgetDraw(context)
        provideContent {
            val v = WaypointWidgets.version.collectAsState().value
            Streak(context, remember(v) { WidgetData(WaypointWidgets.snapshot(context)) }, draw)
        }
    }
}

@Composable
private fun Streak(ctx: Context, d: WidgetData, draw: WidgetDraw) {
    val pal = d.palette
    val s = d.streak
    val sp = space()
    val m = WidgetMetrics.streak(sp.shape, sp.w, sp.h, "${s.weeks}".length)
    // Lit when this week already counts; plain until then, so it reads as "still to do".
    val flame = if (s.thisWeek) pal.flame else pal.muted
    val weeks = if (s.weeks == 1) "1 week" else "${s.weeks} weeks"
    val said = "Streak: $weeks in a row" + if (s.thisWeek) ", this week done" else ""
    val message = s.message.ifEmpty { if (s.thisWeek) "This week counts" else "Keep it going this week" }
    val best = if (s.best > s.weeks) "Best ${s.best}" else if (s.thisWeek) "This week counts" else "Not yet this week"
    Card(pal, sp.shape, opens(ctx, "progress"), said) {
        when (sp.shape) {
            WidgetShape.TINY -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Glyph(draw, WidgetIcons.FIRE, m.flame, flame, fill = s.thisWeek)
                Words("${s.weeks}", m.number, pal.ink, bold = true, align = TextAlign.Center)
            }
            WidgetShape.ROW -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Glyph(draw, WidgetIcons.FIRE, m.flame, flame, fill = s.thisWeek)
                Spacer(GlanceModifier.width(12.dp))
                Column(GlanceModifier.defaultWeight()) {
                    Words(weeks, m.number, pal.ink, bold = true)
                    Words(message, m.small, pal.muted)
                }
            }
            WidgetShape.COLUMN, WidgetShape.SQUARE, WidgetShape.WIDE -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                Glyph(draw, WidgetIcons.FIRE, m.flame, flame, fill = s.thisWeek)
                Words("${s.weeks}", m.number, pal.ink, bold = true, align = TextAlign.Center)
                Words("week streak", m.small, pal.muted, align = TextAlign.Center)
                Words(best, m.small, pal.muted, align = TextAlign.Center)
            }
        }
    }
}

// ---- Training load ----

class LoadGlance : GlanceAppWidget() {
    override val sizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val draw = WidgetDraw(context)
        provideContent {
            val v = WaypointWidgets.version.collectAsState().value
            Load(context, remember(v) { WidgetData(WaypointWidgets.snapshot(context)) }, draw)
        }
    }
}

@Composable
private fun Load(ctx: Context, d: WidgetData, draw: WidgetDraw) {
    val pal = d.palette
    val l = d.load
    val sp = space()
    val m = WidgetMetrics.load(sp.shape, sp.w, sp.h, l.word.length)
    val said = if (l.learning) {
        "Training load: still settling"
    } else {
        "Training load: ${l.word}. Fitness ${l.fitness}, recent ${l.recent}, change ${l.changeText}."
    }
    // Fitness in the support green, recent in muted ink, on one scale, as in the app.
    val chart: @Composable () -> Unit = {
        if (m.sparkW > 0f && m.sparkH > 0f) {
            val top = (l.fit + l.tired).maxOrNull()?.coerceAtLeast(1f) ?: 1f
            Box(GlanceModifier.width(m.sparkW.dp).height(m.sparkH.dp)) {
                Image(ImageProvider(draw.sparkline(m.sparkW, m.sparkH, l.tired, top * 1.08f)), null, GlanceModifier.width(m.sparkW.dp).height(m.sparkH.dp), colorFilter = ColorFilter.tint(pal.muted))
                Image(ImageProvider(draw.sparkline(m.sparkW, m.sparkH, l.fit, top * 1.08f)), null, GlanceModifier.width(m.sparkW.dp).height(m.sparkH.dp), colorFilter = ColorFilter.tint(pal.positive))
            }
        }
    }
    val numbers: @Composable () -> Unit = {
        Row(GlanceModifier.fillMaxWidth()) {
            for ((name, value) in listOf("Fitness" to "${l.fitness}", "Recent" to "${l.recent}", "Change" to l.changeText)) {
                Column(GlanceModifier.defaultWeight()) {
                    Words(value, m.value, pal.ink, bold = true)
                    Words(name, m.label, pal.muted)
                }
            }
        }
    }
    Card(pal, sp.shape, opens(ctx, "load"), said) {
        when (sp.shape) {
            WidgetShape.TINY -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                // No change to show (settling or light): the dash, with the reason under it.
                Words(l.changeText, m.value, pal.ink, bold = true, align = TextAlign.Center)
                Words(if (l.learning) "Settling" else if (l.change == null) l.word else "Change", m.word, pal.muted, align = TextAlign.Center)
            }
            WidgetShape.COLUMN -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
                Words(l.word, m.word, pal.ink, bold = true, lines = m.wordLines, align = TextAlign.Center)
                Spacer(GlanceModifier.height(8.dp))
                chart()
                Spacer(GlanceModifier.height(8.dp))
                Words(l.changeText, m.value, pal.ink, bold = true, align = TextAlign.Center)
                Words("Change", m.label, pal.muted, align = TextAlign.Center)
            }
            WidgetShape.ROW -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Column(GlanceModifier.defaultWeight()) {
                    Words(l.word, m.word, pal.ink, bold = true)
                    Words("Fitness ${l.fitness} · Recent ${l.recent}", m.label, pal.muted)
                }
                if (m.sparkW > 0f) {
                    Spacer(GlanceModifier.width(10.dp))
                    chart()
                }
            }
            WidgetShape.SQUARE -> Column(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Words(l.word, m.word, pal.ink, bold = true)
                Spacer(GlanceModifier.height(8.dp))
                chart()
                Spacer(GlanceModifier.height(8.dp))
                numbers()
            }
            WidgetShape.WIDE -> Row(GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Column(GlanceModifier.defaultWeight()) {
                    Words(l.word, m.word, pal.ink, bold = true)
                    Spacer(GlanceModifier.height(8.dp))
                    numbers()
                }
                Spacer(GlanceModifier.width(12.dp))
                chart()
            }
        }
    }
}

// ---- receivers (the names the home screen already knows) ----

/**
 * The system's refresh (about hourly, widget_*_info.xml) redraws with the time now: a new week,
 * "Yesterday" for what was today, the streak's flame, even when the app has not been opened.
 */
abstract class WaypointReceiver : GlanceAppWidgetReceiver() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        WaypointWidgets.touch()
        super.onUpdate(context, appWidgetManager, appWidgetIds)
    }
}

class StartWidget : WaypointReceiver() {
    override val glanceAppWidget: GlanceAppWidget = QuickStartGlance()
}

class WeekWidget : WaypointReceiver() {
    override val glanceAppWidget: GlanceAppWidget = WeekGlance()
}

class LastWidget : WaypointReceiver() {
    override val glanceAppWidget: GlanceAppWidget = LastGlance()
}

class StreakWidget : WaypointReceiver() {
    override val glanceAppWidget: GlanceAppWidget = StreakGlance()
}

class LoadWidget : WaypointReceiver() {
    override val glanceAppWidget: GlanceAppWidget = LoadGlance()
}
