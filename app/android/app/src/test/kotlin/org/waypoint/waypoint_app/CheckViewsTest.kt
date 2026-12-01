package org.waypoint.waypoint_app

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CheckViewsTest {
    private val white = 0xFFFFFFFF.toInt()
    private val dark = 0xFF202020.toInt()

    /** A [w] × [h] white picture with a dark box at [box] (left, top, right, bottom). */
    private fun framed(w: Int, h: Int, box: IntArray): IntArray = IntArray(w * h) { i ->
        val x = i % w
        val y = i / w
        if (x >= box[0] && x < box[2] && y >= box[1] && y < box[3]) dark + (x % 3) else white
    }

    @Test
    fun aWideBorderIsTrimmedAwaySoTheSmallPictureInsideIsCheckedAtSize() {
        val box = intArrayOf(40, 30, 60, 50)
        val px = framed(100, 80, box)
        val content = CheckViews.trim(px, 100, 80)
        assertArrayEquals(box, content)
        val views = CheckViews.views(100, 80, content, card = false)
        assertArrayEquals("the content, not the whole picture", box, views.first())
    }

    @Test
    fun aPhotoWithoutBordersIsCheckedWholeAndOnlyOnce() {
        val px = IntArray(400 * 300) { 0xFF000000.toInt() or ((it * 40503) and 0xFFFFFF) }
        val content = CheckViews.trim(px, 400, 300)
        val views = CheckViews.views(400, 300, content, card = true)
        assertEquals(1, views.size)
        assertArrayEquals(intArrayOf(0, 0, 400, 300), views[0])
    }

    @Test
    fun aTallScreenshotAlsoHasTheMiddleTheCardShowsChecked() {
        // 9:16 is cropped to 4:5 by the card: its middle is checked as well.
        val views = CheckViews.views(900, 1600, intArrayOf(0, 0, 900, 1600), card = true)
        assertEquals(2, views.size)
        assertArrayEquals(intArrayOf(0, 237, 900, 1362), views[1])
        // The violence check takes the middle square itself: no card crop.
        assertEquals(1, CheckViews.views(900, 1600, intArrayOf(0, 0, 900, 1600), card = false).size)
    }

    @Test
    fun aLongStripIsCheckedInOverlappingTilesThatCoverItAll() {
        // Four photos stacked, 1 by 4: whole, card crop, then four tiles.
        val views = CheckViews.views(200, 800, intArrayOf(0, 0, 200, 800), card = true)
        val tiles = views.drop(2)
        assertEquals(4, tiles.size)
        assertEquals(0, tiles.first()[1])
        assertEquals(800, tiles.last()[3])
        for (i in 1 until tiles.size) assertTrue("tiles overlap or touch", tiles[i][1] <= tiles[i - 1][3])
        // Far longer still: never more than four, still covering the strip end to end.
        val long = CheckViews.views(100, 2000, intArrayOf(0, 0, 100, 2000), card = false).drop(1)
        assertEquals(4, long.size)
        assertEquals(2000, long.last()[3])
        for (i in 1 until long.size) assertTrue(long[i][1] <= long[i - 1][3])
        // Wide: tiles go across.
        val wide = CheckViews.views(500, 200, intArrayOf(0, 0, 500, 200), card = false).drop(1)
        assertEquals(3, wide.size)
        assertEquals(500, wide.last()[2])
    }

    @Test
    fun anAllOneColourPictureIsNeverTrimmedToNothing() {
        val px = IntArray(50 * 50) { white }
        val c = CheckViews.trim(px, 50, 50)
        assertTrue(c[2] - c[0] >= 8 && c[3] - c[1] >= 8)
    }
}
