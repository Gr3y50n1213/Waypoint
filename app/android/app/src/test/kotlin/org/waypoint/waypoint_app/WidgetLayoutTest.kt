package org.waypoint.waypoint_app

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Widget layouts (the pickers' previews and the clock) are drawn by the home screen through
 * RemoteViews, which allows only a short list of views. One other view (a plain View, say) and
 * the picker shows "Can't load widget" instead of the preview.
 */
class WidgetLayoutTest {
    private val allowed = setOf(
        "FrameLayout", "LinearLayout", "RelativeLayout", "GridLayout",
        "AnalogClock", "Button", "Chronometer", "ImageButton", "ImageView", "ProgressBar",
        "TextView", "ViewFlipper", "ListView", "GridView", "StackView", "AdapterViewFlipper",
        "ViewStub", "CheckBox", "RadioButton", "RadioGroup", "Switch", "merge",
    )

    @Test
    fun widgetLayoutsUseOnlyViewsAWidgetMayHold() {
        val dir = File("src/main/res/layout")
        val files = dir.listFiles { f -> f.name.startsWith("widget_") && f.name.endsWith(".xml") }
            .orEmpty()
        assertTrue("no widget layouts found in ${dir.absolutePath}", files.isNotEmpty())
        for (f in files) {
            val tags = Regex("<([A-Za-z][A-Za-z0-9_.]*)").findAll(f.readText())
                .map { it.groupValues[1] }
                .toSet()
            val bad = tags - allowed
            assertTrue("${f.name} uses ${bad.joinToString()}, which a widget cannot show", bad.isEmpty())
        }
    }
}
