package org.waypoint.waypoint_app

import java.io.ByteArrayOutputStream

/**
 * WebP files are RIFF chunks. A picture needs only its image chunks (VP8, VP8L, ALPH, and the
 * VP8X header); ICCP (colour profile), EXIF (camera data, which can hold a location) and XMP are
 * dropped here, and the header's flags for them cleared, so nothing but the picture leaves the
 * phone. Anything malformed gives null.
 */
object WebpChunks {
    private const val ICC = 0x20
    private const val EXIF = 0x08
    private const val XMP = 0x04

    private fun tag(b: ByteArray, at: Int) = String(b, at, 4, Charsets.ISO_8859_1)

    private fun le32(b: ByteArray, at: Int): Long =
        (b[at].toLong() and 0xFF) or ((b[at + 1].toLong() and 0xFF) shl 8) or
            ((b[at + 2].toLong() and 0xFF) shl 16) or ((b[at + 3].toLong() and 0xFF) shl 24)

    private fun putLe32(out: ByteArrayOutputStream, v: Int) {
        for (i in 0 until 4) out.write((v ushr (8 * i)) and 0xFF)
    }

    fun pictureOnly(w: ByteArray): ByteArray? {
        if (w.size < 20 || tag(w, 0) != "RIFF" || tag(w, 8) != "WEBP") return null
        val body = ByteArrayOutputStream(w.size)
        var i = 12
        var image = false
        while (i < w.size) {
            if (i + 8 > w.size) return null
            val name = tag(w, i)
            val len = le32(w, i + 4)
            val end = i + 8 + len + (len and 1)
            if (end > w.size + (len and 1)) return null
            val stop = minOf(end.toInt(), w.size)
            when (name) {
                "ICCP", "EXIF", "XMP " -> {}
                "VP8X" -> {
                    if (len < 10) return null
                    val c = w.copyOfRange(i, stop)
                    c[8] = ((c[8].toInt() and 0xFF) and (ICC or EXIF or XMP).inv()).toByte()
                    body.write(c)
                }
                else -> {
                    if (name == "VP8 " || name == "VP8L") image = true
                    body.write(w, i, stop - i)
                }
            }
            i = stop
        }
        if (!image) return null
        val out = ByteArrayOutputStream(body.size() + 12)
        out.write("RIFF".toByteArray(Charsets.ISO_8859_1))
        putLe32(out, body.size() + 4)
        out.write("WEBP".toByteArray(Charsets.ISO_8859_1))
        body.writeTo(out)
        return out.toByteArray()
    }
}
