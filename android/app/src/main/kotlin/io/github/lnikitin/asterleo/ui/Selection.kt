package io.github.lnikitin.asterleo.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.assignee
import io.github.lnikitin.asterleo.core.categories
import io.github.lnikitin.asterleo.core.categoryTone
import io.github.lnikitin.asterleo.core.isInMyDay
import io.github.lnikitin.asterleo.core.setCategories
import io.github.lnikitin.asterleo.core.setImportant
import io.github.lnikitin.asterleo.core.setMyDay
import io.github.lnikitin.asterleo.tr

/** What can be done with the chosen tasks. It takes the place of the bar with the sections. */
@Composable
fun SelectionBar(modifier: Modifier = Modifier) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    val db = model.db
    val today = model.today
    val chosen = router.selection.orEmpty()
    // They stay in the order in which they are on the screen.
    val order = router.choosable(db, today)
    val tasks = chosen.mapNotNull(db::task).sortedBy { t -> order.indexOf(t.id).let { if (it < 0) order.size else it } }
    var picking by remember { mutableStateOf(false) }
    var moving by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    var assigning by remember { mutableStateOf(false) }
    var sorting by remember { mutableStateOf(false) }
    fun done() { router.selection = null }
    fun act(body: Database.(TaskItem) -> Unit) {
        model.edit { for (t in tasks) body(t) }
        done()
    }
    Surface(modifier.widthIn(max = 520.dp).fillMaxWidth().height(64.dp).testTag("selection"), CircleShape, scheme.primaryContainer, scheme.onPrimaryContainer, shadowElevation = 6.dp) {
        Row(Modifier.padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Tool(Icons.Close, tr("Cancel"), Modifier.weight(1f)) { done() }
            val count = tr("Selected: {0}", tasks.size)
            Text("${tasks.size}", Modifier.widthIn(min = 28.dp).testTag("selected").semantics { contentDescription = count; liveRegion = LiveRegionMode.Polite }, style = Type.Section, textAlign = TextAlign.Center, maxLines = 1)
            val any = tasks.isNotEmpty()
            val inMyDay = any && tasks.all { db.isInMyDay(it, today) }
            Tool(if (inMyDay) Icons.SunFilled else Icons.Sun, if (inMyDay) tr("Remove from My Day") else tr("Add to My Day"), Modifier.weight(1f), any) { act { setMyDay(it.id, !inMyDay, today) } }
            Box(Modifier.weight(1f)) {
                Tool(Icons.Calendar, tr("Due date"), Modifier.fillMaxWidth(), any) { picking = true }
                ChoiceMenu(Picking.DUE.takeIf { picking }, tasks.mapNotNull { it.due }.minOrNull(), null, null, { picking = false }, { day -> act { setDue(it.id, day) } }, {}, {})
            }
            Box(Modifier.weight(1f)) {
                Tool(Icons.Folder, tr("Move to…"), Modifier.fillMaxWidth(), any) { moving = true }
                Menu(moving, { moving = false }) {
                    ListChoice(tasks.map { it.listId }.distinct().singleOrNull()) { list -> moving = false; act { if (it.listId != list) edit(Table.TASKS, it.id, "list_id" to list) } }
                }
            }
            Tool(Icons.Trash, tr("Delete"), Modifier.weight(1f).testTag("selection-delete"), any) { model.delete(tasks) { done() } }
            Box(Modifier.weight(1f)) {
                Tool(Icons.More, tr("Other actions"), Modifier.fillMaxWidth().testTag("selection-more")) { more = true }
                val shared = tasks.map { it.listId }.distinct().singleOrNull()?.let(db::sharedList)
                Menu(more, { more = false }) {
                    if (any) {
                        val finished = tasks.all { it.isDone }
                        val important = tasks.all { it.isImportant }
                        MenuItem(if (finished) tr("Mark as not completed") else tr("Mark as completed"), Icons.Done) { more = false; act { setDone(it.id, !finished) } }
                        // The first one comes last, and so it stays above the others.
                        MenuItem(if (important) tr("Remove importance") else tr("Mark as important"), Icons.Star) { more = false; model.edit { for (t in tasks.reversed()) setImportant(t.id, !important) }; done() }
                        MenuItem(tr("Categories"), Icons.Tag) { more = false; sorting = true }
                        if (shared != null) MenuItem(tr("Assign to"), Icons.PersonAdd) { more = false; assigning = true }
                        HorizontalDivider(Modifier.padding(vertical = 4.dp))
                    }
                    MenuItem(tr("Select all"), Icons.Select) { more = false; router.selection = order.toSet() }
                }
                if (shared != null) Menu(assigning, { assigning = false }) {
                    AssignChoice(shared, tasks.map { db.assignee(it)?.id }.distinct().singleOrNull()) { who -> assigning = false; act { assign(it.id, who) } }
                }
            }
        }
    }
    if (sorting) CategoriesSheet(tasks.map { it.id }) { sorting = false; done() }
}

/** A button of a bar */
@Composable
fun Tool(icon: ImageVector, label: String, modifier: Modifier = Modifier, enabled: Boolean = true, on: Boolean = false, act: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Box(
        modifier.height(48.dp).clip(CircleShape).background(if (on) scheme.secondaryContainer else Color.Transparent).clickable(enabled, role = Role.Button, onClick = act)
            .semantics { contentDescription = label }.alpha(if (enabled) 1f else .38f),
        Alignment.Center,
    ) { Icon(icon, null) }
}

/** Asks before tasks are deleted, if the user wants to be asked. */
@Composable
fun DeleteQuestion() {
    val model = LocalModel.current
    val (tasks, after) = model.leaving ?: return
    val one = tasks.singleOrNull()
    Question(
        if (one != null) tr("Delete task?") else tr("Delete selected tasks?"),
        if (one != null) tr("The task “{0}” will be deleted permanently.", one.title) else tr("Tasks to be deleted permanently: {0}", tasks.size),
        tr("Delete"), { model.leaving = null },
    ) {
        after()
        model.edit { for (t in tasks) delete(Table.TASKS, t.id) }
    }
}

// Categories

@Composable
fun CategoryDot(name: String) = Box(Modifier.size(10.dp).background(people[categoryTone(name)], CircleShape).clearAndSetSemantics {})

/** The categories of one or several tasks */
@Composable
fun CategoriesSheet(ids: List<String>, close: () -> Unit) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    val tasks = ids.mapNotNull(model.db::task)
    var name by remember { mutableStateOf("") }
    fun set(category: String, on: Boolean) = model.edit { for (t in tasks) setCategories(t.id, if (on) t.categories + category else t.categories - category) }
    fun add() {
        val new = name.trim()
        if (new.isEmpty()) return close()
        // The same name in other letters is no other category.
        set(model.db.categories.find { it.equals(new, ignoreCase = true) } ?: new, true)
        name = ""
    }
    Sheet(close) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp), Arrangement.spacedBy(16.dp)) {
            Text(tr("Categories"), Modifier.padding(horizontal = 8.dp), style = Type.Sheet, color = scheme.onSurface)
            val all = model.db.categories
            if (all.isNotEmpty()) FlowRow(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
                for (c in all) {
                    val on = tasks.isNotEmpty() && tasks.all { c in it.categories }
                    Chip(c, on, { set(c, !on) }, Modifier.testTag("category"), category = c)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                BasicTextField(
                    name, { name = it.replace("\n", "").take(100) }, Modifier.weight(1f).testTag("new-category"), textStyle = Type.Body.copy(color = scheme.onSurface), singleLine = true,
                    cursorBrush = SolidColor(scheme.primary), keyboardActions = KeyboardActions { add() },
                    keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
                    decorationBox = { field ->
                        Box(Modifier.background(scheme.surfaceContainerHighest, RoundedCornerShape(28.dp)).heightIn(min = 56.dp).padding(horizontal = 20.dp, vertical = 16.dp), Alignment.CenterStart) {
                            if (name.isEmpty()) Text(tr("New category"), style = Type.Body, color = scheme.onSurfaceVariant)
                            field()
                        }
                    },
                )
                val label = tr("Add category")
                Surface(::add, Modifier.size(56.dp).semantics { contentDescription = label }.testTag("category-add"), name.isNotBlank(), RoundedCornerShape(20.dp),
                    if (name.isBlank()) scheme.surfaceContainerHighest else scheme.primary, if (name.isBlank()) scheme.onSurfaceVariant else scheme.onPrimary) {
                    Box(contentAlignment = Alignment.Center) { Icon(Icons.Plus, null) }
                }
            }
        }
    }
}
