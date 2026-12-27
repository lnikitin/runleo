package io.github.lnikitin.asterleo.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.search
import io.github.lnikitin.asterleo.tr

private enum class Filter(val label: String, val icon: () -> ImageVector, val passes: (TaskItem) -> Boolean) {
    IMPORTANT("Important tasks", { Icons.Star }, { it.isImportant }),
    DUE("With a due date", { Icons.Calendar }, { it.due != null }),
    NOTE("With a note", { Icons.Note }, { it.note.isNotBlank() }),
}

@Composable
fun SearchScreen() {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    var query by rememberSaveable { mutableStateOf("") }
    var filters by rememberSaveable { mutableStateOf(emptyList<Int>()) }
    val focus = remember { FocusRequester() }
    val keyboard = LocalFocusManager.current
    val text = query.trim()
    val chosen = filters.map { Filter.entries[it] }
    fun passes(t: TaskItem) = chosen.all { it.passes(t) }
    val found = remember(model.db, text) { model.db.search(text) }
    // The filters also work without a text.
    val tasks = (if (text.isEmpty() && chosen.isNotEmpty()) model.db.tasks.filter { !it.isDone } else found.tasks).filter(::passes)
    val inside = found.inside.filter { passes(it.first) }
    val steps = stepCounts()
    SideEffect { router.found = tasks.map { it.id } + inside.map { it.first.id } }
    LazyColumn(
        Modifier.fillMaxSize().background(scheme.surfaceContainer).imePadding(), contentPadding = PaddingValues(16.dp, topSpace(false), 16.dp, 32.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp), horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        val wide = Modifier.widthIn(max = 720.dp)
        item("field") {
            Row(wide.fillMaxWidth().heightIn(min = 56.dp).background(scheme.surfaceBright, CircleShape).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Round(Icons.Back, tr("Back"), router::back)
                BasicTextField(
                    query, { query = it }, Modifier.weight(1f).focusRequester(focus).testTag("query"), textStyle = Type.Body.copy(color = scheme.onSurface), singleLine = true,
                    cursorBrush = SolidColor(scheme.primary), keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search), keyboardActions = KeyboardActions { keyboard.clearFocus() },
                    decorationBox = { field -> Box { if (query.isEmpty()) Text(tr("Search tasks, steps and notes"), style = Type.Body, color = scheme.onSurfaceVariant, maxLines = 1); field() } },
                )
                if (query.isNotEmpty()) Round(Icons.Close, tr("Clear")) { query = ""; focus.requestFocus() }
            }
        }
        item("filters") {
            FlowRow(wide.fillMaxWidth().padding(vertical = 14.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
                for (f in Filter.entries) Chip(tr(f.label), f in chosen, { filters = if (f in chosen) filters - f.ordinal else filters + f.ordinal }, icon = f.icon())
            }
        }
        if (tasks.isNotEmpty()) {
            item("tasks") { SectionHead(tr("Tasks"), "${tasks.size}", wide.padding(bottom = 6.dp)) }
            itemsIndexed(tasks, { _, t -> t.id }) { i, t -> TaskRow(t, ViewRef.Completed, segment(i, tasks.size), wide, steps[t.id], query = text) }
        }
        if (inside.isNotEmpty()) {
            item("inside") { SectionHead(tr("In steps and notes"), "${inside.size}", wide.padding(top = 18.dp, bottom = 6.dp)) }
            itemsIndexed(inside, { _, x -> x.first.id }) { i, (t, line) -> TaskRow(t, ViewRef.Completed, segment(i, inside.size), wide, found = line, query = text) }
        }
        if (tasks.isEmpty() && inside.isEmpty() && (text.isNotEmpty() || chosen.isNotEmpty())) item("nothing") { Empty(Icons.Search, tr("Nothing found"), "", wide) }
    }
    LaunchedEffect(Unit) { if (query.isEmpty() && filters.isEmpty()) focus.requestFocus() }
}

@Composable
private fun Round(icon: ImageVector, label: String, act: () -> Unit) = Box(
    Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = act).semantics { contentDescription = label }, Alignment.Center,
) { Icon(icon, null, tint = MaterialTheme.colorScheme.onSurface) }
