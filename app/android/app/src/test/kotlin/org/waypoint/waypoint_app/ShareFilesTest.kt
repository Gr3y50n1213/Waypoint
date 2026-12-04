package org.waypoint.waypoint_app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ShareFilesTest {
    @Test
    fun a_private_copy_is_cleared_even_when_the_app_cannot_see_the_clipboard() {
        // Gone to another app to paste: Android hides the clipboard from us.
        assertTrue(ShareFiles.shouldClearCopy(hidden = true, current = null, copied = "key"))
        assertTrue(ShareFiles.shouldClearCopy(hidden = false, current = "key", copied = "key"))
    }

    @Test
    fun something_copied_since_is_left_alone() {
        assertFalse(ShareFiles.shouldClearCopy(hidden = false, current = "other", copied = "key"))
        // A picture or a file copied since: readable, with no text.
        assertFalse(ShareFiles.shouldClearCopy(hidden = false, current = null, copied = "key"))
    }
}
