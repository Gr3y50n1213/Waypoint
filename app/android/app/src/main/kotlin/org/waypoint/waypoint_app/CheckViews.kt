package org.waypoint.waypoint_app

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Which parts of a picture the photo check looks at (ContentCheck.kt; safety review 2026-11-17,
 * H2). Plain arithmetic on pixel boxes, `[left, top, right, bottom]`, so it is tested off the
 * phone (CheckViewsTest).
 */
object CheckViews {
    /** Colour difference (per channel) still counted as the same colour of a flat border. */
    private const val FLAT = 10

    private fun near(a: Int, b: Int): Boolean =
        abs((a shr 16 and 0xff) - (b shr 16 and 0xff)) <= FLAT &&
            abs((a shr 8 and 0xff) - (b shr 8 and 0xff)) <= FLAT &&
            abs((a and 0xff) - (b and 0xff)) <= FLAT

    /**
     * The box of the [w] × [h] picture [px] (ARGB, row by row) without its flat borders: rows
     * and columns of one colour at its edges. Never trims below a tenth of either side.
     */
    fun trim(px: IntArray, w: Int, h: Int): IntArray {
        val minW = max(1, min(w, max(8, w / 10)))
        val minH = max(1, min(h, max(8, h / 10)))
        var top = 0
        var bottom = h
        var left = 0
        var right = w
        fun rowFlat(y: Int, ref: Int) = (left until right).all { near(px[y * w + it], ref) }
        fun colFlat(x: Int, ref: Int) = (top until bottom).all { near(px[it * w + x], ref) }
        val refTop = px[0]
        while (bottom - top > minH && rowFlat(top, refTop)) top++
        val refBottom = px[(h - 1) * w]
        while (bottom - top > minH && rowFlat(bottom - 1, refBottom)) bottom--
        val refLeft = px[top * w]
        while (right - left > minW && colFlat(left, refLeft)) left++
        val refRight = px[top * w + w - 1]
        while (right - left > minW && colFlat(right - 1, refRight)) right--
        return intArrayOf(left, top, right, bottom)
    }

    /**
     * The boxes to check in a [w] × [h] picture whose content (without flat borders) is
     * [content], in order:
     * - the content, when the borders take a tenth or more of a side; else the whole picture;
     * - with [card], the middle the Feed card shows (the picture's shape kept between 4:5 and
     *   16:9, as `frameAspect` in media_widgets.dart), when that crops a tenth or more;
     * - for content more than twice as long as it is wide, three or four overlapping tiles
     *   along it (squares, or longer when needed to cover it with four), so a strip or collage
     *   is not checked as one tiny square.
     */
    fun views(w: Int, h: Int, content: IntArray, card: Boolean): List<IntArray> {
        val cw = content[2] - content[0]
        val ch = content[3] - content[1]
        val main = if (cw < w * 0.9 || ch < h * 0.9) content else intArrayOf(0, 0, w, h)
        val out = mutableListOf(main)
        if (card) {
            val aspect = w.toFloat() / h
            val shown = aspect.coerceIn(0.8f, 16f / 9f)
            if (shown / aspect < 0.9f || aspect / shown < 0.9f) {
                out += if (aspect > shown) {
                    val sw = (h * shown).roundToInt()
                    intArrayOf((w - sw) / 2, 0, (w - sw) / 2 + sw, h)
                } else {
                    val sh = (w / shown).roundToInt()
                    intArrayOf(0, (h - sh) / 2, w, (h - sh) / 2 + sh)
                }
            }
        }
        val mw = main[2] - main[0]
        val mh = main[3] - main[1]
        val long = max(mw, mh)
        val short = min(mw, mh)
        if (short > 0 && long > 2 * short) {
            val tile = max(short, long / 3)
            val n = if (long > 3 * short) 4 else 3
            for (i in 0 until n) {
                val start = (long - tile) * i / (n - 1)
                out += if (mw >= mh) {
                    intArrayOf(main[0] + start, main[1], main[0] + start + tile, main[3])
                } else {
                    intArrayOf(main[0], main[1] + start, main[2], main[1] + start + tile)
                }
            }
        }
        return out
    }
}
