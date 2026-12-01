package org.waypoint.waypoint_app

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayInputStream
import java.nio.file.Files

/** Model files are copied again after an app update, not kept from the first install (review 2026-11-17). */
class ModelFilesTest {
    private val dir = Files.createTempDirectory("models").toFile()
    private var opened = 0

    private fun copy(version: String, body: String, again: Boolean = false) =
        ModelFiles.ensure(dir, "m.onnx", version, again) {
            opened++
            ByteArrayInputStream(body.toByteArray())
        }

    @Test
    fun anUpdateReplacesTheCopyAndTheSameVersionKeepsIt() {
        assertEquals("old", copy("1", "old").readText())
        assertEquals("old", copy("1", "new").readText())
        assertEquals(1, opened)
        assertEquals("new", copy("2", "new").readText())
        assertEquals(2, opened)
        dir.deleteRecursively()
    }

    @Test
    fun aDamagedOrMissingCopyIsReplaced() {
        copy("1", "good")
        // Asked again after a failed load: copied afresh even at the same version.
        java.io.File(dir, "m.onnx").writeText("damaged")
        assertEquals("good", copy("1", "good", again = true).readText())
        java.io.File(dir, "m.onnx").delete()
        assertEquals("good", copy("1", "good").readText())
        assertEquals(3, opened)
        dir.deleteRecursively()
    }
}
