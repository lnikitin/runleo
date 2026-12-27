package io.github.lnikitin.asterleo.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.ListGroup
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.TaskList
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.core.done
import io.github.lnikitin.asterleo.core.open
import io.github.lnikitin.asterleo.core.shows
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr

/** Built-in views, lists and groups. */
@Composable
fun ListsScreen(rail: Boolean) {
    val model = LocalModel.current
    val db = model.db
    val own = remember(db) { db.lists.filter { !it.isDefault } }
    val groups = db.groups
    val known = remember(db) { groups.map { it.id }.toSet() }
    val counts = remember(db) { db.open(ViewRef.All).groupingBy { it.listId }.eachCount() }
    val state = rememberLazyListState()
    /** The lists of a group, or those without one. */
    fun inGroup(id: String?) = own.filter { it.groupId.takeIf(known::contains) == id }
    fun siblings(id: String) = inGroup(own.find { it.id == id }?.groupId.takeIf(known::contains))
    val reorder = rememberReorder(state, { id -> siblings(id).map { it.id } }) { id, from, to -> model.edit { reorder(Table.LISTS, siblings(id), from, to) } }
    Refreshable {
        LazyColumn(
            Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surfaceContainer), state,
            contentPadding = PaddingValues(16.dp, topSpace(rail), 16.dp, if (rail) 96.dp else barSpace(false)),
            verticalArrangement = Arrangement.spacedBy(2.dp), horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            item("search") { SearchBar(Modifier.widthIn(max = 720.dp).padding(bottom = 14.dp)) }
            item("notice") { SyncNotice(Modifier.widthIn(max = 720.dp).padding(bottom = 14.dp)) }
            item("tiles") { Tiles(Modifier.widthIn(max = 720.dp).padding(bottom = 14.dp)) }

            fun rows(all: List<TaskList>) {
                val order = reorder.order?.takeIf { o -> all.any { it.id in o } }
                val lists = if (order == null) all else all.sortedBy { order.indexOf(it.id) }
                itemsIndexed(lists, { _, l -> l.id }, { _, _ -> "list" }) { i, l ->
                    val dragged = reorder.key == l.id
                    ListRow(
                        l, counts[l.id] ?: 0, groups, reorder, segment(i, lists.size),
                        Modifier.widthIn(max = 720.dp).then(if (dragged) Modifier.zIndex(1f).graphicsLayer { translationY = reorder.offset }.shadow(8.dp, RoundedCornerShape(24.dp)) else Modifier.animateItem()),
                    )
                }
            }
            rows(inGroup(null))
            for (g in groups) {
                val open = db.settings["group_${g.id}"].bool != false
                item("group ${g.id}") { GroupHead(g, open, Modifier.widthIn(max = 720.dp).padding(top = 14.dp).animateItem()) }
                if (open) rows(inGroup(g.id))
            }
        }
    }
}

@Composable
private fun SearchBar(modifier: Modifier) {
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    val name = LocalModel.current.db.username
    Row(modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Row(
            Modifier.weight(1f).heightIn(min = 56.dp).clip(CircleShape).background(scheme.surfaceBright).clickable(role = Role.Button) { router.open(Screen.Search) }
                .testTag("search").padding(horizontal = 20.dp),
            Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
        ) {
            Icon(Icons.Search, null, tint = scheme.onSurfaceVariant)
            Text(tr("Search tasks"), style = Type.Body, color = scheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        val label = tr("Account and settings")
        Box(
            Modifier.size(56.dp).clip(CircleShape).background(scheme.primaryContainer).clickable(role = Role.Button) { router.open(Screen.Settings) }
                .testTag("settings").semantics { contentDescription = label }, Alignment.Center,
        ) { Text(name.take(1).uppercase(), style = Type.Section.copy(fontSize = 20.sp), color = scheme.onPrimaryContainer) }
    }
}

@Composable
private fun Tiles(modifier: Modifier) {
    val db = LocalModel.current.db
    val scheme = MaterialTheme.colorScheme
    val home = db.defaultList?.let { ViewRef.Of(it.id) }
    val today = LocalModel.current.today
    // The user can hide them in the settings, so there may be any number.
    val tiles = listOfNotNull<@Composable (Modifier) -> Unit>(
        if (db.shows(ViewRef.Important, today)) { m -> Tile(ViewRef.Important, Icons.Star, db.open(ViewRef.Important, today).size, scheme.tertiaryContainer, scheme.onTertiaryContainer, m) } else null,
        if (home != null) { m -> Tile(home, Icons.Home, db.open(home, today).size, scheme.primaryContainer, scheme.onPrimaryContainer, m) } else null,
        if (db.shows(ViewRef.All, today)) { m -> Tile(ViewRef.All, Icons.Infinity, db.open(ViewRef.All, today).size, scheme.secondaryContainer, scheme.onSecondaryContainer, m) } else null,
        if (db.shows(ViewRef.Completed, today)) { m -> Tile(ViewRef.Completed, Icons.Done, db.done(ViewRef.Completed, today).size, scheme.surfaceContainerHighest, scheme.onSurfaceVariant, m) } else null,
        if (db.shared.isNotEmpty() && db.shows(ViewRef.Assigned, today)) { m -> Tile(ViewRef.Assigned, Icons.Person, db.open(ViewRef.Assigned, today).size, scheme.surfaceBright, scheme.onSurface, m) } else null,
    )
    Column(modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
        for (row in tiles.chunked(2)) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { for (tile in row) tile(Modifier.weight(1f)) }
    }
}

@Composable
private fun Tile(view: ViewRef, icon: ImageVector, count: Int, back: Color, front: Color, modifier: Modifier) {
    val router = LocalRouter.current
    Column(
        modifier.heightIn(min = 92.dp).clip(RoundedCornerShape(28.dp)).background(back).clickable(role = Role.Button) { router.open(Screen.List(view)) }
            .testTag("tile-${view.kind}").semantics(mergeDescendants = true) {}.padding(horizontal = 18.dp, vertical = 14.dp),
        Arrangement.SpaceBetween,
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = front)
            Box(Modifier.weight(1f))
            Text("$count", style = Type.Title.copy(fontSize = 28.sp, lineHeight = 32.sp), color = front)
        }
        Text(view.title(LocalModel.current.db), style = Type.Section, color = front, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun ListRow(l: TaskList, count: Int, groups: List<ListGroup>, reorder: Reorder, shape: androidx.compose.ui.graphics.Shape, modifier: Modifier) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    val theme = model.db.listTheme(ViewRef.Of(l.id), androidx.compose.ui.platform.LocalContext.current.filesDir)
    val held = remember { Held() }
    var menu by remember { mutableStateOf(false) }
    var naming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var theming by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf(false) }
    Row(
        modifier.fillMaxWidth().heightIn(min = 72.dp).clip(if (reorder.key == l.id) RoundedCornerShape(24.dp) else shape).background(scheme.surfaceBright)
            .longPress(reorder, l.id, held) { menu = true }
            .clickable { if (!held.now && !menu) router.open(Screen.List(ViewRef.Of(l.id))) }
            .padding(start = 16.dp, end = 20.dp, top = 8.dp, bottom = 8.dp),
        Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
    ) {
        ThemeSample(theme, Modifier.size(48.dp).clip(themeShape(theme)))
        Text(l.shownTitle, Modifier.weight(1f), style = Type.Strong, color = scheme.onSurface, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Box {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                if (model.db.sharedList(l.id) != null) Icon(Icons.People, tr("Shared list"), Modifier.size(20.dp), scheme.onSurfaceVariant)
                if (count > 0) Text("$count", style = Type.Label, color = scheme.onSurfaceVariant)
            }
            Menu(menu, { menu = false }) {
                fun act(body: () -> Unit) = { menu = false; body() }
                MenuItem(tr("Theme"), Icons.Palette, onClick = act { theming = true })
                MenuItem(tr("Rename"), Icons.Pencil, onClick = act { naming = true })
                for (g in groups) if (g.id != l.groupId) MenuItem(tr("Move to group “{0}”", g.name), Icons.Folder, onClick = act { model.edit { edit(Table.LISTS, l.id, "group_id" to g.id) } })
                if (l.groupId != null) MenuItem(tr("Remove from group"), Icons.Close, onClick = act { model.edit { edit(Table.LISTS, l.id, "group_id" to null) } })
                MenuItem(if (model.db.sharedList(l.id) == null) tr("Share list") else tr("Members"), Icons.People, onClick = act { sharing = true })
                HorizontalDivider(Modifier.padding(vertical = 4.dp))
                DeleteItem(l, act { deleting = true })
            }
        }
    }
    if (naming) NameDialog(Naming.List(l.id, l.name)) { naming = false }
    if (deleting) DeleteListDialog(l, { deleting = false })
    if (theming) ThemeSheet(ViewRef.Of(l.id)) { theming = false }
    if (sharing) ShareSheet(l.id) { sharing = false }
}

@Composable
private fun GroupHead(g: ListGroup, open: Boolean, modifier: Modifier) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    val turn by animateFloatAsState(if (open) 0f else -90f, label = "turn")
    var menu by remember { mutableStateOf(false) }
    var naming by remember { mutableStateOf<Naming?>(null) }
    Row(
        modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).combinedClickable(onLongClick = { menu = true }) { model.edit { set("group_${g.id}", !open) } }
            .heightIn(min = 48.dp).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(g.name, Modifier.weight(1f), style = Type.Section, color = scheme.primary)
        Box {
            Icon(Icons.Down, null, Modifier.size(20.dp).rotate(turn), scheme.primary)
            Menu(menu, { menu = false }) {
                MenuItem(tr("New list in group"), Icons.Plus) { menu = false; naming = Naming.NewList(g.id) }
                MenuItem(tr("Rename"), Icons.Pencil) { menu = false; naming = Naming.Group(g.id, g.name) }
                MenuItem(tr("Ungroup"), Icons.Folder) { menu = false; model.edit { deleteGroup(g.id) } }
            }
        }
    }
    naming?.let { NameDialog(it) { naming = null } }
}

/** What the name in the dialog is for. */
sealed interface Naming {
    data class NewList(val group: String? = null) : Naming
    data object NewGroup : Naming
    data class List(val id: String, val name: String) : Naming
    data class Group(val id: String, val name: String) : Naming
}

@Composable
fun NameDialog(what: Naming, close: () -> Unit) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val old = when (what) { is Naming.List -> what.name; is Naming.Group -> what.name; else -> "" }
    var name by remember { mutableStateOf(TextFieldValue(old, TextRange(old.length))) }
    val focus = remember { FocusRequester() }
    fun save() {
        val text = name.text.trim().take(200)
        close()
        if (text.isEmpty()) return
        when (what) {
            is Naming.NewList -> router.open(Screen.List(ViewRef.Of(model.edit { addList(text, what.group) })))
            Naming.NewGroup -> model.edit { addGroup(text) }
            is Naming.List -> model.rename(Table.LISTS, what.id, text)
            is Naming.Group -> model.rename(Table.GROUPS, what.id, text)
        }
    }
    val title = when (what) {
        is Naming.NewList -> tr("New list")
        Naming.NewGroup -> tr("New group")
        is Naming.Group -> tr("Group name")
        is Naming.List -> tr("List name")
    }
    AlertDialog(
        close, { TextAction(tr("Save"), ::save, Modifier.testTag("name-save")) }, dismissButton = { TextAction(tr("Cancel"), close) },
        title = { Text(title, style = Type.Sheet) },
        text = {
            OutlinedTextField(
                name, { name = it }, Modifier.fillMaxWidth().focusRequester(focus).testTag("name"), textStyle = Type.Body, singleLine = true, shape = RoundedCornerShape(20.dp),
                keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences, imeAction = ImeAction.Done), keyboardActions = KeyboardActions { save() },
            )
        },
    )
    LaunchedEffect(Unit) { focus.requestFocus() }
}

@Composable
fun DeleteListDialog(list: TaskList, close: () -> Unit, done: () -> Unit = {}) {
    val model = LocalModel.current
    if (model.db.sharedList(list.id) != null) return LeaveDialog(list, close, done)
    Question(tr("Delete list?"), tr("“{0}” and all its tasks will be deleted permanently.", list.shownTitle), tr("Delete"), close) {
        done()
        model.edit { deleteList(list.id) }
    }
}

@Composable
fun Question(title: String, text: String, yes: String, close: () -> Unit, act: () -> Unit) = AlertDialog(
    close, { TextAction(yes, { close(); act() }, Modifier.semantics { testTagsAsResourceId = true }.testTag("yes"), MaterialTheme.colorScheme.error) }, dismissButton = { TextAction(tr("Cancel"), close) },
    title = { Text(title, style = Type.Sheet) }, text = { Text(text, style = Type.Body) },
)
