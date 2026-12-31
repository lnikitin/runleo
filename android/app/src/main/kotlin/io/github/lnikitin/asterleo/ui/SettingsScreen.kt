package io.github.lnikitin.asterleo.ui

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import io.github.lnikitin.asterleo.BuildConfig
import io.github.lnikitin.asterleo.News
import io.github.lnikitin.asterleo.Reminders
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.chooseLanguage
import io.github.lnikitin.asterleo.chosenLanguage
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Choice
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.core.choose
import io.github.lnikitin.asterleo.core.chosen
import io.github.lnikitin.asterleo.core.hide
import io.github.lnikitin.asterleo.core.hides
import io.github.lnikitin.asterleo.languages
import io.github.lnikitin.asterleo.sizeText
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.launch

private enum class Leaving { SIGN_OUT, EVERYWHERE, DELETE }

fun Context.openPage(address: String) = runCatching { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(address))) }.isSuccess

@Composable
fun SettingsScreen() {
    val model = LocalModel.current
    val router = LocalRouter.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val scheme = MaterialTheme.colorScheme
    val db = model.db
    val showCode = rememberOwner { router.open(Screen.Code) }
    val askPermission = rememberNotificationPermission()
    var languageMenu by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf<Leaving?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var on by remember { mutableStateOf(Reminders.areOn(context)) }
    var exact by remember { mutableStateOf(Reminders.areExact(context)) }
    LaunchedEffect(Unit) { model.askRoom() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { // back from the settings of the system
        on = Reminders.areOn(context)
        exact = Reminders.areExact(context)
    }
    Column(Modifier.fillMaxSize().background(scheme.surfaceContainer).verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, top = topSpace(false), bottom = 40.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
        val wide = Modifier.widthIn(max = 640.dp).fillMaxWidth()
        Column(wide, Arrangement.spacedBy(8.dp)) {
            RoundButton(Icons.Back, tr("Back"), router::back)
            Text(tr("Settings"), Modifier.padding(horizontal = 8.dp).semantics { heading() }, scheme.onSurface, style = Type.Title)
        }
        Group(wide, listOf({ m -> Line(Icons.Person, db.username, Uri.parse(db.server).host ?: db.server, m) }))
        SyncNotice(wide)
        Group(wide, listOfNotNull(
            if (model.keys == null) null else { m -> Line(Icons.Key, tr("Recovery code"), tr("Needed to connect a new device"), m.testTag("recovery-code")) { showCode() } },
            if (!db.allowsFiles) null else { m -> Line(Icons.Attach, tr("Space for files"), db.room?.let { tr("{0} of {1} are taken", sizeText(it.used), sizeText(it.limit)) }, m.testTag("room")) },
            if (model.keys == null) null else { m -> Line(Icons.Import, tr("Import from Microsoft To Do"), null, m.testTag("import")) { router.open(Screen.Import) } },
            { m ->
                Box {
                    Line(Icons.Globe, tr("Language"), languages[context.chosenLanguage(db)] ?: tr("Same as system"), m) { languageMenu = true }
                    Menu(languageMenu, { languageMenu = false }) {
                        for ((code, name) in listOf(null to tr("Same as system")) + languages.toList()) MenuItem(name, null, checked = code == context.chosenLanguage(db)) {
                            languageMenu = false
                            context.chooseLanguage(code, model)
                            if (Build.VERSION.SDK_INT < 33) (context as? Activity)?.recreate()
                        }
                    }
                }
            },
            if (db.shared.isEmpty()) null else { m ->
                Toggle(Icons.People, tr("Shared list activity"), News.areOn(db), m.testTag("activity"), tr("When others add or complete a task or assign one to you")) {
                    model.tellActivity(it)
                    if (it) askPermission()
                }
            },
            if (on) null else { m ->
                Line(Icons.Bell, tr("Notifications are off"), tr("Reminders will not appear. Tap to turn notifications on."), m, danger = true) {
                    context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
                }
            },
            if (exact) null else { m ->
                Line(Icons.Bell, tr("Reminders may be late"), tr("Tap to allow reminders at the exact time"), m) {
                    if (Build.VERSION.SDK_INT >= 31) context.startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:${context.packageName}")))
                }
            },
        ))
        Heading(tr("Tasks"), wide)
        @Composable
        fun choice(what: Choice, icon: ImageVector, name: String, m: Modifier, not: Boolean = false) =
            Toggle(icon, name, db.chosen(what) != not, m.testTag("choice-${what.name.lowercase()}")) { on -> model.edit { choose(what, on != not) } }
        Group(wide, listOf(
            { m -> choice(Choice.NEW_BELOW, Icons.Up, tr("Add new tasks on top"), m, not = true) },
            { m -> choice(Choice.IMPORTANT_FIRST, Icons.Star, tr("Move important tasks to the top"), m) },
            { m -> choice(Choice.ASK_BEFORE_DELETING, Icons.Trash, tr("Confirm before deleting"), m) },
            { m -> choice(Choice.DUE_IN_MY_DAY, Icons.Sun, tr("Show tasks due today in My Day"), m) },
        ))
        Heading(tr("Smart lists"), wide)
        val views = listOfNotNull(ViewRef.Important to Icons.Star, ViewRef.Planned to Icons.Calendar, ViewRef.All to Icons.Infinity, ViewRef.Completed to Icons.Done, if (db.shared.isEmpty()) null else ViewRef.Assigned to Icons.Person)
        Group(wide, views.map<_, @Composable (Modifier) -> Unit> { (view, icon) ->
            { m -> Toggle(icon, view.title(db), !db.hides(view), m.testTag("view-${view.kind}")) { on -> model.edit { hide(view, !on) } } }
        } + { m -> choice(Choice.HIDE_EMPTY, Icons.Eye, tr("Hide empty smart lists"), m) })
        Text(tr("The same on all your devices"), wide.padding(horizontal = 8.dp), style = Type.Tiny, color = scheme.onSurfaceVariant)
        val hasPages = db.settings["terms"].bool == true
        Group(wide, listOfNotNull(
            if (hasPages) { m -> Line(Icons.Document, tr("Privacy policy"), null, m) { context.openPage("${db.server}/privacy") } } else null,
            if (hasPages) { m -> Line(Icons.Document, tr("Terms of service"), null, m) { context.openPage("${db.server}/terms") } } else null,
            { m -> Line(Icons.Code, tr("Source code"), null, m) { context.openPage("https://github.com/lnikitin/runleo") } },
        ))
        Group(wide, listOfNotNull(
            { m -> Line(Icons.Exit, tr("Sign out"), null, m.testTag("sign-out")) { leaving = Leaving.SIGN_OUT } },
            if (db.signedIn) { m -> Line(Icons.Exit, tr("Sign out on all devices"), null, m) { leaving = Leaving.EVERYWHERE } } else null,
            if (db.signedIn) { m -> Line(Icons.Trash, tr("Delete account"), null, m, danger = true) { leaving = Leaving.DELETE } } else null,
        ))
        Text("Asterleo ${BuildConfig.VERSION_NAME}", style = Type.Tiny, color = scheme.onSurfaceVariant, textAlign = TextAlign.Center)
    }
    leaving?.let { what ->
        val (title, text) = when (what) {
            Leaving.SIGN_OUT -> tr("Sign out?") to if (db.pending == 0) tr("Your data stays on the server.") else tr("Changes not sent yet: {0}. They will be lost if you sign out.", db.pending)
            Leaving.EVERYWHERE -> tr("Sign out on all devices?") to tr("You will need to sign in again everywhere. Changes that a device has not sent yet will be lost.")
            Leaving.DELETE -> tr("Delete account?") to tr("Your account and all your lists and tasks will be deleted permanently. This cannot be undone.")
        }
        Question(title, text, if (what == Leaving.DELETE) tr("Delete") else tr("Sign out"), { leaving = null }) {
            scope.launch {
                try {
                    when (what) {
                        Leaving.SIGN_OUT -> model.signOut()
                        Leaving.EVERYWHERE -> model.signOutEverywhere()
                        Leaving.DELETE -> model.deleteAccount()
                    }
                    router.go(Screen.Home.MY_DAY)
                } catch (e: ApiException) { error = e.text }
            }
        }
    }
    error?.let { Question(it, "", "OK", { error = null }) {} }
}

@Composable
private fun Group(modifier: Modifier, lines: List<@Composable (Modifier) -> Unit>) = Column(modifier, Arrangement.spacedBy(2.dp)) {
    lines.forEachIndexed { i, line -> line(Modifier.clip(segment(i, lines.size, 20.dp))) }
}

@Composable
private fun Heading(text: String, modifier: Modifier) = Text(text, modifier.padding(start = 8.dp, top = 8.dp).semantics { heading() }, MaterialTheme.colorScheme.primary, style = Type.Section)

@Composable
private fun Toggle(icon: ImageVector, name: String, on: Boolean, modifier: Modifier, about: String? = null, change: (Boolean) -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Row(
        modifier.fillMaxWidth().background(scheme.surfaceBright).toggleable(on, role = Role.Switch, onValueChange = change).heightIn(min = 68.dp).padding(horizontal = 16.dp),
        Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
    ) {
        Box(Modifier.size(40.dp).background(if (on) scheme.primaryContainer else scheme.surfaceContainerHighest, CircleShape), Alignment.Center) {
            Icon(icon, null, Modifier.size(22.dp), if (on) scheme.onPrimaryContainer else scheme.onSurfaceVariant)
        }
        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(name, style = Type.Strong, color = scheme.onSurface)
            if (about != null) Text(about, style = Type.Small, color = scheme.onSurfaceVariant)
        }
        Switch(on, null, thumbContent = if (on) { { Icon(Icons.Check, null, Modifier.size(16.dp)) } } else null)
    }
}

@Composable
private fun Line(icon: ImageVector, name: String, value: String?, modifier: Modifier, danger: Boolean = false, act: (() -> Unit)? = null) {
    val scheme = MaterialTheme.colorScheme
    Row(
        modifier.fillMaxWidth().background(scheme.surfaceBright).then(if (act == null) Modifier else Modifier.clickable(role = Role.Button, onClick = act)).heightIn(min = 68.dp).padding(horizontal = 16.dp),
        Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
    ) {
        Box(Modifier.size(40.dp).background(if (danger) scheme.errorContainer else scheme.primaryContainer, CircleShape), Alignment.Center) {
            Icon(icon, null, Modifier.size(22.dp), if (danger) scheme.onErrorContainer else scheme.onPrimaryContainer)
        }
        Column(Modifier.padding(vertical = 8.dp)) {
            Text(name, style = Type.Strong, color = if (danger) scheme.error else scheme.onSurface)
            if (value != null) Text(value, style = Type.Small, color = scheme.onSurfaceVariant)
        }
    }
}
