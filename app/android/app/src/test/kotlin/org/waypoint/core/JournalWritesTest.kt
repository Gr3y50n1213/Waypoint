package org.waypoint.core

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A recording that cannot be written on a full phone is said so (audit 2026-12-01). */
class JournalWritesTest {
    private val roomy = 1L shl 30

    @Test
    fun aFullPhoneIsRecognised() {
        val full = "i/o error: No space left on device (os error 28)"
        assertTrue(JournalWrites.storageFull(full, 0))
        // The error says so, whatever the free space reads a moment later.
        assertTrue(JournalWrites.storageFull(full, roomy))
        assertTrue(JournalWrites.storageFull("i/o error: Disk quota exceeded (os error 122)", roomy))
        assertTrue(JournalWrites.storageFull("i/o error: I/O error (os error 5)", 4096))
    }

    @Test
    fun otherFailuresAreNotCalledAFullPhone() {
        assertFalse(JournalWrites.storageFull("i/o error: I/O error (os error 5)", roomy))
        assertFalse(JournalWrites.storageFull("no recording is running", 0))
        assertFalse(JournalWrites.storageFull(null, 0))
    }
}
