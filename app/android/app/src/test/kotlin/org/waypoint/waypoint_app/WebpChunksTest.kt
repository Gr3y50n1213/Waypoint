package org.waypoint.waypoint_app

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.ByteArrayOutputStream

class WebpChunksTest {
    private fun chunk(name: String, data: ByteArray): ByteArray {
        val o = ByteArrayOutputStream()
        o.write(name.toByteArray(Charsets.ISO_8859_1))
        for (i in 0 until 4) o.write((data.size ushr (8 * i)) and 0xFF)
        o.write(data)
        if (data.size % 2 == 1) o.write(0)
        return o.toByteArray()
    }

    private fun riff(vararg chunks: ByteArray): ByteArray {
        val body = ByteArrayOutputStream()
        chunks.forEach { body.write(it) }
        val o = ByteArrayOutputStream()
        o.write("RIFF".toByteArray(Charsets.ISO_8859_1))
        val n = body.size() + 4
        for (i in 0 until 4) o.write((n ushr (8 * i)) and 0xFF)
        o.write("WEBP".toByteArray(Charsets.ISO_8859_1))
        body.writeTo(o)
        return o.toByteArray()
    }

    private val picture = chunk("VP8 ", ByteArray(31) { it.toByte() })

    @Test
    fun aPlainPictureIsKeptAsItIs() {
        val w = riff(picture)
        assertArrayEquals(w, WebpChunks.pictureOnly(w))
    }

    @Test
    fun profileCameraDataAndXmpAreDroppedAndTheirFlagsCleared() {
        val header = ByteArray(10).also { it[0] = (0x20 or 0x10 or 0x08 or 0x04).toByte() }
        val w = riff(
            chunk("VP8X", header),
            chunk("ICCP", "profile".toByteArray()),
            chunk("ALPH", ByteArray(4)),
            picture,
            chunk("EXIF", "GPS 48.6 2.1".toByteArray()),
            chunk("XMP ", "<x/>".toByteArray()),
        )
        val clean = WebpChunks.pictureOnly(w)!!
        val text = String(clean, Charsets.ISO_8859_1)
        assertEquals(-1, text.indexOf("ICCP"))
        assertEquals(-1, text.indexOf("EXIF"))
        assertEquals(-1, text.indexOf("XMP "))
        assertEquals(-1, text.indexOf("GPS"))
        assertEquals("only alpha stays set", 0x10, clean[20].toInt() and 0xFF)
        assertArrayEquals(riff(chunk("VP8X", ByteArray(10).also { it[0] = 0x10 }), chunk("ALPH", ByteArray(4)), picture), clean)
    }

    @Test
    fun anythingMalformedIsRefused() {
        assertNull(WebpChunks.pictureOnly(ByteArray(30)))
        assertNull(WebpChunks.pictureOnly(riff(chunk("EXIF", ByteArray(4)))))
        val cut = riff(picture).copyOf(25)
        assertNull(WebpChunks.pictureOnly(cut))
    }
}
