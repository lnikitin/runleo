package io.github.lnikitin.asterleo.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.Step
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.assignee
import io.github.lnikitin.asterleo.core.completer
import io.github.lnikitin.asterleo.core.day
import io.github.lnikitin.asterleo.core.isInMyDay
import io.github.lnikitin.asterleo.core.readNote
import io.github.lnikitin.asterleo.core.setImportant
import io.github.lnikitin.asterleo.core.setMyDay
import io.github.lnikitin.asterleo.dateYearText
import io.github.lnikitin.asterleo.inPhrase
import io.github.lnikitin.asterleo.label
import io.github.lnikitin.asterleo.reminderText
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr

/**
 * Everything about one task. Edits are saved as they are made.
 * @param pane it stands next to the list on a wide screen
 */
@Composable
fun TaskScreen(id: String, pane: Boolean = false) = key(id) { Task(id, pane) }

@Composable
private fun Task(id: String, pane: Boolean) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    val db = model.db
    val today = model.today
    val t = db.task(id) ?: return
    val steps = db.steps(id)
    val state = rememberLazyListState()
    val reorder = rememberReorder(state, { steps.map { it.id } }) { _, from, to -> model.edit { reorder(Table.STEPS, steps, from, to) } }
    var lists by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf<Picking?>(null) }
    var assigning by remember { mutableStateOf(false) }
    var sorting by remember { mutableStateOf(false) }
    val note = remember(t.note) { readNote(t.note) }
    val close = { router.close(Screen.Task(id)) }

    Column(Modifier.fillMaxSize().background(scheme.surfaceContainer).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)).imePadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            RoundButton(if (pane) Icons.Close else Icons.Back, if (pane) tr("Close") else tr("Back"), close, Modifier.testTag("task-close"))
            Box(Modifier.weight(1f), Alignment.Center) {
                val label = tr("Move to another list")
                Row(
                    Modifier.clip(CircleShape).background(scheme.secondaryContainer).clickable(onClickLabel = label, role = Role.Button) { lists = true }
                        .heightIn(min = 48.dp).padding(start = 20.dp, end = 12.dp),
                    Arrangement.spacedBy(8.dp), Alignment.CenterVertically,
                ) {
                    Text(db.list(t.listId)?.title.orEmpty(), Modifier.weight(1f, fill = false), style = Type.Label, color = scheme.onSecondaryContainer, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Icon(Icons.Down, null, Modifier.size(20.dp), scheme.onSecondaryContainer)
                }
                Menu(lists, { lists = false }) { ListChoice(t.listId) { list -> lists = false; model.edit { edit(Table.TASKS, id, "list_id" to list) } } }
            }
            RoundButton(if (t.isImportant) Icons.StarFilled else Icons.Star, if (t.isImportant) tr("Remove importance") else tr("Mark as important"),
                { model.edit { setImportant(id, !t.isImportant) } }, active = t.isImportant)
            RoundButton(Icons.Trash, tr("Delete task"), { model.delete(listOf(t), close) })
        }
        LazyColumn(Modifier.weight(1f).fillMaxWidth(), state, PaddingValues(16.dp, 8.dp, 16.dp, 24.dp), verticalArrangement = Arrangement.spacedBy(2.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            val wide = Modifier.widthIn(max = 640.dp).fillMaxWidth()
            item("title") {
                SyncedField(
                    t.title, "", 1000, Type.Title.copy(fontSize = 32.sp, lineHeight = 40.sp, color = scheme.onSurface, textDecoration = if (t.isDone) TextDecoration.LineThrough else null),
                    wide.padding(start = 8.dp, end = 8.dp, bottom = 14.dp).testTag("task-title"), required = true,
                ) { text, _ -> model.edit { edit(Table.TASKS, id, "title" to text) } }
            }
            val order = reorder.order
            val shown = if (order == null) steps else order.mapNotNull { x -> steps.find { it.id == x } }
            itemsIndexed(shown, { _, s -> s.id }) { i, s ->
                val dragged = reorder.key == s.id
                StepRow(s, t.listId, segment(i, shown.size + 1, 20.dp), reorder, wide.then(if (dragged) Modifier.zIndex(1f).graphicsLayer { translationY = reorder.offset }.shadow(8.dp, RoundedCornerShape(20.dp)) else Modifier.animateItem()))
            }
            item("new step") { NewStep(id, steps.isEmpty(), segment(shown.size, shown.size + 1, 20.dp), wide) }
            item("options") {
                Column(wide.padding(top = 14.dp), Arrangement.spacedBy(2.dp)) {
                    val shared = db.sharedList(t.listId)
                    val options = if (shared == null) 5 else 6
                    val inMyDay = db.isInMyDay(t, today)
                    val onDay = { model.edit { setMyDay(id, !inMyDay, today) } }
                    Option(Icons.SunFilled, tr("My Day"), null, inMyDay, segment(0, options, 20.dp), { onDay() }) { Switch(inMyDay, { onDay() }, thumbContent = if (inMyDay) { { Icon(Icons.Check, null, Modifier.size(16.dp)) } } else null) }
                    // Every menu opens next to its row.
                    @Composable
                    fun choice(what: Picking) = ChoiceMenu(picking.takeIf { it == what }, t.due, t.reminder, t.recurrence, { picking = null },
                        { model.edit { setDue(id, it) } }, { model.edit { setReminder(id, it) } }, { model.edit { setRecurrence(id, it) } })
                    Box {
                        Option(Icons.Bell, tr("Reminder"), t.reminder?.let { if (it.day() == today) "${tr("Today")}, ${reminderText(it, today)}" else reminderText(it, today) } ?: tr("None"), t.reminder != null, segment(1, options, 20.dp), { picking = Picking.REMINDER }, Modifier.testTag("reminder"))
                        choice(Picking.REMINDER)
                    }
                    Box {
                        Option(Icons.Calendar, tr("Due date"), t.due?.text(today) ?: tr("None"), t.due != null, segment(2, options, 20.dp), { picking = Picking.DUE }, Modifier.testTag("due"), late = !t.isDone && t.due != null && t.due < today)
                        choice(Picking.DUE)
                    }
                    Box {
                        Option(Icons.Repeat, tr("Repeat"), t.recurrence?.label ?: tr("Does not repeat"), t.recurrence != null, segment(3, options, 20.dp), { picking = Picking.RECURRENCE }, Modifier.testTag("repeat"))
                        choice(Picking.RECURRENCE)
                    }
                    Option(Icons.Tag, tr("Categories"), t.categories.joinToString().ifEmpty { tr("None") }, t.categories.isNotEmpty(), segment(4, options, 20.dp), { sorting = true }, Modifier.testTag("categories")) {
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) { for (c in t.categories.take(5)) CategoryDot(c) }
                    }
                    if (shared != null) Box {
                        val who = db.assignee(t)
                        Option(Icons.PersonAdd, tr("Assign to"), who?.title ?: tr("None"), who != null, segment(5, options, 20.dp), { assigning = true }, Modifier.testTag("assign")) { if (who != null) Face(who, 32.dp) }
                        Menu(assigning, { assigning = false }) { AssignChoice(shared, who?.id) { assigning = false; model.edit { assign(id, it) } } }
                    }
                }
            }
            val waiting = db.uploads(id)
            if (t.files.isNotEmpty() || waiting.isNotEmpty() || db.allowsFiles) item("files") { Files(t, waiting, wide.padding(top = 14.dp)) }
            noteText(note, wide) { router.open(Screen.Note(id)) }
            item("dates") {
                Text(if (t.isDone) tr("Completed: {0}", listOfNotNull(t.completed.day().text(today).inPhrase(), db.completer(t)?.title).joinToString()) else tr("Created: {0}", t.created.day().dateYearText),
                    wide.padding(top = 14.dp), style = Type.Tiny, color = scheme.onSurfaceVariant, textAlign = TextAlign.Center)
            }
        }
        BigButton(
            if (t.isDone) tr("Mark as not completed") else tr("Mark as completed"), { model.edit { setDone(id, !t.isDone) } },
            Modifier.widthIn(max = 672.dp).padding(horizontal = 16.dp).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)).padding(bottom = 8.dp).testTag("task-done"),
            main = !t.isDone, icon = if (t.isDone) null else Icons.Check,
        )
    }
    if (sorting) CategoriesSheet(listOf(id)) { sorting = false }
}

@Composable
private fun StepRow(s: Step, list: String, shape: Shape, reorder: Reorder, modifier: Modifier) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    var menu by remember { mutableStateOf(false) }
    Row(modifier.clip(shape).background(scheme.surfaceBright).longPress(reorder, s.id, remember { Held() }) { menu = true }.heightIn(min = 56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        DoneButton(s.title, s.isDone) { model.edit { edit(Table.STEPS, s.id, "is_completed" to !s.isDone) } }
        SyncedField(
            s.title, "", 1000, Type.Body.copy(color = if (s.isDone) scheme.onSurfaceVariant else scheme.onSurface, textDecoration = if (s.isDone) TextDecoration.LineThrough else null),
            Modifier.weight(1f).padding(vertical = 8.dp), required = true,
        ) { text, _ -> model.edit { edit(Table.STEPS, s.id, "title" to text) } }
        Box {
            val label = tr("Step actions")
            Box(Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button) { menu = true }.semantics { contentDescription = label }, Alignment.Center) { Icon(Icons.More, null, Modifier.size(20.dp), scheme.onSurfaceVariant) }
            Menu(menu, { menu = false }) {
                MenuItem(tr("Turn into a task"), Icons.Done) { menu = false; model.edit { addTask(s.title, list); delete(Table.STEPS, s.id) } }
                MenuItem(tr("Delete step"), Icons.Trash, danger = true) { menu = false; model.edit { delete(Table.STEPS, s.id) } }
            }
        }
    }
}

@Composable
private fun NewStep(task: String, first: Boolean, shape: Shape, modifier: Modifier) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    var text by remember { mutableStateOf("") }
    val hint = if (first) tr("Add step") else tr("Next step")
    Row(modifier.clip(shape).background(scheme.surfaceBright).heightIn(min = 56.dp).padding(start = 4.dp, end = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(52.dp), Alignment.Center) { Icon(Icons.Plus, null, tint = scheme.primary) }
        BasicTextField(
            text, { text = it.take(1000) }, Modifier.weight(1f).testTag("new-step"), textStyle = Type.Body.copy(color = scheme.onSurface), singleLine = true, cursorBrush = SolidColor(scheme.primary),
            keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences, imeAction = ImeAction.Next),
            keyboardActions = KeyboardActions {
                // The field stays, so that several steps can be added in a row.
                val step = text.trim()
                text = ""
                if (step.isNotEmpty()) model.edit { addStep(step, task) } else defaultKeyboardAction(ImeAction.Done)
            },
            decorationBox = { field -> Box { if (text.isEmpty()) Text(hint, style = Type.Strong, color = scheme.primary); field() } },
        )
    }
}

@Composable
private fun Option(
    icon: ImageVector, name: String, value: String?, on: Boolean, shape: Shape, act: () -> Unit, modifier: Modifier = Modifier, late: Boolean = false, tail: @Composable () -> Unit = {},
) {
    val scheme = MaterialTheme.colorScheme
    val focus = LocalFocusManager.current
    Row(
        // A text field above would open the keyboard again when the menu closes.
        modifier.fillMaxWidth().clip(shape).background(scheme.surfaceBright).clickable(role = Role.Button) { focus.clearFocus(); act() }.heightIn(min = 68.dp).padding(start = 16.dp, end = 20.dp),
        Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
    ) {
        Box(Modifier.size(40.dp).background(if (on) scheme.primaryContainer else scheme.surfaceContainerHighest, CircleShape), Alignment.Center) {
            Icon(icon, null, Modifier.size(22.dp), if (on) scheme.onPrimaryContainer else scheme.onSurfaceVariant)
        }
        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(name, style = Type.Strong, color = scheme.onSurface)
            if (value != null) Text(value, style = Type.Small, color = if (late) scheme.error else scheme.onSurfaceVariant)
        }
        tail()
    }
}
