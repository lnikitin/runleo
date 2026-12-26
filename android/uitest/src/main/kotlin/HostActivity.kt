package io.github.lnikitin.asterleo.uitest

import android.app.Activity
import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.os.Bundle
import android.util.SizeF
import android.view.Gravity
import android.widget.FrameLayout
import android.widget.LinearLayout

/** Shows the widgets of the app like a home screen does. */
class HostActivity : Activity() {
    private val host by lazy { AppWidgetHost(applicationContext, 1) }

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        host.deleteHost()
        val manager = AppWidgetManager.getInstance(this)
        val density = resources.displayMetrics.density
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL; setPadding(0, (60 * density).toInt(), 0, 0) }
        fun widget(name: String, width: Int, height: Int): FrameLayout {
            val id = host.allocateAppWidgetId()
            val provider = ComponentName("io.github.lnikitin.asterleo", "io.github.lnikitin.asterleo.$name")
            check(manager.bindAppWidgetIdIfAllowed(id, provider)) { "not allowed to show $name" }
            manager.updateAppWidgetOptions(id, Bundle().apply {
                for (k in listOf(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH)) putInt(k, width)
                for (k in listOf(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT)) putInt(k, height)
                if (android.os.Build.VERSION.SDK_INT >= 31) putParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES, arrayListOf(SizeF(width.toFloat(), height.toFloat())))
            })
            val view = host.createView(this, id, manager.getAppWidgetInfo(id))
            view.setPadding(0, 0, 0, 0)
            return FrameLayout(this).apply {
                layoutParams = LinearLayout.LayoutParams((width * density).toInt(), (height * density).toInt()).apply { val m = (8 * density).toInt(); setMargins(m, m, m, m) }
                addView(view, FrameLayout.LayoutParams(-1, -1))
            }
        }
        column.addView(widget("DayWidget", 350, 220))
        column.addView(LinearLayout(this).apply { gravity = Gravity.CENTER; addView(widget("ListWidget", 165, 165)); addView(widget("AddWidget", 165, 165)) })
        column.addView(widget("PlansWidget", 350, 240))
        setContentView(column)
    }

    override fun onStart() { super.onStart(); host.startListening() }
    override fun onStop() { super.onStop(); host.stopListening() }
}
