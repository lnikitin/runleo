package io.github.lnikitin.asterleo.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.unit.dp

/** The icons of the app, drawn with one line. */
object Icons {
    private val black = SolidColor(Color.Black)

    private fun icon(path: String, width: Float = 2f, fill: String? = null, mirror: Boolean = false) = lazy(LazyThreadSafetyMode.NONE) {
        ImageVector.Builder(defaultWidth = 24.dp, defaultHeight = 24.dp, viewportWidth = 24f, viewportHeight = 24f, autoMirror = mirror).apply {
            if (fill != null) addPath(addPathNodes(fill), fill = black)
            addPath(addPathNodes(path), stroke = black, strokeLineWidth = width, strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round)
        }.build()
    }

    private fun circle(x: Float, y: Float, r: Float) = "M${x - r} ${y}a$r $r 0 1 0 ${2 * r} 0a$r $r 0 1 0 ${-2 * r} 0z"
    private const val RAYS = "M12 3v1.5M12 19.5V21M3 12h1.5M19.5 12H21M5.6 5.6l1.1 1.1M17.3 17.3l1.1 1.1M5.6 18.4l1.1-1.1M17.3 6.7l1.1-1.1"
    private const val STAR = "M12 3.2l2.7 5.6 6.1.8-4.5 4.2 1.1 6.1L12 17l-5.4 2.9 1.1-6.1-4.5-4.2 6.1-.8z"

    val Minus by icon("M5 12h14", 2.2f)
    val Plus by icon("M12 5v14M5 12h14", 2.2f)
    val More by icon("M12 5h.01M12 12h.01M12 19h.01", 4f)
    val Back by icon("M20 12H4.5M11 5l-7 7 7 7", mirror = true)
    val Close by icon("M6 6l12 12M18 6L6 18")
    val Check by icon("M5 12.5l4.5 4.5L19 7", 2.6f)
    val Sort by icon("M4 7h16M4 12h11M4 17h6")
    val Sun by icon(circle(12f, 12f, 4f) + RAYS)
    val SunFilled by icon(RAYS, fill = circle(12f, 12f, 5f))
    val Calendar by icon("M7 5.5h10a3 3 0 0 1 3 3v8.5a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V8.5a3 3 0 0 1 3-3zM4 10.5h16M8 3.5v3M16 3.5v3")
    val CalendarFilled by icon("M8 3.5v3M16 3.5v3", fill = "M3 11V8.5a4 4 0 0 1 4-4h10a4 4 0 0 1 4 4V11zM3 12.5h18V17a4 4 0 0 1-4 4H7a4 4 0 0 1-4-4z")
    val List by icon("M10 6.5h10M10 12h10M10 17.5h10M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01", 2.4f)
    val Search by icon(circle(10.5f, 10.5f, 6f) + "M15 15l5 5", 2.2f)
    val Star by icon(STAR, 1.8f)
    val StarFilled by icon(STAR, 1.8f, fill = STAR)
    val Bell by icon("M6 10a6 6 0 0 1 12 0c0 5 2 6 2 7H4c0-1 2-2 2-7zM10 20.5h4")
    val Repeat by icon("M4 11V9.5A3.5 3.5 0 0 1 7.5 6H19M16 3l3 3-3 3M20 13v1.5a3.5 3.5 0 0 1-3.5 3.5H5M8 21l-3-3 3-3")
    val Infinity by icon("M12 12c-1.5-2.3-3-3.5-5-3.5a3.5 3.5 0 1 0 0 7c2 0 3.5-1.2 5-3.5zM12 12c1.5 2.3 3 3.5 5 3.5a3.5 3.5 0 1 0 0-7c-2 0-3.5 1.2-5 3.5z")
    val Home by icon("M4 11l8-7 8 7v8a1 1 0 0 1-1 1h-4v-6H9v6H5a1 1 0 0 1-1-1z")
    val Done by icon(circle(12f, 12f, 8.5f) + "M8.3 12.300l2.5 2.5 4.9-5.5")
    val Trash by icon("M5 7h14M10 4h4M7 7l1 12.5h8L17 7M10.5 11v5M13.5 11v5")
    val Folder by icon("M3.5 7a2 2 0 0 1 2-2h4l2 2.5h7a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z")
    val Down by icon("M6 9l6 6 6-6", 2.4f)
    val Import by icon("M12 4v11M7.500 10.500L12 15l4.500-4.500M5 14v4.500a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V14")
    val Up by icon("M12 19V5M6 11l6-6 6 6", 2.4f)
    val Note by icon("M5 6h14M5 11h14M5 16h8")
    val Photo by icon("M6.5 5h11a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3h-11a3 3 0 0 1-3-3V8a3 3 0 0 1 3-3zM4 16l5-5 4 4 2.5-2.5L20 17M15.5 9h.01")
    val Palette by icon("M12 3.5a8.5 8.5 0 1 0 0 17c1.3 0 1.8-.9 1.5-2-.4-1.5.5-2.5 2-2.5h2a3 3 0 0 0 3-3c0-5.3-3.8-9.5-8.5-9.5zM7.5 12h.01M9.5 8h.01M14.5 8h.01")
    val None by icon(circle(12f, 12f, 8f) + "M6.5 17.5l11-11")
    val Bulb by icon("M9 18h6M10 21h4M12 3a6 6 0 0 0-3.6 10.800c.7.6 1.1 1.3 1.1 2.200h5c0-.9.4-1.6 1.1-2.200A6 6 0 0 0 12 3z")
    val Pencil by icon("M4 20l1-4.5L16 4.5a2.1 2.1 0 0 1 3 3L8.5 19z")
    val Eye by icon("M2.5 12c2-4 5.5-6.5 9.5-6.5s7.5 2.5 9.5 6.5c-2 4-5.5 6.5-9.5 6.5S4.5 16 2.5 12z" + circle(12f, 12f, 3f))
    val Cloud by icon("M7 18a4 4 0 0 1-.5-8 5.5 5.5 0 0 1 10.6-.8A4.5 4.5 0 0 1 17 18zM4 3l16 18")
    val Globe by icon(circle(12f, 12f, 8.5f) + "M3.5 12h17M12 3.5c5 5 5 12 0 17c-5-5-5-12 0-17z")
    val Exit by icon("M10 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h4M15 8l4 4-4 4M19 12H9")
    val Key by icon(circle(8f, 15.5f, 4f) + "M11 12.500L19.500 4M16 7.500l3 3M13.500 10l2 2")
    val Copy by icon("M9 8.500h8.500a2 2 0 0 1 2 2V19a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2v-8.500a2 2 0 0 1 2-2zM16.500 8.500V5a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8.500a2 2 0 0 0 2 2h1")
    val Share by icon("M12 15.500V3.500M7.500 7.500L12 3l4.500 4.500M5 13v5.500a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V13")
    val Scan by icon("M4 8.500V6.500a2 2 0 0 1 2-2h2M16 4.500h2a2 2 0 0 1 2 2v2M20 15.500v2a2 2 0 0 1-2 2h-2M8 19.500H6a2 2 0 0 1-2-2v-2M8.500 9h2.500v2.500H8.500zM13.500 13H16v2.500h-2.500zM13.500 9H16M8.500 15.500H11")
    val People by icon(circle(9f, 8.500f, 3.500f) + "M2.500 19.500c.4-3.500 3-5.300 6.500-5.300s6.100 1.800 6.500 5.300M16 5.200a3.500 3.500 0 0 1 0 6.600M17.800 14.600c2.100.7 3.400 2.300 3.700 4.900")
    val Link by icon("M10 14a4 4 0 0 0 5.700 0l3.200-3.200a4 4 0 0 0-5.700-5.700L12 6.300M14 10a4 4 0 0 0-5.700 0l-3.200 3.200a4 4 0 0 0 5.700 5.700L12 17.700")
    val Person by icon(circle(12f, 8f, 3.8f) + "M4.5 20c.5-4 3.5-6 7.5-6s7 2 7.5 6")
    val PersonAdd by icon(circle(10f, 8f, 3.8f) + "M2.500 20c.5-4 3.500-6 7.500-6 1 0 2 .1 2.900.4M18 14.500v6M15 17.500h6")
    val Attach by icon("M20 11.500l-8 8a5 5 0 0 1-7.100-7.100l8.200-8.200a3.400 3.400 0 0 1 4.800 4.800l-8.200 8.200a1.700 1.700 0 0 1-2.400-2.400l7.500-7.500")
    val Camera by icon("M5 7.500h2.500l1.700-2.500h5.600l1.700 2.500H19a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V9.500a2 2 0 0 1 2-2z" + circle(12f, 13f, 3.3f))
    val Document by icon("M6 3.5h8l4 4v13H6zM9 12h6M9 16h6")
    val Bold by icon("M7.5 5h5.500a3.300 3.300 0 0 1 0 6.700H7.500zM7.500 11.700h6.300a3.600 3.600 0 0 1 0 7.300H7.500z", 2.6f)
    val Italic by icon("M10 5h7M7 19h7M14 5l-4 14", 2.2f)
    val Underline by icon("M7 4.500v6.500a5 5 0 0 0 10 0V4.500M6 20h12", 2.2f)
    val Numbers by icon("M10.500 6.500h9.500M10.500 12h9.500M10.500 17.500h9.500M4 5l1.500-.8V9M4 14.500h2.600L4 18.800h2.600")
    val Style by icon("M4 6.500V5h11v1.500M9.500 5v14M7.500 19h4M14.500 12.500v-1h6v1M17.500 11.500V19M16 19h3")
    val Tag by icon("M4 5a1 1 0 0 1 1-1h6.500a2 2 0 0 1 1.400.6l6.600 6.600a2 2 0 0 1 0 2.800l-5.500 5.500a2 2 0 0 1-2.800 0L4.600 12.900A2 2 0 0 1 4 11.500zM8.500 8.500h.01", 1.9f)
    val Select by icon("M9 6h11M9 12h11M9 18h11M3 6l1.200 1.200L6.500 4.800M3 12l1.200 1.200 2.300-2.400M3 18l1.200 1.200 2.300-2.400")
    val Code by icon("M8 7l-5 5 5 5M16 7l5 5-5 5")
}
