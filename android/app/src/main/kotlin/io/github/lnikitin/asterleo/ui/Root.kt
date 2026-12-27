package io.github.lnikitin.asterleo.ui

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.navigation3.runtime.NavEntry
import androidx.navigation3.runtime.rememberSaveableStateHolderNavEntryDecorator
import androidx.navigation3.ui.NavDisplay
import io.github.lnikitin.asterleo.Model
import io.github.lnikitin.asterleo.Router
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Syncer
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.core.hides
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun Root(model: Model, router: Router) = CompositionLocalProvider(LocalModel provides model, LocalRouter provides router) {
    Themed(ListTheme.app) {
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surfaceContainer).semantics { testTagsAsResourceId = true }) {
            if (!model.db.hasAccount) {
                // The next user starts with My Day.
                LaunchedEffect(Unit) { router.go(Screen.Home.MY_DAY) }
                SignInScreen()
            }
            else if (model.keys != null && model.db.settings[Syncer.CODE_SAVED].bool == false && model.db.settings[CODE_LATER].bool != true) CodeScreen(first = true) {}
            else if (model.db.defaultList == null && model.error is ApiException.NeedsKey) EnterCodeScreen()
            else if (model.db.defaultList == null) FirstSync()
            else Main()
        }
    }
}

/** The theme of a screen: lists bring their own. */
@Composable
private fun themeOf(screen: Screen): ListTheme {
    val files = LocalContext.current.filesDir
    val db = LocalModel.current.db
    return when (screen) {
        Screen.Home.MY_DAY -> db.listTheme(ViewRef.MyDay, files)
        Screen.Home.PLANS -> db.listTheme(ViewRef.Planned, files)
        is Screen.List -> db.listTheme(screen.view, files)
        // A task is shown on plain surfaces in the colors of its list.
        is Screen.Task, is Screen.Note -> db.task((screen as? Screen.Task)?.id ?: (screen as Screen.Note).id)?.let { db.listTheme(ViewRef.Of(it.listId), files) }
            ?.let { it.copy(picture = false, photo = null, light = null, plain = true) } ?: ListTheme.app
        else -> ListTheme.app
    }
}

@Composable
private fun Main() {
    val router = LocalRouter.current
    val model = LocalModel.current
    // A list that was deleted here or on another device.
    LaunchedEffect(model.db) {
        router.stack.filter { it is Screen.List && it.view.listId != null && model.db.list(it.view.listId!!) == null || it is Screen.Task && model.db.task(it.id) == null || it is Screen.Note && model.db.task(it.id) == null }
            .forEach(router::close)
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val rail = maxWidth >= 600.dp
        val two = maxWidth >= 840.dp
        val task = router.stack.lastOrNull { it is Screen.Task } as Screen.Task?
        fun right(s: Screen) = s is Screen.Task || s is Screen.Note
        val stack = if (two) router.stack.filter { !right(it) } else router.stack.toList()
        val top = stack.last()
        SystemBars(themeOf(top), rail)
        Row {
            if (rail) Themed(themeOf(top).copy(plain = true, picture = false, photo = null)) { Rail(top) }
            Box(
                Modifier.weight(1.2f).fillMaxHeight().then(
                    if (rail) Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Vertical + WindowInsetsSides.End))
                        .padding(vertical = 8.dp).padding(end = 8.dp).clip(RoundedCornerShape(28.dp)) else Modifier),
            ) { Pane(stack, rail) }
            if (two) Box(Modifier.weight(1f).fillMaxHeight()) {
                val note = router.stack.lastOrNull { it is Screen.Note } as Screen.Note?
                if (note != null) Themed(themeOf(note)) { NoteScreen(note.id) }
                else if (task != null) Themed(themeOf(task)) { TaskScreen(task.id, pane = true) }
                else Box(Modifier.fillMaxSize().padding(24.dp), Alignment.Center) { Text(tr("Choose a task"), style = Type.Body, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }
        router.invitation?.let { Themed(ListTheme.app) { JoinSheet(it) { router.invitation = null } } }
        router.draft?.let { d -> Themed(themeOf(top)) { NewTaskSheet(d) { router.draft = null } } }
        Themed(ListTheme.app) { DeleteQuestion() }
        BackHandler(router.selection != null) { router.selection = null }
    }
}

/** The screens with the bar above them. */
@Composable
private fun BoxScope.Pane(stack: List<Screen>, rail: Boolean) {
    val router = LocalRouter.current
    val top = stack.last()
    val shown = top is Screen.Home || top is Screen.List
    Screens(stack, rail)
    val choosing = router.selection != null
    Themed(themeOf(stack.last { it is Screen.Home || it is Screen.List })) {
        AnimatedVisibility(choosing, Modifier.align(Alignment.BottomCenter), enter = slideInVertically { it }, exit = slideOutVertically { it }) {
            SelectionBar(Modifier.windowInsetsPadding(WindowInsets.ime.only(WindowInsetsSides.Bottom)).padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = barBottom))
        }
        if (!rail) AnimatedVisibility(shown && !choosing, Modifier.align(Alignment.BottomCenter), enter = slideInVertically { it }, exit = slideOutVertically { it }) { Bar(router) }
        if (top == Screen.Home.LISTS && !choosing) AddMenu(rail)
    }
    val above = Modifier.align(Alignment.BottomCenter).padding(bottom = if (shown && !rail || choosing) barBottom + 64.dp + 12.dp else 24.dp)
    Undo(above)
    Said(above.imePadding())
}

@Composable
private fun Screens(stack: List<Screen>, rail: Boolean) {
    val router = LocalRouter.current
    val spatial = MaterialTheme.motionScheme.defaultSpatialSpec<androidx.compose.ui.unit.IntOffset>()
    val effects = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    val forward = slideInHorizontally(spatial) { it / 5 } + fadeIn(effects) togetherWith slideOutHorizontally(spatial) { -it / 5 } + fadeOut(effects)
    val back = slideInHorizontally(spatial) { -it / 5 } + fadeIn(effects) togetherWith slideOutHorizontally(spatial) { it / 5 } + fadeOut(effects)
    val change: ContentTransform = fadeIn(effects) + scaleIn(initialScale = .97f) togetherWith fadeOut(effects)
    val sections = stack.last() is Screen.Home
    NavDisplay(
        stack, Modifier.fillMaxSize(), onBack = router::back,
        entryDecorators = listOf(rememberSaveableStateHolderNavEntryDecorator()),
        transitionSpec = { if (sections) change else forward },
        popTransitionSpec = { if (sections && stack.size > 1) change else back },
    ) { screen ->
        NavEntry(screen, screen.toString()) {
            Themed(themeOf(screen)) {
                when (screen) {
                    Screen.Home.MY_DAY -> TaskListScreen(ViewRef.MyDay, rail)
                    Screen.Home.PLANS -> PlansScreen(rail)
                    Screen.Home.LISTS -> ListsScreen(rail)
                    is Screen.List -> TaskListScreen(screen.view, rail)
                    is Screen.Task -> TaskScreen(screen.id)
                    is Screen.Note -> NoteScreen(screen.id)
                    Screen.Search -> SearchScreen()
                    Screen.Settings -> SettingsScreen()
                    Screen.SignIn -> SignInScreen { router.close(Screen.SignIn) }
                    Screen.Code -> CodeScreen { router.close(Screen.Code) }
                    Screen.EnterCode -> EnterCodeScreen { router.close(Screen.EnterCode) }
                    Screen.Import -> ImportScreen { router.close(Screen.Import) }
                }
            }
        }
    }
}

/** Light icons of the system above a dark or colorful background. */
@Composable
fun SystemBars(theme: ListTheme, rail: Boolean = false) {
    val dark = isSystemInDarkTheme()
    val view = LocalView.current
    val light = !dark && (rail || !theme.isVivid)
    SideEffect {
        val window = (view.context as? Activity)?.window ?: return@SideEffect
        WindowCompat.getInsetsController(window, view).run {
            isAppearanceLightStatusBars = light
            isAppearanceLightNavigationBars = light
        }
    }
}

// The bar

private class Section(val home: Screen.Home, val name: String, val icon: ImageVector, val chosen: ImageVector)

@Composable
private fun sections(): List<Section> {
    // The user can hide the plans in the settings, like the other smart lists.
    val plans = !LocalModel.current.db.hides(ViewRef.Planned) || LocalRouter.current.home == Screen.Home.PLANS
    return listOfNotNull(
        Section(Screen.Home.MY_DAY, tr("My Day"), Icons.Sun, Icons.SunFilled),
        if (plans) Section(Screen.Home.PLANS, tr("Plans"), Icons.Calendar, Icons.CalendarFilled) else null,
        Section(Screen.Home.LISTS, tr("Lists"), Icons.List, Icons.List),
    )
}

/** Distance between the bar and the lower edge of the screen. */
val barBottom: Dp @Composable get() = maxOf(WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() + 4.dp, 20.dp)

/** Room that a list leaves for the bar, so that its last item can be scrolled above it. */
@Composable
fun barSpace(rail: Boolean) = if (rail) 32.dp else barBottom + 64.dp + 24.dp

/** A floating capsule with the sections and, next to it, the button of a new task. */
@Composable
private fun Bar(router: Router) {
    val scheme = MaterialTheme.colorScheme
    val theme = LocalListTheme.current
    val today = LocalModel.current.today
    Box(Modifier.fillMaxWidth()) {
        // On a plain background the page fades out under the bar.
        if (!theme.hasPicture) Box(Modifier.matchParentSize().background(theme.background(scheme, LocalDark.current).let { Brush.verticalGradient(0f to it.copy(alpha = 0f), .46f to it) }))
        Row(Modifier.align(Alignment.BottomCenter).padding(start = 16.dp, end = 16.dp, top = 36.dp, bottom = barBottom).fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
            val list = sections()
            val chosen = list.indexOfFirst { it.home == router.home }
            Surface(Modifier.weight(1f).height(64.dp), CircleShape, if (theme.isVivid) scheme.surfaceContainerHigh else scheme.surfaceBright, shadowElevation = 6.dp) {
                // With a very large font the names still have to fit in the bar.
                val density = LocalDensity.current
                CompositionLocalProvider(LocalDensity provides Density(density.density, minOf(density.fontScale, 1.25f))) { BoxWithConstraints(Modifier.padding(6.dp)) {
                    val each = maxWidth / list.size
                    val x = animateDpAsState(each * chosen, MaterialTheme.motionScheme.defaultSpatialSpec(), label = "section")
                    Box(Modifier.offset { IntOffset(x.value.roundToPx(), 0) }.width(each).fillMaxHeight().background(scheme.secondaryContainer, CircleShape))
                    Row {
                        list.forEachIndexed { i, s ->
                            val on = i == chosen
                            val color by animateColorAsState(if (on) scheme.onSecondaryContainer else scheme.onSurfaceVariant, label = "color")
                            Column(
                                Modifier.weight(1f).fillMaxHeight().clip(CircleShape).clickable(role = Role.Tab) { router.go(s.home) }
                                    .semantics { selected = on }.testTag("tab-${s.home.name.lowercase()}"),
                                Arrangement.Center, Alignment.CenterHorizontally,
                            ) {
                                Icon(if (on) s.chosen else s.icon, null, tint = color)
                                Text(s.name, style = Type.Tiny.copy(fontWeight = if (on) FontWeight.Bold else FontWeight.Medium), color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                } }
            }
            // On the screen with the lists the button opens a menu, see AddMenu.
            if (router.top != Screen.Home.LISTS) AddButton(Modifier.size(64.dp)) { router.add(today) } else Box(Modifier.size(64.dp))
        }
    }
}

@Composable
private fun AddButton(modifier: Modifier = Modifier, open: Boolean = false, label: String = tr("Add a task"), onClick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val corner by animateFloatAsState(if (open) 32f else 22f, MaterialTheme.motionScheme.fastSpatialSpec(), label = "corner")
    val turn by animateFloatAsState(if (open) 45f else 0f, MaterialTheme.motionScheme.defaultSpatialSpec(), label = "turn")
    Surface(onClick, modifier.semantics { contentDescription = label }.testTag("add-task"), shape = RoundedCornerShape(corner.dp), color = scheme.primary, contentColor = scheme.onPrimary, shadowElevation = 6.dp) {
        Box(contentAlignment = Alignment.Center) { Icon(Icons.Plus, null, Modifier.size(28.dp).rotate(turn)) }
    }
}

/** The button on the screen with the lists: a task, a list or a group. */
@Composable
private fun BoxScope.AddMenu(rail: Boolean) {
    val router = LocalRouter.current
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    var open by remember { mutableStateOf(false) }
    var naming by remember { mutableStateOf<Naming?>(null) }
    BackHandler(open) { open = false }
    AnimatedVisibility(open, Modifier.matchParentSize(), enter = fadeIn(), exit = fadeOut()) {
        Box(Modifier.fillMaxSize().background(scheme.scrim.copy(alpha = .32f)).clickable(remember { MutableInteractionSource() }, null) { open = false })
    }
    Column(Modifier.align(Alignment.BottomEnd).padding(end = 16.dp, bottom = if (rail) 16.dp else barBottom), Arrangement.spacedBy(4.dp), Alignment.End) {
        val items = listOf(
            Triple(Icons.Folder, tr("Group of lists")) { naming = Naming.NewGroup },
            Triple(Icons.List, tr("List")) { naming = Naming.NewList() },
            Triple(Icons.Done, tr("Task")) { router.add(model.today) },
        )
        items.forEachIndexed { i, (icon, text, act) ->
            AnimatedVisibility(open, enter = fadeIn() + scaleIn(MaterialTheme.motionScheme.fastSpatialSpec(), .6f, androidx.compose.ui.graphics.TransformOrigin(1f, 1f)), exit = fadeOut() + scaleOut(targetScale = .8f, transformOrigin = androidx.compose.ui.graphics.TransformOrigin(1f, 1f))) {
                Surface({ open = false; act() }, Modifier.height(56.dp).testTag("add-$i"), shape = CircleShape, color = scheme.primaryContainer, contentColor = scheme.onPrimaryContainer, shadowElevation = 2.dp) {
                    Row(Modifier.padding(start = 20.dp, end = 24.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        Icon(icon, null)
                        Text(text, style = Type.Strong.copy(fontWeight = FontWeight.SemiBold))
                    }
                }
            }
        }
        if (open) Box(Modifier.height(8.dp))
        AddButton(Modifier.size(64.dp), open, if (open) tr("Close") else tr("Create a task, a list or a group")) { open = !open }
    }
    naming?.let { NameDialog(it) { naming = null } }
}

/** On a wide screen the sections stand on the left. */
@Composable
private fun Rail(top: Screen) {
    val router = LocalRouter.current
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    Column(Modifier.fillMaxHeight().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Vertical + WindowInsetsSides.Start)).width(88.dp).padding(vertical = 16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
        if (top != Screen.Home.LISTS) AddButton(Modifier.size(56.dp)) { router.add(model.today) } else Box(Modifier.size(56.dp))
        Box(Modifier.height(16.dp))
        for (s in sections()) {
            val on = router.home == s.home
            Column(
                Modifier.width(80.dp).clip(RoundedCornerShape(16.dp)).clickable(role = Role.Tab) { router.go(s.home) }.semantics { selected = on }
                    .testTag("tab-${s.home.name.lowercase()}").padding(vertical = 4.dp),
                Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally,
            ) {
                Box(Modifier.size(56.dp, 32.dp).background(if (on) scheme.secondaryContainer else Color.Transparent, CircleShape), Alignment.Center) {
                    Icon(if (on) s.chosen else s.icon, null, tint = if (on) scheme.onSecondaryContainer else scheme.onSurfaceVariant)
                }
                Text(s.name, style = Type.Tiny, color = scheme.onSurface, maxLines = 1)
            }
        }
    }
}

/** Shown for a few seconds after tasks are deleted. */
@Composable
private fun Undo(modifier: Modifier) {
    val model = LocalModel.current
    val tasks = model.deleted
    var last by remember { mutableStateOf(tasks) }
    if (tasks.isNotEmpty()) last = tasks
    LaunchedEffect(tasks) {
        if (tasks.isNotEmpty()) {
            delay(5000)
            model.deleted = emptyList()
        }
    }
    AnimatedVisibility(tasks.isNotEmpty(), modifier.padding(horizontal = 16.dp), enter = slideInVertically { it } + fadeIn(), exit = fadeOut()) {
        Surface(Modifier.widthIn(max = 480.dp).fillMaxWidth(), RoundedCornerShape(16.dp), MaterialTheme.colorScheme.inverseSurface, shadowElevation = 6.dp) {
            Row(Modifier.padding(start = 20.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (last.size > 1) tr("Tasks deleted: {0}", last.size) else tr("Task deleted"), Modifier.weight(1f), style = Type.Small, color = MaterialTheme.colorScheme.inverseOnSurface)
                TextAction(tr("Undo"), {
                    model.edit { for (t in last) restore(t) }
                    model.deleted = emptyList()
                }, color = MaterialTheme.colorScheme.inversePrimary)
            }
        }
    }
}

/** Something that has not worked. It stays for a while, or until it is touched. */
@Composable
private fun Said(modifier: Modifier) {
    val model = LocalModel.current
    val said = model.said
    var last by remember { mutableStateOf("") }
    if (said != null) last = said
    LaunchedEffect(said) {
        if (said != null) {
            delay(12_000)
            model.said = null
        }
    }
    AnimatedVisibility(said != null, modifier.padding(horizontal = 16.dp), enter = slideInVertically { it } + fadeIn(), exit = fadeOut()) {
        Surface({ model.said = null }, Modifier.widthIn(max = 480.dp).fillMaxWidth().testTag("said"), shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.inverseSurface, shadowElevation = 6.dp) {
            Text(last, Modifier.padding(horizontal = 20.dp, vertical = 14.dp).semantics { liveRegion = LiveRegionMode.Polite }, style = Type.Small, color = MaterialTheme.colorScheme.inverseOnSurface)
        }
    }
}

/** The first sync after signing in brings the lists. */
@Composable
private fun FirstSync() {
    val model = LocalModel.current
    val scope = rememberCoroutineScope()
    SystemBars(ListTheme.app)
    Box(Modifier.fillMaxSize().padding(24.dp), Alignment.Center) {
        val error = model.error
        if (error == null) LoadingIndicator(Modifier.size(64.dp))
        else Empty(Icons.Cloud, error.text, "") {
            Column(Modifier.padding(top = 16.dp), Arrangement.spacedBy(8.dp)) {
                BigButton(tr("Try again"), { scope.launch { model.sync() } })
                BigButton(tr("Sign out"), { scope.launch { model.signOut() } }, main = false)
            }
        }
    }
}

