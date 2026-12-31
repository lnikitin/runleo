package io.github.lnikitin.asterleo.ui

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.Draft
import io.github.lnikitin.asterleo.Model
import io.github.lnikitin.asterleo.core.Person
import io.github.lnikitin.asterleo.core.Recurrence
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.mention
import io.github.lnikitin.asterleo.core.setMyDay
import io.github.lnikitin.asterleo.core.string
import io.github.lnikitin.asterleo.core.suggestions
import io.github.lnikitin.asterleo.label
import io.github.lnikitin.asterleo.reminderText
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr
import java.io.File
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** @param scrim how dark the screen above the sheet gets */
@Composable
fun Sheet(close: () -> Unit, scrim: Float = .32f, content: @Composable ColumnScope.() -> Unit) = ModalBottomSheet(
    close, Modifier.semantics { testTagsAsResourceId = true },
    sheetState = rememberBottomSheetState(SheetValue.Hidden, setOf(SheetValue.Hidden, SheetValue.Expanded)),
    containerColor = MaterialTheme.colorScheme.surfaceContainerLow, scrimColor = MaterialTheme.colorScheme.scrim.copy(alpha = scrim),
    dragHandle = { BottomSheetDefaults.DragHandle(Modifier.semantics { contentDescription = tr("Close") }) }, content = content,
)

/** Asks once: when the user sets the first reminder or has the first shared list. */
@Composable
fun rememberNotificationPermission(): () -> Unit {
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    return {
        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
}

/** Quick entry above the keyboard. It stays open, so that several tasks can be added in a row. */
@Composable
fun NewTaskSheet(start: Draft, close: () -> Unit) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    val today = model.today
    var draft by remember { mutableStateOf(start) }
    val given = start.shared
    var title by remember { mutableStateOf(given?.title.orEmpty().let { TextFieldValue(it, TextRange(it.length)) }) }
    var note by remember { mutableStateOf(given?.note.orEmpty()) }
    var files by remember { mutableStateOf(given?.files.orEmpty()) }
    val context = LocalContext.current
    var reminder by remember { mutableStateOf<Long?>(null) }
    var rule by remember { mutableStateOf<Recurrence?>(null) }
    var picking by remember { mutableStateOf<Picking?>(null) }
    var lists by remember { mutableStateOf(false) }
    var assigning by remember { mutableStateOf(false) }
    var picked by remember { mutableStateOf<String?>(null) }
    var tall by remember { mutableIntStateOf(0) }
    val shared = draft.list?.let(model.db::sharedList)
    // The members of another list have other ids.
    val who = shared?.let { list -> model.db.people(list).find { it.id == picked } }
    /** “@” and the beginning of a name */
    val meant = shared?.let { mention(title.text, model.db.people(it)) }
    val focus = remember { FocusRequester() }
    fun choose(p: Person) {
        val rest = meant!!.first
        picked = p.id
        title = (if (rest.isEmpty()) "" else "$rest ").let { TextFieldValue(it, TextRange(it.length)) }
    }
    fun add() {
        val text = title.text.trim().take(1000)
        if (text.isEmpty()) return close()
        if (meant != null && !text.endsWith("@")) return choose(meant.second[0])
        val id = model.edit { addTask(text, draft.list, draft.important, draft.myDay, draft.due, reminder, rule, today, who?.id)?.also { if (note.isNotEmpty()) setNote(it, note, "") } }
        if (given != null) {
            if (id != null && files.isNotEmpty()) model.addFiles(id, files)
            // The user goes back to where the task has come from.
            Toast.makeText(context, tr("Tasks added: {0}", 1), Toast.LENGTH_SHORT).show()
            close()
            (context as? Activity)?.moveTaskToBack(true)
            return
        }
        title = TextFieldValue()
        picked = null
        reminder = null
        rule = null
    }
    Sheet(close) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            BasicTextField(
                title, { title = it.copy(text = it.text.replace('\n', ' ')) }, Modifier.weight(1f).focusRequester(focus).testTag("new-task"), textStyle = Type.Body.copy(color = scheme.onSurface),
                cursorBrush = SolidColor(scheme.primary), maxLines = 4, keyboardActions = KeyboardActions { add() },
                keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
                decorationBox = { field ->
                    Box(Modifier.background(scheme.surfaceContainerHighest, RoundedCornerShape(28.dp)).heightIn(min = 56.dp).padding(horizontal = 20.dp, vertical = 16.dp), Alignment.CenterStart) {
                        if (title.text.isEmpty()) Text(tr("Add a task"), style = Type.Body, color = scheme.onSurfaceVariant)
                        field()
                    }
                },
            )
            val label = tr("Add")
            Surface(::add, Modifier.size(56.dp).semantics { contentDescription = label }.testTag("new-task-add"), title.text.isNotBlank(), RoundedCornerShape(20.dp),
                if (title.text.isBlank()) scheme.surfaceContainerHighest else scheme.primary, if (title.text.isBlank()) scheme.onSurfaceVariant else scheme.onPrimary) {
                Box(contentAlignment = Alignment.Center) { Icon(Icons.Up, null) }
            }
        }
        // The sheet keeps its height while the members take the place of the other buttons.
        val room = if (meant == null) 0.dp else with(LocalDensity.current) { tall.toDp() }
        FlowRow(
            Modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 16.dp).onSizeChanged { if (meant == null) tall = it.height }.heightIn(min = room),
            Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp),
        ) {
            if (meant != null) {
                for (p in meant.second.take(8)) Chip(p.title, false, { choose(p) }, Modifier.testTag("mention"), person = p)
                return@FlowRow
            }
            Chip(tr("My Day"), draft.myDay, { draft = draft.copy(myDay = !draft.myDay) }, icon = if (draft.myDay) Icons.SunFilled else Icons.Sun)
            Chip(draft.due?.text(today) ?: tr("Due date"), draft.due != null, { picking = Picking.DUE }, icon = Icons.Calendar)
            Chip(reminder?.let { reminderText(it, today) } ?: tr("Reminder"), reminder != null, { picking = Picking.REMINDER }, icon = Icons.Bell)
            Chip(rule?.label ?: tr("Repeat"), rule != null, { picking = Picking.RECURRENCE }, icon = Icons.Repeat)
            Box {
                val list = draft.list?.let(model.db::list) ?: model.db.defaultList
                Chip(list?.title.orEmpty(), draft.list != null, { lists = true }, icon = if (list?.isDefault == false) Icons.List else Icons.Home)
                Menu(lists, { lists = false }) { ListChoice(list?.id) { lists = false; draft = draft.copy(list = it) } }
            }
            if (note.isNotEmpty()) Chip(tr("Note"), true, { note = "" }, Modifier.testTag("shared-note"), icon = Icons.Note)
            if (files.isNotEmpty()) Chip("${tr("Files")}: ${files.size}", true, { files = emptyList() }, Modifier.testTag("shared-files"), icon = Icons.Attach)
            if (shared != null) Box {
                Chip(who?.title ?: tr("Assign to"), who != null, { assigning = true }, icon = Icons.PersonAdd, person = who)
                Menu(assigning, { assigning = false }) { AssignChoice(shared, who?.id) { assigning = false; picked = it } }
            }
            ChoiceMenu(picking, draft.due, reminder, rule, { picking = null }, { draft = draft.copy(due = it) }, { reminder = it }, { rule = it })
        }
        LaunchedEffect(Unit) { focus.requestFocus() }
    }
}

/** Choice of a theme. The list above the sheet changes at once. */
@Composable
fun ThemeSheet(view: ViewRef, close: () -> Unit) {
    val model = LocalModel.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val scheme = MaterialTheme.colorScheme
    val current = model.db.listTheme(view, context.filesDir)
    val key = if (current.photo != null || current.wallpaper) null else current.id
    var part by remember { mutableIntStateOf(if (current.photo != null) 2 else if (current.picture || current.id.isEmpty()) 0 else 1) }
    fun set(id: String?, wallpaper: Boolean = false) = model.edit {
        settings[ListTheme.photoKey(view)].string?.let { File(context.filesDir, it).delete() }
        set(ListTheme.photoKey(view), null)
        set(ListTheme.wallpaperKey(view), wallpaper.takeIf { it })
        if (!wallpaper && theme(view) != id) setTheme(view, id)
    }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> if (uri != null) scope.launch { usePhoto(context, model, view, uri) } }
    Sheet(close, scrim = 0f) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp), Arrangement.spacedBy(16.dp)) {
            Text(tr("Theme"), Modifier.padding(horizontal = 8.dp), style = Type.Sheet, color = scheme.onSurface)
            Connected(listOf(tr("Pictures"), tr("Colors"), tr("Your photo")), part) { part = it }
            when (part) {
                0 -> Grid(ListTheme.all.filter { it.picture }.map { t -> Tile(tr(t.name), t.id == key, theme = t) { set(t.id) } } + listOfNotNull(
                    if (Build.VERSION.SDK_INT >= 31) Tile(tr("Wallpaper colors"), current.wallpaper, Icons.Palette) { set(null, wallpaper = true) } else null,
                    Tile(tr("No picture"), key == "", Icons.None) { set(null) }))
                1 -> {
                    Swatches(ListTheme.all.filter { !it.picture && it.light == null }, key) { set(it) }
                    Text(tr("Light shades"), Modifier.padding(horizontal = 8.dp), style = Type.Section, color = scheme.primary)
                    Swatches(ListTheme.all.filter { it.light != null }, key) { set(it) }
                }
                2 -> {
                    if (current.photo != null) ThemeSample(current, Modifier.fillMaxWidth().height(180.dp).clip(RoundedCornerShape(28.dp)))
                    Text(tr("The photo stays on this phone. Other devices show the theme chosen before it."), Modifier.padding(horizontal = 8.dp), style = Type.Small, color = scheme.onSurfaceVariant)
                    BigButton(if (current.photo == null) tr("Choose a photo") else tr("Choose another photo"),
                        { pick.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }, icon = Icons.Photo)
                    if (current.photo != null) BigButton(tr("Remove the photo"), { set(model.db.theme(view)) }, main = false)
                }
            }
        }
    }
}

private class Tile(val name: String, val on: Boolean, val icon: ImageVector? = null, val theme: ListTheme? = null, val choose: () -> Unit)

@Composable
private fun Grid(tiles: List<Tile>) {
    val scheme = MaterialTheme.colorScheme
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        for (line in tiles.chunked(3)) Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            for (t in line) Column(Modifier.weight(1f).clip(RoundedCornerShape(16.dp)).clickable(role = Role.RadioButton, onClick = t.choose).semantics { selected = t.on }.testTag("theme-${t.theme?.id ?: "other"}"), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
                val shape = RoundedCornerShape(if (t.on) 28.dp else 16.dp)
                Box(Modifier.fillMaxWidth().height(76.dp).then(if (t.on) Modifier.border(3.dp, scheme.primary, shape).padding(5.dp) else Modifier), Alignment.Center) {
                    val inner = RoundedCornerShape(if (t.on) 23.dp else 16.dp)
                    if (t.theme != null) ThemeSample(t.theme, Modifier.matchParentSize().clip(inner))
                    else Box(Modifier.matchParentSize().background(scheme.surfaceContainerHighest, inner), Alignment.Center) { if (!t.on) Icon(t.icon!!, null, tint = scheme.onSurfaceVariant) }
                    if (t.on) Tick()
                }
                Text(t.name, style = Type.Tiny.copy(fontWeight = if (t.on) FontWeight.Bold else FontWeight.Medium), color = scheme.onSurface, textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            repeat(3 - line.size) { Box(Modifier.weight(1f)) }
        }
    }
}

@Composable
private fun Tick() = Box(Modifier.size(36.dp).background(MaterialTheme.colorScheme.primary, MaterialShapes.Cookie9Sided.toShape()), Alignment.Center) {
    Icon(Icons.Check, null, Modifier.size(20.dp), MaterialTheme.colorScheme.onPrimary)
}

@Composable
private fun Swatches(themes: List<ListTheme>, chosen: String?, choose: (String) -> Unit) = Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
    for (t in themes) {
        val on = t.id == chosen
        val name = tr(t.name)
        Box(
            Modifier.weight(1f).heightIn(min = 48.dp).clip(CircleShape).clickable(role = Role.RadioButton) { choose(t.id) }.semantics { contentDescription = name; selected = on }.testTag("theme-${t.id}"),
            Alignment.Center,
        ) {
            Box(Modifier.size(36.dp).background(t.light ?: t.tint, if (on) MaterialShapes.Cookie9Sided.toShape() else CircleShape).border(1.dp, Color(0x22000000), if (on) MaterialShapes.Cookie9Sided.toShape() else CircleShape), Alignment.Center) {
                if (on) Icon(Icons.Check, null, Modifier.size(18.dp), if (t.light == null) Color.White else t.tint)
            }
        }
    }
}

/** Keeps a copy that is large enough for the screen, without the place and other details of the photo. */
private suspend fun usePhoto(context: android.content.Context, model: Model, view: ViewRef, uri: Uri) {
    val name = "photo-${UUID.randomUUID()}.jpg"
    val saved = withContext(Dispatchers.IO) {
        runCatching {
            val side = 2000
            val bitmap = if (Build.VERSION.SDK_INT >= 28) {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
                    val part = minOf(1f, side.toFloat() / maxOf(info.size.width, info.size.height))
                    decoder.setTargetSize((info.size.width * part).toInt(), (info.size.height * part).toInt())
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                }
            } else {
                val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                context.contentResolver.openInputStream(uri).use { BitmapFactory.decodeStream(it, null, size) }
                val options = BitmapFactory.Options().apply { inSampleSize = maxOf(1, maxOf(size.outWidth, size.outHeight) / side) }
                context.contentResolver.openInputStream(uri).use { BitmapFactory.decodeStream(it, null, options)!! }
            }
            File(context.filesDir, name).outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        }.isSuccess
    }
    if (saved) model.edit {
        settings[ListTheme.photoKey(view)].string?.let { File(context.filesDir, it).delete() }
        set(ListTheme.photoKey(view), name)
        set(ListTheme.wallpaperKey(view), null)
    }
}

/** Tasks that may be worth adding to My Day. */
@Composable
fun SuggestionsSheet(close: () -> Unit) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    val s = model.db.suggestions(model.today)
    Sheet(close) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp), Arrangement.spacedBy(8.dp)) {
            Text(tr("Suggestions"), Modifier.padding(horizontal = 8.dp, vertical = 8.dp), style = Type.Sheet, color = scheme.onSurface)
            if (s.isEmpty) Text(tr("No suggestions"), Modifier.padding(horizontal = 8.dp), style = Type.Body, color = scheme.onSurfaceVariant)
            for ((title, tasks) in listOf(tr("Due today or earlier") to s.due, tr("Not finished on previous days") to s.earlier, tr("Recently added") to s.recent)) {
                if (tasks.isEmpty()) continue
                Text(title, Modifier.padding(start = 8.dp, top = 8.dp), style = Type.Section, color = scheme.primary)
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) { tasks.forEachIndexed { i, t -> Suggestion(t, segment(i, tasks.size)) } }
            }
        }
    }
}

@Composable
private fun Suggestion(t: TaskItem, shape: androidx.compose.ui.graphics.Shape) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    Row(
        Modifier.fillMaxWidth().clip(shape).background(scheme.surfaceBright).clickable(onClickLabel = tr("Add to My Day"), role = Role.Button) { model.edit { setMyDay(t.id, true, model.today) } }
            .heightIn(min = 60.dp).padding(start = 20.dp, end = 12.dp),
        Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(vertical = 10.dp)) {
            Text(t.title, style = Type.Strong, color = scheme.onSurface)
            Text(listOfNotNull(model.db.list(t.listId)?.title, t.due?.text(model.today)).joinToString(" · "), style = Type.Small, color = scheme.onSurfaceVariant)
        }
        Box(Modifier.size(40.dp).background(scheme.secondaryContainer, CircleShape), Alignment.Center) { Icon(Icons.Plus, null, tint = scheme.onSecondaryContainer) }
    }
}
