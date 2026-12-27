package io.github.lnikitin.asterleo.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearWavyProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.TaskSort
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.core.day
import io.github.lnikitin.asterleo.core.done
import io.github.lnikitin.asterleo.core.open
import io.github.lnikitin.asterleo.core.suggestions
import io.github.lnikitin.asterleo.doneCount
import io.github.lnikitin.asterleo.fullText
import io.github.lnikitin.asterleo.inPhrase
import io.github.lnikitin.asterleo.label
import io.github.lnikitin.asterleo.taskCount
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.launch

/** Free space above the buttons at the top. */
@Composable
fun topSpace(rail: Boolean): Dp = if (rail) 12.dp else WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 8.dp

/** Steps of a task: finished and all. */
@Composable
fun stepCounts(): Map<String, Pair<Int, Int>> {
    val steps = LocalModel.current.db.steps
    return remember(steps) { steps.groupBy { it.taskId }.mapValues { (_, s) -> s.count { it.isDone } to s.size } }
}

/** My Day, Important, All, Completed or one list. */
@Composable
fun TaskListScreen(view: ViewRef, rail: Boolean) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val theme = LocalListTheme.current
    val scheme = MaterialTheme.colorScheme
    val db = model.db
    val today = model.today
    val list = view.listId?.let(db::list)
    val open = remember(db, view, today) { db.open(view, today) }
    val done = remember(db, view, today) { db.done(view, today) }
    val steps = stepCounts()
    val state = rememberLazyListState()
    val color = theme.foreground(scheme, LocalDark.current)
    val hidden by remember { derivedStateOf { state.firstVisibleItemIndex > 0 || state.firstVisibleItemScrollOffset > 120 } }
    val selected = (router.stack.lastOrNull { it is Screen.Task } as Screen.Task?)?.id
    var themes by remember { mutableStateOf(false) }
    var suggestions by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf(false) }
    val reorder = rememberReorder(state, { open.map { it.id } }) { _, from, to -> model.edit { reorder(Table.TASKS, open, from, to) } }
        .takeIf { list?.sort == null && view != ViewRef.All && view != ViewRef.Completed }

    Box(Modifier.fillMaxSize()) {
        Backdrop(theme, Modifier.fillMaxSize())
        Refreshable {
            LazyColumn(
                Modifier.fillMaxSize().testTag("tasks"), state, contentPadding = PaddingValues(16.dp, topSpace(rail) + 56.dp, 16.dp, barSpace(rail)),
                verticalArrangement = Arrangement.spacedBy(2.dp), horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                item("head") {
                    Column(Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(start = 8.dp, end = 8.dp, bottom = 14.dp)) {
                        Text(view.title(db), Modifier.semantics { heading() }, color, style = if (view == ViewRef.MyDay) Type.Huge else Type.Title)
                        val under = if (view == ViewRef.MyDay) today.fullText else if (list == null) null
                        else listOfNotNull(
                            taskCount(open.size), if (done.isEmpty()) null else doneCount(done.size), db.sharedList(list.id)?.let { tr("Members: {0}", db.people(it).size) },
                        ).joinToString(" · ")
                        if (under != null) Text(under, color = color, style = Type.Strong)
                    }
                }
                item("notice") { SyncNotice(Modifier.widthIn(max = 720.dp).padding(bottom = 10.dp)) }
                if (list != null && db.shared[list.id]?.locked == true) item("locked") { LockedNotice(Modifier.widthIn(max = 720.dp).padding(bottom = 10.dp)) }
                if (view == ViewRef.MyDay && done.isNotEmpty()) item("progress") { Progress(done.size, open.size) }
                if (list?.sort != null) item("sort") {
                    Row(Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(bottom = 8.dp)) {
                        Pill(tr("Sorted: {0}", list.sort.label.inPhrase()), { Icon(Icons.Close, tr("Clear sorting"), Modifier.size(18.dp)) }) {
                            model.edit { edit(Table.LISTS, list.id, "sort_by" to null) }
                        }
                    }
                }
                if (open.isEmpty() && (done.isEmpty() || view == ViewRef.MyDay)) item("empty") {
                    EmptyList(view, Modifier.widthIn(max = 720.dp).padding(bottom = 10.dp)) { suggestions = true }
                }

                fun rows(tasks: List<TaskItem>, reorder: Reorder?) = itemsIndexed(tasks, { _, t -> t.id }, { _, _ -> "task" }) { i, t ->
                    TaskRow(t, view, segment(i, tasks.size), Modifier.widthIn(max = 720.dp), steps[t.id], selected = t.id == selected, reorder = reorder)
                }
                /** Tasks that follow each other and have the same title form a section. */
                fun sections(tasks: List<TaskItem>, title: (TaskItem) -> String) {
                    var from = 0
                    while (from < tasks.size) {
                        val name = title(tasks[from])
                        val to = (from until tasks.size).firstOrNull { title(tasks[it]) != name } ?: tasks.size
                        val part = tasks.subList(from, to)
                        item("section ${part[0].id}") { SectionHead(name, "", Modifier.widthIn(max = 720.dp).padding(top = if (from == 0) 0.dp else 14.dp, bottom = 6.dp)) }
                        rows(part, null)
                        from = to
                    }
                }
                when (view) {
                    ViewRef.All -> sections(open) { db.list(it.listId)?.title.orEmpty() }
                    ViewRef.Completed -> sections(done) { it.completed.day().text(today) }
                    else -> {
                        val order = reorder?.order
                        val byId = open.associateBy { it.id }
                        rows(order?.mapNotNull(byId::get) ?: open, reorder)
                    }
                }
                if (view != ViewRef.Completed && done.isNotEmpty() && list?.showCompleted != false) {
                    val shown = db.settings["done_open"].bool != false
                    item("done") {
                        Row(Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(top = 10.dp, bottom = 8.dp).animateItem()) {
                            val turn by animateFloatAsState(if (shown) 180f else 0f, label = "turn")
                            Pill("${tr("Completed")}  ${done.size}", { Icon(Icons.Down, null, Modifier.size(20.dp).rotate(turn)) }) { model.edit { set("done_open", !shown) } }
                        }
                    }
                    if (shown) rows(done, null)
                }
            }
        }
        // The buttons stay where they are; the title comes up between them when the big one has gone.
        val shade by animateColorAsState(if (hidden) theme.background(scheme, LocalDark.current) else Color.Transparent, label = "shade")
        if (shade.alpha > 0f) Box(Modifier.fillMaxWidth().height(topSpace(rail) + 72.dp).background(Brush.verticalGradient(0f to shade, .7f to shade.copy(alpha = shade.alpha * .9f), 1f to shade.copy(alpha = 0f))))
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = topSpace(rail)), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            if (view != ViewRef.MyDay) RoundButton(Icons.Back, tr("Back"), router::back)
            Box(Modifier.weight(1f)) {
                androidx.compose.animation.AnimatedVisibility(hidden, enter = fadeIn(), exit = fadeOut()) {
                    Text(view.title(db), style = Type.Section, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            if (view == ViewRef.MyDay) RoundButton(Icons.Bulb, tr("Suggestions"), { suggestions = true })
            if (list != null && db.sharedList(list.id) != null) RoundButton(Icons.People, tr("Members"), { sharing = true }, Modifier.testTag("members"))
            if (list != null) SortButton(list)
            OptionsButton(view, list, { sharing = true }) { themes = true }
        }
    }
    if (themes) ThemeSheet(view) { themes = false }
    if (suggestions) SuggestionsSheet { suggestions = false }
    if (sharing && list != null) ShareSheet(list.id) { sharing = false }
}

/** Pulling a list down syncs at once. */
@Composable
fun Refreshable(content: @Composable () -> Unit) {
    val model = LocalModel.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    PullToRefreshBox(busy, { scope.launch { busy = true; model.sync(); busy = false } }, Modifier.fillMaxSize()) { content() }
}

@Composable
private fun Pill(text: String, icon: @Composable () -> Unit, onClick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Row(
        Modifier.clip(CircleShape).background(scheme.secondaryContainer).clickable(role = Role.Button, onClick = onClick).height(40.dp).padding(start = 16.dp, end = 12.dp),
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically,
    ) {
        androidx.compose.runtime.CompositionLocalProvider(androidx.compose.material3.LocalContentColor provides scheme.onSecondaryContainer) {
            Text(text, style = Type.Label)
            icon()
        }
    }
}

/** How much of the day is done. */
@Composable
private fun Progress(done: Int, open: Int) {
    val scheme = MaterialTheme.colorScheme
    val part by animateFloatAsState(done / (done + open).toFloat(), MaterialTheme.motionScheme.slowSpatialSpec(), label = "progress")
    Column(
        Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(bottom = 10.dp).clip(RoundedCornerShape(28.dp)).background(scheme.primaryContainer)
            .padding(start = 20.dp, end = 20.dp, top = 14.dp, bottom = 16.dp),
        Arrangement.spacedBy(8.dp),
    ) {
        Row {
            Text(tr("Done: {0} of {1}", done, done + open), Modifier.weight(1f), scheme.onPrimaryContainer, style = Type.Label)
            Text(if (open == 0) tr("All done") else tr("Left: {0}", open), color = scheme.onPrimaryContainer, style = Type.Label)
        }
        LinearWavyProgressIndicator({ part.coerceIn(0f, 1f) }, Modifier.fillMaxWidth(), scheme.primary, scheme.onPrimaryContainer.copy(alpha = .24f))
    }
}

@Composable
private fun EmptyList(view: ViewRef, modifier: Modifier, suggest: () -> Unit) {
    val model = LocalModel.current
    when (view) {
        ViewRef.MyDay -> {
            val finished = model.db.done(view, model.today).isNotEmpty()
            Empty(Icons.SunFilled, if (finished) tr("All done") else tr("Plan your day"),
                tr("Add the tasks you want to work on today. Tomorrow the list starts fresh."), modifier) {
                if (!model.db.suggestions(model.today).isEmpty) TextAction(tr("Suggestions"), suggest, Modifier.padding(top = 8.dp))
                val router = LocalRouter.current
                if (model.db.tasks.isEmpty()) TextAction(tr("Import from Microsoft To Do"), { router.open(Screen.Import) }, Modifier.padding(top = 8.dp).testTag("import"))
            }
        }
        ViewRef.Important -> Empty(Icons.StarFilled, tr("No important tasks"), tr("Star a task and it will appear here."), modifier)
        ViewRef.Assigned -> Empty(Icons.Person, tr("Nothing assigned to you"), tr("Tasks from shared lists that are assigned to you appear here."), modifier)
        ViewRef.Completed -> Empty(Icons.Done, tr("Nothing completed yet"), tr("Completed tasks appear here."), modifier)
        else -> Empty(Icons.List, tr("The list is empty"), tr("Add your first task with the button below."), modifier)
    }
}

@Composable
private fun SortButton(list: io.github.lnikitin.asterleo.core.TaskList) {
    val model = LocalModel.current
    var open by remember { mutableStateOf(false) }
    Box {
        RoundButton(Icons.Sort, tr("Sort"), { open = true })
        Menu(open, { open = false }) {
            for (s in listOf(null) + TaskSort.entries) MenuItem(s?.label ?: tr("Custom order"), null, checked = list.sort == s) {
                open = false
                model.edit { edit(Table.LISTS, list.id, "sort_by" to s?.key) }
            }
        }
    }
}

@Composable
fun OptionsButton(view: ViewRef, list: io.github.lnikitin.asterleo.core.TaskList?, share: () -> Unit = {}, chooseTheme: () -> Unit) {
    val model = LocalModel.current
    val router = LocalRouter.current
    var open by remember { mutableStateOf(false) }
    var naming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    Box {
        RoundButton(Icons.More, tr("List options"), { open = true }, narrow = true)
        Menu(open, { open = false }) {
            MenuItem(tr("Select tasks"), Icons.Select) { open = false; router.selection = emptySet() }
            MenuItem(tr("Theme"), Icons.Palette) { open = false; chooseTheme() }
            if (list != null) {
                MenuItem(if (list.showCompleted) tr("Hide completed") else tr("Show completed"), Icons.Eye) {
                    open = false
                    model.edit { edit(Table.LISTS, list.id, "show_completed" to !list.showCompleted) }
                }
                if (!list.isDefault) {
                    MenuItem(tr("Rename"), Icons.Pencil) { open = false; naming = true }
                    if (model.db.sharedList(list.id) == null) MenuItem(tr("Share list"), Icons.People) { open = false; share() }
                    HorizontalDivider(Modifier.padding(vertical = 4.dp))
                    DeleteItem(list) { open = false; deleting = true }
                }
            }
        }
    }
    if (naming && list != null) NameDialog(Naming.List(list.id, list.name)) { naming = false }
    if (deleting && list != null) DeleteListDialog(list, { deleting = false }) { router.close(Screen.List(view)) }
}
