package io.github.lnikitin.asterleo.ui

import androidx.compose.animation.core.animate
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.TaskList
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.assignee
import io.github.lnikitin.asterleo.core.completer
import io.github.lnikitin.asterleo.core.day
import io.github.lnikitin.asterleo.label
import io.github.lnikitin.asterleo.reminderText
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.timeText
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr
import java.time.LocalDate
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal val TaskList.shownTitle get() = title

/** Everything worth knowing about a task in one line. */
@Composable
private fun details(t: TaskItem, view: ViewRef, db: Database, steps: Pair<Int, Int>?, today: LocalDate): AnnotatedString {
    val red = MaterialTheme.colorScheme.error
    val day = if (view == ViewRef.Planned) t.due ?: today else today
    val parts = ArrayList<Pair<String, Boolean>>()
    val due = t.due
    if (due != null) {
        val late = !t.isDone && due < today
        // Plans show the day in the title of the section, and in My Day everything is for today.
        if (late || view != ViewRef.Planned && !(view == ViewRef.MyDay && due == today)) parts += due.text(today) to late
    }
    if (!t.isDone && t.reminder != null) parts += (if (t.reminder.day() == due) timeText(t.reminder) else reminderText(t.reminder, day)) to false
    t.recurrence?.let { parts += it.label to false }
    if (steps != null) parts += tr("{0} of {1}", steps.first, steps.second) to false
    if (view != ViewRef.MyDay && t.myDay == today) parts += tr("My Day") to false
    if (view.listId == null && view != ViewRef.All) db.list(t.listId)?.let { parts += it.title to false }
    if (t.files.isNotEmpty()) parts += tr("Files") to false
    if (t.note.isNotBlank()) parts += tr("Note") to false
    return buildAnnotatedString {
        parts.forEachIndexed { i, (text, late) ->
            if (i > 0) append(" · ")
            if (late) withStyle(SpanStyle(red, fontWeight = FontWeight.Medium)) { append(text) } else append(text)
        }
    }
}

@Composable
private fun highlighted(text: String, query: String): AnnotatedString {
    val at = if (query.isEmpty()) -1 else text.lowercase().indexOf(query.lowercase())
    val scheme = MaterialTheme.colorScheme
    return if (at < 0 || at + query.length > text.length) AnnotatedString(text) else buildAnnotatedString {
        append(text)
        addStyle(SpanStyle(scheme.onPrimaryContainer, background = scheme.primaryContainer), at, at + query.length)
    }
}

/**
 * A task in any list. Swiping it to the right adds it to My Day or puts it off, to the left deletes it.
 * @param found text found by the search in a step or a note
 */
@Composable
fun LazyItemScope.TaskRow(
    t: TaskItem, view: ViewRef, shape: Shape, modifier: Modifier = Modifier, steps: Pair<Int, Int>? = null,
    found: String? = null, query: String = "", selected: Boolean = false, reorder: Reorder? = null,
) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    val today = model.today
    var menu by remember { mutableStateOf(false) }
    val inMyDay = t.myDay == today
    val dayText = if (inMyDay) tr("Remove from My Day") else tr("Add to My Day")
    val onDay = { model.edit { setMyDay(t.id, !inMyDay) } }
    val onTomorrow = { model.edit { setDue(t.id, today.plusDays(1)) } }
    val dragged = reorder?.key == t.id
    SwipeRow(
        listOf(
            Swipe(if (inMyDay) Icons.Sun else Icons.SunFilled, dayText, scheme.primaryContainer, scheme.onPrimaryContainer, onDay),
            Swipe(Icons.Calendar, tr("Due tomorrow"), scheme.tertiaryContainer, scheme.onTertiaryContainer, onTomorrow),
        ),
        Swipe(Icons.Trash, tr("Delete task"), scheme.errorContainer, scheme.onErrorContainer) { model.delete(t) },
        modifier.then(if (dragged) Modifier.zIndex(1f).graphicsLayer { translationY = reorder!!.offset }.shadow(8.dp, RoundedCornerShape(24.dp)) else Modifier.animateItem()),
    ) {
        Row(
            Modifier.fillMaxWidth().clip(if (dragged) RoundedCornerShape(24.dp) else shape)
                .background(if (selected) scheme.primaryContainer else if (t.isDone && query.isEmpty()) card.copy(alpha = .94f) else card)
                .longPress(reorder, t.id) { menu = true }.heightIn(min = 60.dp).padding(horizontal = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            DoneButton(t.title, t.isDone) { model.edit { setDone(t.id, !t.isDone) } }
            Column(
                Modifier.weight(1f).clickable(null, null, onClickLabel = tr("Open")) {
                    // A long press ends here as well.
                    if (reorder?.takeClick() != true && !menu) router.open(Screen.Task(t.id))
                }.heightIn(min = 60.dp).padding(vertical = 10.dp),
                Arrangement.Center,
            ) {
                Text(
                    highlighted(t.title, query), style = if (t.isDone) Type.Body else Type.Strong,
                    color = if (t.isDone) scheme.onSurfaceVariant else scheme.onSurface, textDecoration = if (t.isDone) TextDecoration.LineThrough else null,
                )
                val line = if (found != null) highlighted(found, query) else if (t.isDone && query.isEmpty()) AnnotatedString("") else details(t, view, model.db, steps, today)
                if (line.isNotEmpty()) Text(line, style = Type.Small, color = scheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            val by = model.db.completer(t)
            val who = by ?: model.db.assignee(t).takeIf { view != ViewRef.Assigned }
            if (who != null) Face(who, 28.dp, if (by != null) tr("Completed: {0}", who.title) else tr("Assigned to {0}", who.title))
            val star = if (t.isImportant) tr("Remove importance") else tr("Mark as important")
            Box(Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button) { model.edit { edit(Table.TASKS, t.id, "is_important" to !t.isImportant) } }
                .semantics { contentDescription = star }, Alignment.Center) {
                Icon(if (t.isImportant) Icons.StarFilled else Icons.Star, null, tint = scheme.primary)
            }
            Box { TaskMenu(t, menu) { menu = false } }
        }
    }
}

@Composable
private fun TaskMenu(t: TaskItem, open: Boolean, close: () -> Unit) {
    val model = LocalModel.current
    val today = model.today
    var moving by remember { mutableStateOf(false) }
    var assigning by remember { mutableStateOf(false) }
    val shared = model.db.sharedList(t.listId)
    fun act(body: Database.() -> Unit) = { close(); model.edit(body) }
    Menu(open && !moving && !assigning, close) {
        val inMyDay = t.myDay == today
        MenuItem(if (inMyDay) tr("Remove from My Day") else tr("Add to My Day"), Icons.Sun, onClick = act { setMyDay(t.id, !inMyDay) })
        MenuItem(tr("Due today"), Icons.Calendar, onClick = act { setDue(t.id, today) })
        MenuItem(tr("Due tomorrow"), Icons.Calendar, onClick = act { setDue(t.id, today.plusDays(1)) })
        if (t.due != null) MenuItem(tr("Remove due date"), Icons.Close, onClick = act { setDue(t.id, null) })
        HorizontalDivider(Modifier.padding(vertical = 4.dp))
        if (shared != null) MenuItem(tr("Assign to"), Icons.PersonAdd) { assigning = true }
        MenuItem(tr("Move to…"), Icons.Folder) { moving = true }
        MenuItem(tr("Delete task"), Icons.Trash, danger = true) { close(); model.delete(t) }
    }
    if (shared != null) Menu(open && assigning, { assigning = false; close() }) {
        AssignChoice(shared, model.db.assignee(t)?.id) { who -> assigning = false; close(); model.edit { assign(t.id, who) } }
    }
    Menu(open && moving, { moving = false; close() }) {
        ListChoice(t.listId) { list -> moving = false; close(); model.edit { edit(Table.TASKS, t.id, "list_id" to list) } }
    }
}

// Swiping

class Swipe(val icon: ImageVector, val label: String, val container: Color, val content: Color, val action: () -> Unit)

/** Buttons appear next to the row: two on the left, one on the right. A long swipe presses the first of them. */
@Composable
private fun SwipeRow(start: List<Swipe>, end: Swipe, modifier: Modifier, content: @Composable () -> Unit) {
    val scope = rememberCoroutineScope()
    var x by remember { mutableFloatStateOf(0f) }
    var moving by remember { mutableStateOf<Job?>(null) }
    var width by remember { mutableFloatStateOf(1f) }
    val haptic = LocalHapticFeedback.current
    val spec = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()
    val button = with(LocalDensity.current) { 76.dp.toPx() }
    suspend fun glide(to: Float) = animate(x, to, animationSpec = spec) { value, _ -> x = value }
    fun settle(to: Float) { moving = scope.launch { glide(to) } }
    val drag = rememberDraggableState { d ->
        val old = x
        x = (old + d).coerceIn(-width, width)
        if ((abs(old) < width * FULL) != (abs(x) < width * FULL)) haptic.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
    }
    val actions = (start + end).map { s -> CustomAccessibilityAction(s.label) { s.action(); true } }
    Box(
        modifier.fillMaxWidth().onSizeChanged { width = it.width.toFloat() }.semantics { customActions = actions }
            .draggable(drag, Orientation.Horizontal, onDragStarted = { moving?.cancel() }, onDragStopped = { speed ->
                when {
                    x > width * FULL -> { settle(0f); start[0].action() }
                    x < -width * FULL -> { glide(-width); end.action(); x = 0f }
                    x > button && speed > -500 || x > 0 && speed > 1500 -> settle(button * start.size)
                    x < -button / 2 && speed < 500 || x < 0 && speed < -1500 -> settle(-button)
                    else -> settle(0f)
                }
            }),
    ) {
        if (x != 0f) Row(Modifier.matchParentSize(), if (x > 0) Arrangement.Start else Arrangement.End) {
            val shown = if (x > 0) start else listOf(end)
            val each = with(LocalDensity.current) { (abs(x) / shown.size).toDp() }
            val full = abs(x) > width * FULL
            for ((i, s) in shown.withIndex()) {
                if (full && i > 0) break
                Box(
                    Modifier.fillMaxHeight().width(if (full) each * shown.size else each)
                        .padding(start = if (x > 0) 0.dp else 4.dp, end = if (x > 0) 4.dp else 0.dp).clip(RoundedCornerShape(34.dp))
                        .background(s.container).clickable(onClickLabel = s.label) { settle(0f); s.action() }.semantics { contentDescription = s.label },
                    Alignment.Center,
                ) { if (each > 44.dp || full) Icon(s.icon, null, tint = s.content) }
            }
        }
        Box(Modifier.offset { IntOffset(x.roundToInt(), 0) }) { content() }
    }
}

private const val FULL = .6f

// Moving by a long press

/**
 * Order of the items while one of them is dragged.
 * @param siblings the items among which the given one can be moved
 */
class Reorder(private val list: LazyListState, private val siblings: (String) -> List<String>, private val move: (id: String, from: Int, to: Int) -> Unit) {
    var key by mutableStateOf<String?>(null); private set
    var offset by mutableFloatStateOf(0f); private set
    /** The order on the screen while an item is dragged. */
    var order by mutableStateOf<List<String>?>(null); private set
    private var start = 0
    private var moved = false
    private var click = false
    var speed by mutableFloatStateOf(0f); private set

    /** True once after a long press: the release of the finger is not a click then. */
    fun takeClick() = click.also { click = false }

    fun start(id: String) {
        key = id
        offset = 0f
        moved = false
        click = true
        order = siblings(id)
        start = order!!.indexOf(id)
    }

    fun drag(by: Float) {
        moved = true
        offset += by
        val info = list.layoutInfo
        val me = info.visibleItemsInfo.find { it.key == key } ?: return
        val center = me.offset + offset + me.size / 2
        speed = if (center < info.viewportStartOffset + 120) -12f else if (center > info.viewportEndOffset - 360) 12f else 0f
        val now = order ?: return
        val target = info.visibleItemsInfo.find { it.key != key && it.key in now && center.toInt() in it.offset..it.offset + it.size } ?: return
        val from = now.indexOf(key)
        val to = now.indexOf(target.key)
        order = now.toMutableList().apply { add(to, removeAt(from)) }
        offset += (me.offset - if (to > from) target.offset + target.size - me.size else target.offset)
    }

    /** Returns whether the item has been dragged at all. */
    fun stop(): Boolean {
        val id = key
        val to = order?.indexOf(id) ?: -1
        if (moved && id != null && to >= 0 && to != start) move(id, start, to)
        key = null
        order = null
        speed = 0f
        click = false
        return moved
    }
}

@Composable
fun rememberReorder(list: LazyListState, siblings: (String) -> List<String>, move: (id: String, from: Int, to: Int) -> Unit): Reorder {
    val ids by rememberUpdatedState(siblings)
    val act by rememberUpdatedState(move)
    val r = remember(list) { Reorder(list, { ids(it) }) { id, from, to -> act(id, from, to) } }
    LaunchedEffect(r.speed) {
        while (r.speed != 0f) {
            val by = list.scrollBy(r.speed)
            r.drag(by)
            if (by == 0f) break
            delay(16)
        }
    }
    return r
}

/** A long press opens a menu, and if the finger moves on, it takes the item along. */
fun Modifier.longPress(reorder: Reorder?, id: String, menu: () -> Unit): Modifier = composed {
    val haptic = LocalHapticFeedback.current
    val show by rememberUpdatedState(menu)
    pointerInput(reorder, id) {
        detectDragGesturesAfterLongPress(
            onDragStart = {
                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                if (reorder != null) reorder.start(id) else show()
            },
            onDrag = { change, by ->
                change.consume()
                reorder?.drag(by.y)
            },
            onDragEnd = { if (reorder?.stop() == false) show() },
            onDragCancel = { reorder?.stop() },
        )
    }
}
