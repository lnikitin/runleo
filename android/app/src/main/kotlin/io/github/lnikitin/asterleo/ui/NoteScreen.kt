package io.github.lnikitin.asterleo.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.Ink
import io.github.lnikitin.asterleo.core.LineKind
import io.github.lnikitin.asterleo.core.NoteDraft
import io.github.lnikitin.asterleo.core.NoteLine
import io.github.lnikitin.asterleo.core.Style
import io.github.lnikitin.asterleo.core.addresses
import io.github.lnikitin.asterleo.core.safeAddress
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.delay

private fun style(styles: Set<Style>, kind: LineKind = LineKind.TEXT) = SpanStyle(
    fontWeight = if (Style.BOLD in styles) FontWeight.Bold else if (kind == LineKind.HEADING || kind == LineKind.SUBHEADING) FontWeight.SemiBold else null,
    fontStyle = if (Style.ITALIC in styles) FontStyle.Italic else null,
    textDecoration = if (Style.UNDERLINE in styles) TextDecoration.Underline else null,
    fontSize = when (kind) { LineKind.HEADING -> 22.sp; LineKind.SUBHEADING -> 18.sp; else -> TextUnit.Unspecified },
)

// Reading

/** The note in the details of a task. A tap opens the screen where it is written, and one on a link opens the link. */
fun LazyListScope.noteText(lines: List<NoteLine>, modifier: Modifier, open: () -> Unit) {
    // Only what is on the screen is laid out, so a long note stands in several parts.
    val parts = if (lines.all { it.spans.isEmpty() }) listOf(emptyList()) else lines.chunked(200)
    itemsIndexed(parts, { i, _ -> "note $i" }, { _, _ -> "note" }) { i, part ->
        val scheme = MaterialTheme.colorScheme
        Column(
            modifier.padding(top = if (i == 0) 14.dp else 0.dp).testTag(if (i == 0) "task-note" else "").clip(segment(i, parts.size, 20.dp)).background(scheme.surfaceBright)
                .clickable(onClickLabel = tr("Note"), role = Role.Button, onClick = open).heightIn(min = 88.dp).padding(horizontal = 20.dp, vertical = 14.dp),
            Arrangement.spacedBy(2.dp),
        ) {
            if (part.isEmpty()) Text(tr("Add note"), style = Type.Body, color = scheme.onSurfaceVariant)
            else if (i == 0) Text(tr("Note"), Modifier.padding(bottom = 2.dp), style = Type.Tiny.copy(fontWeight = FontWeight.SemiBold), color = scheme.primary)
            for (line in part) {
                val heading = line.kind == LineKind.HEADING || line.kind == LineKind.SUBHEADING
                Row(Modifier.padding(start = (line.level * 20).dp, top = if (heading) 6.dp else 0.dp)) {
                    if (line.kind == LineKind.BULLET) Text("•", Modifier.widthIn(min = 20.dp), scheme.onSurface, style = Type.Body)
                    if (line.kind == LineKind.NUMBER) Text("${line.number}.", Modifier.widthIn(min = 24.dp).padding(end = 6.dp), scheme.onSurface, style = Type.Body)
                    Text(shown(line), Modifier.weight(1f).then(if (heading) Modifier.semantics { heading() } else Modifier), scheme.onSurface, style = if (heading) Type.Body.copy(lineHeight = 28.sp) else Type.Body)
                }
            }
        }
    }
}

@Composable
private fun shown(line: NoteLine): AnnotatedString {
    val context = LocalContext.current
    val color = MaterialTheme.colorScheme.primary
    return remember(line, color) {
        buildAnnotatedString {
            for (s in line.spans) withStyle(style(s.styles, line.kind)) {
                if (s.link.isEmpty()) append(s.text)
                else withLink(LinkAnnotation.Clickable(s.link, TextLinkStyles(SpanStyle(color, textDecoration = TextDecoration.Underline))) { context.openPage(s.link) }) { append(s.text) }
            }
        }
    }
}

// Writing

/** The note on a screen of its own, with the buttons for its formatting above the keyboard */
@Composable
fun NoteScreen(id: String) = key(id) { Note(id) }

@Composable
private fun Note(id: String) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    val t = model.db.task(id) ?: return
    val focus = remember { FocusRequester() }
    /** The note from which the draft has been made */
    var from by remember { mutableStateOf(t.note) }
    var draft by remember { mutableStateOf(NoteDraft.of(t.note)) }
    var composition by remember { mutableStateOf<TextRange?>(null) }
    /** How the next letters will look, if a button has been pressed while nothing was chosen */
    var typing by remember { mutableStateOf<Set<Style>?>(null) }
    var styles by remember { mutableStateOf(false) }
    var linking by remember { mutableStateOf<String?>(null) }

    fun save() {
        val new = draft.note(from)
        if (new == from) return
        val start = from
        from = new
        model.edit { setNote(id, new, start) }
    }
    LaunchedEffect(t.note) {
        // Another device has changed the note. What has been typed here is saved first, and then both are together.
        if (t.note != from && draft.note(from) == from) {
            draft = draft.follow(t.note)
            composition = null
            from = t.note
        }
    }
    LaunchedEffect(draft.text, draft.runs) {
        delay(600)
        save()
    }
    DisposableEffect(Unit) { onDispose { save() } }

    fun set(new: NoteDraft) { draft = new; composition = null }
    val on = typing ?: if (draft.from < draft.to) Style.entries.filter(draft::has).toSet() else if (draft.from > 0 && draft.text[draft.from - 1] != '\n') draft.inkAt(draft.from - 1).styles else emptySet()
    fun toggle(style: Style) {
        if (draft.from < draft.to) set(draft.toggle(style)) else typing = if (style in on) on - style else on + style
    }

    Column(Modifier.fillMaxSize().background(scheme.surfaceContainer).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)).imePadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
            RoundButton(Icons.Back, tr("Back"), { router.close(Screen.Note(id)) }, Modifier.testTag("note-close"))
            Text(t.title, Modifier.weight(1f).semantics { heading() }, scheme.onSurface, style = Type.Section, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        val link = scheme.primary
        // Another one for every state of the note: the field paints the same text anew only for that reason.
        val look = remember(draft, link) {
            val now = draft
            VisualTransformation { TransformedText(painted(it.text, now, link), OffsetMapping.Identity) }
        }
        BasicTextField(
            TextFieldValue(draft.text, TextRange(draft.from, draft.to), composition), { new ->
                if (new.text.length <= LIMIT || new.text.length < draft.text.length) {
                    val moved = new.text == draft.text && new.selection != TextRange(draft.from, draft.to)
                    val next = draft.typed(new.text, new.selection.min, new.selection.max, typing)
                    composition = new.composition.takeIf { next.text == new.text }
                    if (moved) typing = null
                    draft = next
                }
            },
            Modifier.weight(1f).widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 16.dp).background(scheme.surfaceBright, RoundedCornerShape(20.dp)).focusRequester(focus).testTag("note"),
            // The lines are as high as their letters: headings are bigger.
            textStyle = Type.Body.copy(color = scheme.onSurface, lineHeight = TextUnit.Unspecified), cursorBrush = SolidColor(scheme.primary),
            keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences),
            visualTransformation = look,
            decorationBox = { field ->
                Box(Modifier.padding(horizontal = 20.dp, vertical = 16.dp)) {
                    if (draft.text.isEmpty()) Text(tr("Add note"), style = Type.Body, color = scheme.onSurfaceVariant)
                    field()
                }
            },
        )
        Surface(
            Modifier.widthIn(max = 440.dp).fillMaxWidth().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)).padding(horizontal = 16.dp, vertical = 8.dp).height(56.dp).testTag("note-tools"),
            CircleShape, scheme.surfaceContainerHighest, scheme.onSurface,
        ) {
            Row(Modifier.padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                val each = Modifier.weight(1f)
                Box(each) {
                    Tool(Icons.Style, tr("Text style"), Modifier.fillMaxWidth(), on = draft.kind != LineKind.TEXT) { styles = true }
                    Menu(styles, { styles = false }) {
                        for ((kind, name) in listOf(LineKind.HEADING to tr("Heading"), LineKind.SUBHEADING to tr("Subheading"), LineKind.TEXT to tr("Body text")))
                            MenuItem(name, null, checked = draft.kind == kind) { styles = false; set(draft.become(kind)) }
                    }
                }
                Tool(Icons.Bold, tr("Bold"), each, on = Style.BOLD in on) { toggle(Style.BOLD) }
                Tool(Icons.Italic, tr("Italic"), each, on = Style.ITALIC in on) { toggle(Style.ITALIC) }
                Tool(Icons.Underline, tr("Underline"), each, on = Style.UNDERLINE in on) { toggle(Style.UNDERLINE) }
                Tool(Icons.List, tr("Bulleted list"), each, on = draft.list == LineKind.BULLET) { set(draft.toggleList(LineKind.BULLET)) }
                Tool(Icons.Numbers, tr("Numbered list"), each, on = draft.list == LineKind.NUMBER) { set(draft.toggleList(LineKind.NUMBER)) }
                Tool(Icons.Link, tr("Link"), each, on = draft.link.isNotEmpty()) { linking = draft.link.ifEmpty { "https://" } }
            }
        }
    }
    linking?.let { old -> LinkDialog(old, { linking = null; focus.requestFocus() }) { set(draft.link(it)) } }
    LaunchedEffect(Unit) { focus.requestFocus() }
}

private const val LIMIT = 100_000

/** What is typed, with its formatting. No sign is added, so every place in the text stays the same. */
private fun painted(text: String, draft: NoteDraft, link: Color) = buildAnnotatedString {
    append(text)
    if (text != draft.text) return@buildAnnotatedString
    var start = 0
    for ((end, ink) in draft.runs) {
        if (ink != Ink()) addStyle(style(ink.styles, ink.kind), start, end)
        if (ink.link.isNotEmpty()) addStyle(SpanStyle(link, textDecoration = TextDecoration.Underline), start, end)
        start = end
    }
    for (a in addresses(text)) addStyle(SpanStyle(link, textDecoration = TextDecoration.Underline), a.first, a.last + 1)
}

@Composable
private fun LinkDialog(old: String, close: () -> Unit, save: (String) -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val focus = remember { FocusRequester() }
    var text by remember { mutableStateOf(TextFieldValue(old, TextRange(if (old == "https://") old.length else 0, old.length))) }
    val typed = text.text.trim()
    val address = safeAddress(if (Regex("^[a-zA-Z]+:").containsMatchIn(typed)) typed else "https://$typed")
    fun done() {
        if (typed.isNotEmpty() && address.isEmpty()) return
        close()
        save(address)
    }
    AlertDialog(
        close, { TextAction(tr("Save"), ::done, Modifier.semantics { testTagsAsResourceId = true }.testTag("yes")) }, dismissButton = { TextAction(tr("Cancel"), close) },
        title = { Text(tr("Address of the link"), style = Type.Sheet) },
        text = {
            BasicTextField(
                text, { text = it }, Modifier.semantics { testTagsAsResourceId = true }.fillMaxWidth().focusRequester(focus).testTag("link"), textStyle = Type.Body.copy(color = scheme.onSurface), singleLine = true, cursorBrush = SolidColor(scheme.primary),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done), keyboardActions = KeyboardActions { done() },
                decorationBox = { field -> Box(Modifier.background(scheme.surfaceContainerHighest, RoundedCornerShape(16.dp)).padding(16.dp)) { field() } },
            )
        },
    )
    LaunchedEffect(Unit) { focus.requestFocus() }
}
