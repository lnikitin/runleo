package io.github.lnikitin.asterleo.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.lnikitin.asterleo.Model
import io.github.lnikitin.asterleo.Router
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Notice
import io.github.lnikitin.asterleo.core.notice
import io.github.lnikitin.asterleo.core.Person
import io.github.lnikitin.asterleo.core.Syncer
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.inPhrase
import io.github.lnikitin.asterleo.dateText
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

val LocalModel = staticCompositionLocalOf<Model> { error("no model") }
val LocalRouter = staticCompositionLocalOf<Router> { error("no router") }

/** Text sizes used on all screens. */
object Type {
    val Huge = TextStyle(fontSize = 45.sp, lineHeight = 52.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.8).sp)
    val Title = TextStyle(fontSize = 36.sp, lineHeight = 44.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.6).sp)
    val Sheet = TextStyle(fontSize = 24.sp, lineHeight = 32.sp, fontWeight = FontWeight.Bold)
    val Section = TextStyle(fontSize = 16.sp, lineHeight = 24.sp, fontWeight = FontWeight.Bold)
    val Body = TextStyle(fontSize = 16.sp, lineHeight = 24.sp)
    val Strong = TextStyle(fontSize = 16.sp, lineHeight = 24.sp, fontWeight = FontWeight.Medium)
    val Small = TextStyle(fontSize = 14.sp, lineHeight = 20.sp)
    val Label = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
    val Tiny = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium)
}

/** Cards of one group stand close together: only the outer corners of the group are round. */
fun segment(i: Int, count: Int, big: Dp = 24.dp, small: Dp = 6.dp): Shape {
    val top = if (i == 0) big else small
    val bottom = if (i == count - 1) big else small
    return RoundedCornerShape(top, top, bottom, bottom)
}

/** Color of the cards with tasks. */
val card @Composable get() = MaterialTheme.colorScheme.run { if (LocalDark.current && LocalListTheme.current.isVivid) surfaceContainer else surfaceBright }

// Pictures

@Composable
private fun picture(theme: ListTheme, height: Int, wide: Boolean): ImageBitmap? {
    val context = LocalContext.current
    val picture by produceState(Pictures.cached(theme, height, wide), theme, height, wide) {
        if (theme.hasPicture && height > 0) value = withContext(Dispatchers.IO) { Pictures.load(context, theme, height, wide)?.asImageBitmap() }
    }
    return picture
}

/** Background of a list up to the edges of the screen. */
@Composable
fun Backdrop(theme: ListTheme, modifier: Modifier = Modifier) {
    val dark = LocalDark.current
    BoxWithConstraints(modifier.background(theme.background(MaterialTheme.colorScheme, dark))) {
        if (theme.hasPicture) {
            val wide = maxWidth > maxHeight * .75f
            // The sizes in memory go in steps, so that a keyboard or a split screen does not load the picture again.
            val height = with(LocalDensity.current) { maxHeight.roundToPx() }.let { if (it > 1100) 2000 else 1000 }
            picture(theme, height, wide)?.let {
                Image(it, null, Modifier.fillMaxSize().drawWithContent {
                    drawContent()
                    // The title stays readable on any picture; the dark mode dims all of it.
                    val shade = Color(0xFF06121E)
                    if (dark) drawRect(shade.copy(alpha = .54f))
                    else drawRect(Brush.verticalGradient(listOf(shade.copy(alpha = if (theme.photo == null) .44f else .6f), shade.copy(alpha = if (theme.photo == null) 0f else .15f)), endY = 280.dp.toPx()))
                }, contentScale = ContentScale.Crop, alignment = if (theme.photo == null) Alignment.BottomCenter else Alignment.Center)
            }
        }
    }
}

/** A small picture of the theme. */
@Composable
fun ThemeSample(theme: ListTheme, modifier: Modifier = Modifier) {
    Box(modifier.background(theme.light ?: theme.tint), Alignment.Center) {
        if (theme.hasPicture) picture(theme, 270, true)?.let { Image(it, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
    }
}

/** Every theme has its own shape, so that lists can be told apart without colors. */
@Composable
fun themeShape(theme: ListTheme): Shape = when (theme.id) {
    "philippines" -> MaterialShapes.Cookie9Sided
    "uzbekistan" -> MaterialShapes.Arch
    "russia", "light_blue" -> MaterialShapes.Cookie12Sided
    "mountains" -> MaterialShapes.Cookie7Sided
    "forest", "green" -> MaterialShapes.Pentagon
    "autumn", "orange" -> MaterialShapes.Cookie6Sided
    "ocean" -> MaterialShapes.Cookie12Sided
    "space", "purple" -> MaterialShapes.Clover4Leaf
    "desert", "red" -> MaterialShapes.Sunny
    "city" -> MaterialShapes.Cookie4Sided
    "blue" -> MaterialShapes.Gem
    "pink", "light_pink" -> MaterialShapes.Flower
    "light_purple", "light_red" -> MaterialShapes.Clover8Leaf
    else -> MaterialShapes.Cookie4Sided
}.toShape()

// Buttons

/** A button above the content. On a picture it has a dark glass under it. */
@Composable
fun RoundButton(icon: ImageVector, label: String, onClick: () -> Unit, modifier: Modifier = Modifier, narrow: Boolean = false, active: Boolean = false) {
    val scheme = MaterialTheme.colorScheme
    val vivid = LocalListTheme.current.isVivid
    Box(
        modifier.size(if (narrow) 36.dp else 48.dp, 48.dp).clip(CircleShape)
            .background(if (active) scheme.primaryContainer else if (vivid) Color(0x8F0C2234) else scheme.surfaceContainerHighest)
            .clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = label },
        Alignment.Center,
    ) { Icon(icon, null, tint = if (active) scheme.onPrimaryContainer else if (vivid) Color.White else scheme.onSurface) }
}

@Composable
fun BigButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, main: Boolean = true, icon: ImageVector? = null, enabled: Boolean = true) {
    val scheme = MaterialTheme.colorScheme
    Surface(
        onClick, modifier.fillMaxWidth().heightIn(min = 56.dp), enabled, CircleShape,
        if (main) scheme.primary else scheme.secondaryContainer, if (main) scheme.onPrimary else scheme.onSecondaryContainer,
    ) {
        Row(Modifier.padding(horizontal = 24.dp, vertical = 12.dp), Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
            if (icon != null) Icon(icon, null)
            Text(text, style = Type.Strong.copy(fontWeight = FontWeight.SemiBold), textAlign = TextAlign.Center)
        }
    }
}

@Composable
fun TextAction(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, color: Color = MaterialTheme.colorScheme.primary) {
    Box(modifier.clip(CircleShape).clickable(role = Role.Button, onClick = onClick).heightIn(min = 48.dp).padding(horizontal = 16.dp), Alignment.Center) {
        Text(text, style = Type.Label, color = color, textAlign = TextAlign.Center)
    }
}

/** A choice that is round when it is on. */
@Composable
fun Chip(text: String, on: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier, icon: ImageVector? = null, person: Person? = null, category: String? = null) {
    val scheme = MaterialTheme.colorScheme
    val corner by animateFloatAsState(if (on) 20f else 12f, MaterialTheme.motionScheme.fastSpatialSpec(), label = "corner")
    val shape = RoundedCornerShape(corner.coerceAtLeast(0f).dp)
    Row(
        modifier.height(40.dp).clip(shape).then(if (on) Modifier.background(scheme.secondaryContainer) else Modifier.border(1.dp, scheme.outlineVariant, shape))
            .clickable(role = Role.Button, onClick = onClick).semantics { selected = on }.padding(start = if (person != null) 8.dp else if (icon == null && category == null) 16.dp else 12.dp, end = 16.dp),
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically,
    ) {
        val color = if (on) scheme.onSecondaryContainer else scheme.onSurfaceVariant
        if (category != null) CategoryDot(category)
        if (person != null) Face(person, 24.dp) else if (icon != null) Icon(icon, null, Modifier.size(18.dp), color)
        Text(text, style = Type.Label, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Buttons that stand close together; the chosen one is round. */
@Composable
fun Connected(items: List<String>, chosen: Int, modifier: Modifier = Modifier, choose: (Int) -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Row(modifier.fillMaxWidth(), Arrangement.spacedBy(2.dp)) {
        items.forEachIndexed { i, text ->
            val on = i == chosen
            val inner by animateFloatAsState(if (on) 24f else 8f, MaterialTheme.motionScheme.fastSpatialSpec(), label = "corner")
            val c = inner.coerceAtLeast(0f).dp
            val left = if (i == 0) 24.dp else c
            val right = if (i == items.lastIndex) 24.dp else c
            val color by animateColorAsState(if (on) scheme.primary else scheme.surfaceContainerHighest, label = "color")
            Row(
                Modifier.weight(1f).heightIn(min = 48.dp).clip(RoundedCornerShape(left, right, right, left)).background(color)
                    .clickable(role = Role.Tab) { choose(i) }.semantics { selected = on }.padding(horizontal = 8.dp),
                Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Alignment.CenterVertically,
            ) {
                val content = if (on) scheme.onPrimary else scheme.onSurfaceVariant
                if (on) Icon(Icons.Check, null, Modifier.size(18.dp), content)
                Text(text, style = Type.Label, color = content, textAlign = TextAlign.Center)
            }
        }
    }
}

/** The check mark of a task or a step. */
@Composable
fun DoneButton(title: String, done: Boolean, onClick: () -> Unit) {
    val color = MaterialTheme.colorScheme.primary
    val filled by animateFloatAsState(if (done) 1f else 0f, MaterialTheme.motionScheme.defaultSpatialSpec(), label = "done")
    val label = if (done) tr("Mark as not completed") else tr("Mark as completed")
    Box(Modifier.size(52.dp).clip(CircleShape).clickable(role = Role.Checkbox, onClick = onClick)
        .semantics { contentDescription = label; stateDescription = title }, Alignment.Center) {
        Box(Modifier.size(23.dp).border(2.dp, color, CircleShape))
        if (filled > 0f) Box(Modifier.size(28.dp).scale(filled).background(color, MaterialShapes.Cookie9Sided.toShape()), Alignment.Center) {
            Icon(Icons.Check, null, Modifier.size(18.dp), MaterialTheme.colorScheme.onPrimary)
        }
    }
}

// Texts

@Composable
fun SectionHead(text: String, right: String, modifier: Modifier = Modifier, red: Boolean = false) {
    val theme = LocalListTheme.current
    val scheme = MaterialTheme.colorScheme
    Row(modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        val color = if (theme.isVivid) Color.White else if (red) scheme.error else scheme.primary
        // In the middle of the screen a picture may be bright.
        val plate = if (theme.hasPicture) Modifier.background(Color(0x99061220), CircleShape).padding(horizontal = 12.dp, vertical = 4.dp) else Modifier
        Text(if (theme.isVivid && right.isNotEmpty()) "$text · $right" else text, plate.semantics { heading() }, style = Type.Section, color = color)
        Spacer(Modifier.weight(1f))
        if (!theme.isVivid) Text(right, style = Type.Small, color = scheme.onSurfaceVariant)
    }
}

@Composable
fun Empty(icon: ImageVector, title: String, text: String, modifier: Modifier = Modifier, action: @Composable () -> Unit = {}) {
    val scheme = MaterialTheme.colorScheme
    Column(modifier.fillMaxWidth().clip(RoundedCornerShape(28.dp)).background(card).padding(24.dp), Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally) {
        Box(Modifier.size(72.dp).background(scheme.secondaryContainer, MaterialShapes.Cookie9Sided.toShape()), Alignment.Center) {
            Icon(icon, null, Modifier.size(32.dp), scheme.onSecondaryContainer)
        }
        Text(title, Modifier.padding(top = 12.dp), style = Type.Section, color = scheme.onSurface, textAlign = TextAlign.Center)
        if (text.isNotEmpty()) Text(text, style = Type.Small, color = scheme.onSurfaceVariant, textAlign = TextAlign.Center)
        action()
    }
}

/** Appears when changes cannot be sent or the server has not accepted some of them. */
@Composable
fun SyncNotice(modifier: Modifier = Modifier) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scope = rememberCoroutineScope()
    val db = model.db
    val error = model.error
    // For a moment without a connection nobody has to be told anything.
    var late by remember { mutableStateOf(false) }
    LaunchedEffect(error == null) {
        late = false
        if (error != null) { delay(4000); late = true }
    }
    val showCode = rememberOwner { router.open(Screen.Code) }
    val context = LocalContext.current
    var moving by remember { mutableStateOf<String?>(null) }
    val news = db.notice(error, model.today)
    val text = when {
        !db.signedIn -> tr("Sign in again to sync")
        error is ApiException.NeedsKey -> error.text
        news == Notice.Outdated -> tr("Update the app to keep syncing")
        news is Notice.Moved -> tr("Your server is now at another address: {0}", news.server)
        news == Notice.Behind -> tr("Some tasks were changed in a newer version of Asterleo. Update the app to see the changes.")
        news is Notice.Ends -> tr("This version of the app will stop syncing after {0}. Update it in time.", news.day.dateText)
        error != null && late -> error.text
        db.settings[Syncer.CODE_SAVED].bool == false -> tr("Save the recovery code: without it you may lose your tasks")
        db.refusedCount > 0 -> tr("Your account has reached its limit. Delete tasks you no longer need.")
        else -> return
    }
    Row(
        modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(MaterialTheme.colorScheme.tertiaryContainer)
            .testTag("notice").clickable {
                when {
                    !db.signedIn -> router.open(Screen.SignIn)
                    error is ApiException.NeedsKey -> router.open(Screen.EnterCode)
                    news is Notice.Moved -> moving = news.server
                    news != null -> model.update(context)
                    error == null && db.refusedCount == 0 -> showCode()
                    else -> scope.launch { model.sync() }
                }
            }.padding(16.dp),
        Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
    ) {
        val color = MaterialTheme.colorScheme.onTertiaryContainer
        val news = news.takeIf { db.signedIn && error !is ApiException.NeedsKey }
        Icon(if (news is Notice.Moved) Icons.Globe else if (news != null) Icons.Import else if (error == null && db.signedIn && db.refusedCount == 0) Icons.Key else Icons.Cloud, null, tint = color)
        Column {
            Text(text, style = Type.Strong, color = color)
            if (db.pending > 0) Text(tr("Waiting to be sent: {0}", db.pending), style = Type.Small, color = color)
            if (news != null) Text(if (news is Notice.Moved) tr("Use the new address") else tr("Update"), Modifier.padding(top = 6.dp), MaterialTheme.colorScheme.primary, style = Type.Label)
        }
    }
    moving?.let { to ->
        Question(
            tr("Use the new address?"), tr("The server {0} says that it is now at {1}. Agree only if you or its administrator have moved it. You keep all your tasks.", db.server, to),
            tr("Use the new address"), { moving = null },
        ) { scope.launch { model.moveTo(to) } }
    }
}

// Menus

@Composable
fun Menu(open: Boolean, close: () -> Unit, content: @Composable ColumnScope.() -> Unit) =
    DropdownMenu(open, close, shape = RoundedCornerShape(20.dp), containerColor = MaterialTheme.colorScheme.surfaceContainerLow, content = content)

@Composable
fun MenuItem(text: String, icon: ImageVector?, danger: Boolean = false, checked: Boolean = false, onClick: () -> Unit) {
    val error = MaterialTheme.colorScheme.error
    DropdownMenuItem(
        { Text(text, style = Type.Body) }, onClick,
        leadingIcon = icon?.let { { Icon(it, null) } }, trailingIcon = if (checked) { { Icon(Icons.Check, null, Modifier.size(20.dp)) } } else null,
        colors = if (danger) MenuDefaults.itemColors(textColor = error, leadingIconColor = error) else MenuDefaults.itemColors(),
    )
}

/** A member of a shared list. [about] says what they have to do with the task. */
@Composable
fun Face(person: Person, size: Dp, about: String? = null) = Box(
    Modifier.size(size).background(people[person.tone], CircleShape).then(if (about == null) Modifier.clearAndSetSemantics {} else Modifier.clearAndSetSemantics { contentDescription = about }), Alignment.Center,
) { Text(person.title.take(1).uppercase(), color = Color.White, style = Type.Label.copy(fontSize = with(LocalDensity.current) { (size * .48f).toSp() })) }

/** Menu items with the members of a shared list. */
@Composable
fun AssignChoice(list: String, selected: String?, choose: (String?) -> Unit) {
    val db = LocalModel.current.db
    for (p in db.people(list)) DropdownMenuItem(
        { Text(if (p.id == db.member(list)) "${p.title} (${tr("You").inPhrase()})" else p.title, style = Type.Body) }, { choose(p.id) },
        leadingIcon = { Face(p, 28.dp) }, trailingIcon = if (p.id == selected) { { Icon(Icons.Check, null, Modifier.size(20.dp)) } } else null,
    )
    if (selected != null) MenuItem(tr("Remove assignment"), Icons.Close, danger = true) { choose(null) }
}

/** Menu items with all lists. */
@Composable
fun ListChoice(selected: String?, choose: (String) -> Unit) {
    val db = LocalModel.current.db
    for (l in db.lists) MenuItem(l.shownTitle, if (l.isDefault) Icons.Home else Icons.List, checked = l.id == selected) { choose(l.id) }
}

// Text fields

/**
 * A text field that picks up edits from other devices without interrupting typing.
 * @param save gets the new text and the one that the user started from
 */
@Composable
fun SyncedField(
    value: String, hint: String, limit: Int, style: TextStyle, modifier: Modifier = Modifier, required: Boolean = false, save: (String, String) -> Unit,
) {
    var text by remember { mutableStateOf(value) }
    var from by remember { mutableStateOf(value) }
    val keep by rememberUpdatedState(save)
    val focus = LocalFocusManager.current
    fun commit() {
        val new = if (required) text.trim() else text
        if (new == from || required && new.isEmpty()) return
        val start = from
        from = new
        keep(new, start)
    }
    LaunchedEffect(value) {
        if (text == from || text.trim() == from) {
            text = value
            from = value
        }
    }
    LaunchedEffect(text) {
        delay(300)
        commit()
    }
    DisposableEffect(Unit) { onDispose { commit() } }
    BasicTextField(
        text, {
            // Enter finishes a title.
            if (required && '\n' in it) focus.clearFocus() else text = it.take(limit)
        },
        modifier, textStyle = style, cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
        keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences, imeAction = if (required) ImeAction.Done else ImeAction.Default),
        decorationBox = { field ->
            Box {
                if (text.isEmpty()) Text(hint, style = style, color = MaterialTheme.colorScheme.onSurfaceVariant)
                field()
            }
        },
    )
}
