package io.github.lnikitin.asterleo

import android.app.Activity
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.ColorScheme
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.core.util.SizeFCompat
import androidx.core.widget.RemoteViewsCompat
import androidx.core.widget.updateAppWidget
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.day
import io.github.lnikitin.asterleo.core.monday
import io.github.lnikitin.asterleo.core.open
import io.github.lnikitin.asterleo.core.string
import io.github.lnikitin.asterleo.ui.ListTheme
import io.github.lnikitin.asterleo.ui.Pictures
import io.github.lnikitin.asterleo.ui.WidgetListScreen
import io.github.lnikitin.asterleo.ui.listTheme
import java.time.LocalDate
import kotlin.concurrent.thread

/** What the widgets on the home screen show. They are drawn anew after every change and at midnight. */
object Widgets {
    private val kinds = listOf(DayWidget::class.java, ListWidget::class.java, PlansWidget::class.java, AddWidget::class.java)

    fun listKey(widget: Int) = "widget_$widget"

    @Synchronized
    fun update(context: Context, db: Database) {
        val manager = AppWidgetManager.getInstance(context) ?: return
        for (kind in kinds) for (id in manager.getAppWidgetIds(ComponentName(context, kind))) update(context, manager, db, kind, id)
    }

    fun update(context: Context, manager: AppWidgetManager, db: Database, kind: Class<*>, id: Int) {
        val today = LocalDate.now()
        val views = Views(context, db, today, id)
        when (kind) {
            DayWidget::class.java -> manager.updateAppWidget(id, views.day())
            PlansWidget::class.java -> manager.updateAppWidget(id, views.plans())
            AddWidget::class.java -> manager.updateAppWidget(id, views.add())
            ListWidget::class.java -> {
                // A widget that has not been set up shows the first list; one whose list was deleted says so.
                val chosen = db.settings[listKey(id)].string
                val list = if (chosen == null) db.lists.firstOrNull() else db.list(chosen)
                val small = SizeFCompat(100f, 100f)
                val large = SizeFCompat(220f, 170f)
                manager.updateAppWidget(id, listOf(small, large)) { size -> if (size.width >= 220 && size.height >= 170) views.tasks(list?.id) else views.cover(list?.id) }
            }
        }
    }
}

private class Views(private val context: Context, private val db: Database, private val today: LocalDate, private val widget: Int) {
    private val night = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES

    private class Colors(val light: ColorScheme, val dark: ColorScheme)

    private fun colors(theme: ListTheme) = Colors(theme.scheme(context, false), theme.scheme(context, true))

    private fun views(layout: Int, build: RemoteViews.() -> Unit) = RemoteViews(context.packageName, layout).apply(build)

    /** Since Android 12 a widget follows the dark mode by itself. */
    private fun RemoteViews.tint(id: Int, c: Colors, role: ColorScheme.() -> Color) {
        val (light, dark) = c.light.role().toArgb() to c.dark.role().toArgb()
        if (Build.VERSION.SDK_INT >= 31) setColorInt(id, "setColorFilter", light, dark) else setInt(id, "setColorFilter", if (night) dark else light)
    }

    private fun RemoteViews.text(id: Int, text: String, c: Colors, role: ColorScheme.() -> Color) {
        setTextViewText(id, text)
        val (light, dark) = c.light.role().toArgb() to c.dark.role().toArgb()
        if (Build.VERSION.SDK_INT >= 31) setColorInt(id, "setTextColor", light, dark) else setTextColor(id, if (night) dark else light)
    }

    private fun open(place: String): PendingIntent = PendingIntent.getActivity(context, 0, MainActivity.link(context, place), PendingIntent.FLAG_IMMUTABLE)

    /** A row passes on what was pressed in it, see [WidgetActivity]. */
    private fun RemoteViews.rows(tasks: List<TaskItem>, c: Colors, side: (TaskItem) -> String?) {
        val shown = tasks.take(40)
        val items = RemoteViewsCompat.RemoteCollectionItems.Builder().setHasStableIds(true).setViewTypeCount(1)
        shown.forEachIndexed { i, t ->
            items.addItem(t.id.hashCode().toLong(), views(R.layout.widget_row) {
                setImageViewResource(R.id.back, when { shown.size == 1 -> R.drawable.round18; i == 0 -> R.drawable.round18_top; i == shown.lastIndex -> R.drawable.round18_bottom; else -> R.drawable.round4 })
                tint(R.id.back, c) { surfaceBright }
                tint(R.id.check, c) { primary }
                setContentDescription(R.id.check, "${tr("Mark as completed")}: ${t.title}")
                text(R.id.title, t.title, c) { onSurface }
                val late = t.due != null && t.due < today
                text(R.id.side, side(t).orEmpty(), c) { if (late) error else onSurfaceVariant }
                setOnClickFillInIntent(R.id.check, Intent().setData(Uri.parse("done:${t.id}")))
                setOnClickFillInIntent(R.id.row, Intent().setData(Uri.parse("open:${t.id}")))
            })
        }
        setPendingIntentTemplate(R.id.list, PendingIntent.getActivity(context, 0, Intent(context, WidgetActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0))
        RemoteViewsCompat.setRemoteAdapter(context, this, widget, R.id.list, items.build())
        setViewVisibility(R.id.list, if (tasks.isEmpty()) View.GONE else View.VISIBLE)
        setViewVisibility(R.id.empty, if (tasks.isEmpty()) View.VISIBLE else View.GONE)
        text(R.id.empty, if (db.hasAccount) tr("No tasks") else tr("Sign-in required"), c) { onSurfaceVariant }
    }

    private fun card(c: Colors, icon: Int, title: String, place: String, build: RemoteViews.() -> Unit) = views(R.layout.widget_tasks) {
        tint(R.id.back, c) { surfaceContainer }
        setImageViewResource(R.id.icon, icon)
        tint(R.id.icon, c) { primary }
        text(R.id.title, title, c) { primary }
        tint(R.id.add_back, c) { primary }
        tint(R.id.add_icon, c) { onPrimary }
        setContentDescription(R.id.add, tr("Add a task"))
        setOnClickPendingIntent(R.id.add, open("add"))
        setOnClickPendingIntent(R.id.head, open(place))
        setOnClickPendingIntent(R.id.empty, open(place))
        build()
    }

    fun day(): RemoteViews {
        val c = colors(db.listTheme(ViewRef.MyDay, context.filesDir))
        return card(c, R.drawable.sun, tr("My Day"), "myday") {
            rows(db.open(ViewRef.MyDay, today), c) { t ->
                when {
                    t.reminder?.day() == today -> timeText(t.reminder)
                    t.due != null && t.due < today -> t.due.text(today)
                    else -> null
                }
            }
        }
    }

    fun tasks(list: String?): RemoteViews {
        val view = ViewRef.Of(list ?: return cover(null))
        val c = colors(db.listTheme(view, context.filesDir))
        return card(c, R.drawable.lines, view.title(db), "list/$list") { rows(db.open(view, today), c) { it.due?.text(today) } }
    }

    fun plans(): RemoteViews {
        val c = colors(ListTheme.app)
        val open = db.open(ViewRef.Planned, today)
        val busy = open.mapNotNull { it.due }.toSet()
        return card(c, R.drawable.calendar, "", "planned") {
            setViewVisibility(R.id.head, View.GONE)
            setViewVisibility(R.id.week, View.VISIBLE)
            setOnClickPendingIntent(R.id.week, open("planned"))
            removeAllViews(R.id.week)
            for (n in 0L..6) addView(R.id.week, views(R.layout.widget_day) {
                val day = today.monday.plusDays(n)
                val isToday = day == today
                text(R.id.name, day.shortWeekday, c) { onSurfaceVariant }
                text(R.id.number, "${day.dayOfMonth}", c) { if (isToday) onPrimary else if (day < today) onSurfaceVariant else onSurface }
                setViewVisibility(R.id.today, if (isToday) View.VISIBLE else View.INVISIBLE)
                tint(R.id.today, c) { primary }
                setViewVisibility(R.id.dot, if (day in busy) View.VISIBLE else View.INVISIBLE)
                tint(R.id.dot, c) { primary }
            })
            rows(open, c) { it.due?.text(today) }
        }
    }

    fun add() = views(R.layout.widget_add) {
        val c = colors(ListTheme.app)
        tint(R.id.back, c) { primaryContainer }
        tint(R.id.icon, c) { onPrimaryContainer }
        setContentDescription(android.R.id.background, tr("Add a task"))
        setOnClickPendingIntent(android.R.id.background, open("add"))
    }

    /** The picture of a list with its name. */
    fun cover(id: String?) = views(R.layout.widget_cover) {
        val list = id?.let(db::list)
        val theme = if (list == null) ListTheme.byId.getValue("teal") else db.listTheme(ViewRef.Of(list.id), context.filesDir)
        val c = colors(theme)
        setImageViewBitmap(R.id.picture, picture(theme))
        tint(R.id.back, c) { primaryContainer }
        val count = if (list == null) 0 else db.open(ViewRef.Of(list.id), today).size
        text(R.id.title, list?.title ?: if (db.hasAccount) tr("Choose a list in the widget settings") else tr("Sign-in required"), c) { onPrimaryContainer }
        text(R.id.side, if (list == null) "" else if (count == 0) tr("No tasks") else taskCount(count), c) { onPrimaryContainer }
        setOnClickPendingIntent(android.R.id.background, open(if (list == null) "myday" else "list/${list.id}"))
    }

    /** Android limits the size of the pictures in a widget, so it is a small one. */
    private fun picture(theme: ListTheme): Bitmap {
        val side = 360
        val out = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        paint.color = (theme.light ?: theme.tint).toArgb()
        val source = if (theme.hasPicture) runCatching { Pictures.load(context, theme, side, wide = true, forWidget = true) }.getOrNull() else null
        if (source != null) {
            val scale = maxOf(side / source.width.toFloat(), side / source.height.toFloat())
            paint.shader = BitmapShader(source, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                setLocalMatrix(Matrix().apply { setScale(scale, scale); postTranslate((side - source.width * scale) / 2, side - source.height * scale) })
            }
        }
        Canvas(out).drawRoundRect(0f, 0f, side.toFloat(), side.toFloat(), 60f, 60f, paint)
        return out
    }
}

abstract class Widget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = draw(context, manager, ids)
    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) = draw(context, manager, intArrayOf(id))

    private fun draw(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val result = goAsync()
        thread {
            try { for (id in ids) Widgets.update(context, manager, context.model.db, javaClass, id) } finally { result.finish() }
        }
    }

    override fun onDeleted(context: Context, ids: IntArray) { context.model.storage.edit { ids.forEach { set(Widgets.listKey(it), null) } } }
}

class DayWidget : Widget()
class ListWidget : Widget()
class PlansWidget : Widget()
class AddWidget : Widget()

/** Invisible. All rows of a widget share one intent, which can only lead to an activity. */
class WidgetActivity : Activity() {
    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        val id = intent.data?.schemeSpecificPart
        when (intent.data?.scheme) {
            "done" -> thread { model.editInBackground { task(id!!)?.let { setDone(id, !it.isDone) } } }
            "open" -> startActivity(MainActivity.link(this, "task/$id"))
        }
        finish()
    }
}

/** Choice of the list for a widget. */
class WidgetListActivity : ComponentActivity() {
    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        enableEdgeToEdge()
        applyLanguage(model.db)
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        setResult(RESULT_CANCELED, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id))
        setContent {
            WidgetListScreen(model) { list ->
                model.edit { set(Widgets.listKey(id), list) }
                setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id))
                thread { Widgets.update(applicationContext, AppWidgetManager.getInstance(applicationContext), model.db, ListWidget::class.java, id) }
                finish()
            }
        }
    }
}
