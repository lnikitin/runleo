package io.github.lnikitin.asterleo.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.Invitation
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Look
import io.github.lnikitin.asterleo.core.Members
import io.github.lnikitin.asterleo.core.Person
import io.github.lnikitin.asterleo.core.Sharing
import io.github.lnikitin.asterleo.core.TaskList
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.inPhrase
import io.github.lnikitin.asterleo.sharingText
import io.github.lnikitin.asterleo.taskCount
import io.github.lnikitin.asterleo.title
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch


/** What a member calls themselves */
@Composable
private fun NameField(name: String, go: () -> Unit, change: (String) -> Unit) = Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
    OutlinedTextField(
        name, { change(it.take(60)) }, Modifier.fillMaxWidth().testTag("own-name"), label = { Text(tr("Your name"), style = Type.Small) }, textStyle = Type.Body, singleLine = true,
        shape = RoundedCornerShape(20.dp), keyboardOptions = KeyboardOptions(KeyboardCapitalization.Words, imeAction = ImeAction.Go), keyboardActions = KeyboardActions { go() },
    )
    Text(tr("Only the members see it. For the server it is encrypted, like the whole list."), Modifier.padding(horizontal = 8.dp), style = Type.Small, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun Problem(text: String?) { if (text != null) Text(text, Modifier.testTag("error"), MaterialTheme.colorScheme.error, style = Type.Label) }

private class Asking(val title: String, val text: String, val yes: String, val act: () -> Unit)

/** Shares a list, or shows who has it and how to invite others */
@Composable
fun ShareSheet(list: String, close: () -> Unit) {
    val model = LocalModel.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val scheme = MaterialTheme.colorScheme
    val db = model.db
    val askPermission = rememberNotificationPermission()
    var name by remember { mutableStateOf(model.ownName) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var members by remember { mutableStateOf<Members?>(null) }
    var link by remember { mutableStateOf("") }
    var copied by remember { mutableStateOf(false) }
    var asking by remember { mutableStateOf<Asking?>(null) }
    var naming by remember { mutableStateOf(false) }
    if (copied) LaunchedEffect(Unit) { delay(2000); copied = false }
    if (db.list(list) == null) return LaunchedEffect(Unit) { close() }

    /** Does something with the list and shows how it is then. */
    fun run(then: () -> Unit = {}, act: (Sharing.() -> Unit)? = null) {
        if (busy) return
        scope.launch {
            busy = true
            error = null
            try {
                if (act != null) model.sharing(act)
                then()
                if (model.db.sharedList(list) == null) close() else {
                    val now = model.sharing { this.members(list) }
                    link = if (model.db.owns(list) && now.open) model.sharing { this.link(list) } else ""
                    members = now
                }
            } catch (e: ApiException) { error = e.sharingText }
            busy = false
        }
    }
    fun share() {
        val own = name.trim()
        if (own.isEmpty()) return
        model.edit { set("own_name", own) }
        run(askPermission) { this.share(list, own) } // now there are others from whom the user may want to hear
    }
    // Also when somebody joins at this moment
    LaunchedEffect(db.people(list).map { it.id }) {
        snapshotFlow { busy }.first { !it }
        if (model.db.sharedList(list) != null && members?.people?.map { it.id }?.toSet() != model.db.people(list).map { it.id }.toSet()) run()
    }

    Sheet(close) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = 24.dp).testTag("share-sheet"), Arrangement.spacedBy(16.dp)) {
            if (db.sharedList(list) == null) {
                Text(tr("Share list"), Modifier.semantics { heading() }, scheme.onSurface, style = Type.Sheet)
                Paragraph(tr("Everybody who has the link can see this list, even without an account. Whoever signs in and joins can also change it."))
                Text(tr("Tasks, steps, notes and due dates are shared. My Day, stars, reminders and the theme stay your own."), style = Type.Small, color = scheme.onSurfaceVariant)
                NameField(name, ::share) { name = it }
                Problem(error)
                BigButton(if (busy) tr("Connecting…") else tr("Create link"), ::share, Modifier.testTag("create-link"), enabled = !busy && name.isNotBlank(), icon = Icons.Link)
                return@Column
            }
            val owner = db.owns(list)
            Text(db.list(list)?.shownTitle.orEmpty(), Modifier.semantics { heading() }, scheme.onSurface, style = Type.Sheet)
            Problem(error)
            if (link.isNotEmpty()) Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(28.dp)).background(scheme.surfaceBright).padding(20.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
                Box(Modifier.clip(RoundedCornerShape(16.dp)).background(Color.White).padding(14.dp)) { QrCode(link, Modifier.size(168.dp)) }
                Text(link, Modifier.testTag("link"), scheme.onSurfaceVariant, style = Type.Small, maxLines = 1, overflow = TextOverflow.Ellipsis)
                BigButton(tr("Send link"), {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, db.list(list)?.name).putExtra(Intent.EXTRA_TEXT, link)
                    context.startActivity(Intent.createChooser(send, null))
                }, icon = Icons.Share)
                Chip(if (copied) tr("Copied") else tr("Copy link"), false, {
                    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Asterleo", link))
                    copied = true
                }, icon = Icons.Copy)
            }
            val known = members
            if (owner && known != null) Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(scheme.surfaceBright).padding(horizontal = 20.dp, vertical = 12.dp),
                Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(tr("The link works"), style = Type.Strong, color = scheme.onSurface)
                    Text(tr("Switch it off when everybody has joined. The members stay."), style = Type.Small, color = scheme.onSurfaceVariant)
                }
                Switch(known.open, { on -> run { setOpen(list, on) } }, Modifier.testTag("link-works"), enabled = !busy)
            }
            Text(tr("Members"), Modifier.padding(start = 8.dp, top = 4.dp).semantics { heading() }, scheme.primary, style = Type.Section)
            val names = db.people(list).associateBy { it.id }
            val people = known?.people ?: db.people(list).map { Members.Member(it.id, it.name, false, it.id == db.member(list)) }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                people.forEachIndexed { i, p ->
                    val person = names[p.id] ?: Person(p.id, p.name)
                    val shown = person.title
                    Row(
                        Modifier.fillMaxWidth().clip(segment(i, people.size, 20.dp)).background(scheme.surfaceBright).heightIn(min = 64.dp).padding(start = 16.dp, end = 8.dp),
                        Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
                    ) {
                        Face(person, 40.dp)
                        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
                            Text(shown, style = Type.Strong, color = scheme.onSurface)
                            val role = if (p.isMe && p.isOwner) "${tr("You")}, ${tr("Owner").inPhrase()}" else if (p.isMe) tr("You") else if (p.isOwner) tr("Owner") else null
                            if (role != null) Text(role, style = Type.Small, color = scheme.onSurfaceVariant)
                        }
                        if (p.isMe) Quiet(Icons.Pencil, tr("Your name")) { naming = true }
                        else if (owner && known != null) Quiet(Icons.Close, "${tr("Remove from list")}: $shown") {
                            asking = Asking(tr("Remove {0}?", shown), tr("The list disappears from the devices of this member and gets a new link. What they have already seen cannot be taken back."), tr("Remove from list")) {
                                run { remove(list, listOf(p.id)) }
                            }
                        }
                    }
                }
            }
            if (busy && known == null) LoadingIndicator(Modifier.size(48.dp).align(Alignment.CenterHorizontally))
            if (owner) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextAction(tr("New link"), {
                    asking = Asking(tr("Make a new link?"), tr("The old link stops working for good. The members stay."), tr("Create")) { run { remove(list, emptyList()) } }
                })
                TextAction(tr("Stop sharing"), {
                    asking = Asking(tr("Stop sharing?"), tr("The list stays with you and disappears from the devices of the other members."), tr("Stop sharing")) { run { leave(list, keep = true) } }
                }, Modifier.testTag("stop-sharing"), scheme.error)
            } else TextAction(tr("Leave list"), {
                asking = Asking(tr("Leave list?"), tr("The list disappears from your devices. With a link from the owner you can join again."), tr("Leave")) { run { leave(list, keep = false) } }
            }, color = scheme.error)
        }
    }
    asking?.let { a -> Question(a.title, a.text, a.yes, { asking = null }, a.act) }
    if (naming) OwnNameDialog(list) { naming = false }
}

@Composable
private fun Quiet(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, act: () -> Unit) =
    androidx.compose.material3.IconButton(act, Modifier.semantics { contentDescription = label }) { Icon(icon, null, Modifier.size(20.dp), MaterialTheme.colorScheme.onSurfaceVariant) }

@Composable
private fun OwnNameDialog(list: String, close: () -> Unit) {
    val model = LocalModel.current
    var name by remember { mutableStateOf(model.db.people(list).find { it.id == model.db.member(list) }?.name.orEmpty()) }
    fun save() {
        close()
        val own = name.trim()
        if (own.isNotEmpty()) model.edit { set("own_name", own); setOwnName(list, own) }
    }
    AlertDialog(
        close, { TextAction(tr("Save"), ::save) }, dismissButton = { TextAction(tr("Cancel"), close) },
        title = { Text(tr("Your name"), style = Type.Sheet) }, text = { NameField(name, ::save) { name = it } },
    )
}

/** Somebody has sent the user a link. */
@Composable
fun JoinSheet(invitation: Invitation, close: () -> Unit) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val scope = rememberCoroutineScope()
    val scheme = MaterialTheme.colorScheme
    val link = invitation.link
    val askPermission = rememberNotificationPermission()
    var look by remember(invitation) { mutableStateOf<Look?>(null) }
    var name by remember { mutableStateOf(model.ownName) }
    var busy by remember(invitation) { mutableStateOf(false) }
    var error by remember(invitation) { mutableStateOf(if (link == null) tr("The link is damaged. Copy it once more as a whole.") else null) }

    fun run(act: suspend () -> Unit) {
        if (busy) return
        scope.launch {
            busy = true
            error = null
            try { act() } catch (e: ApiException) { error = e.sharingText }
            busy = false
        }
    }
    fun open(list: String) {
        close()
        router.go(Screen.Home.LISTS)
        router.open(Screen.List(ViewRef.Of(list)))
    }
    fun read() { if (link != null) run { look = model.sharing { this.look(link) } } }
    fun join() {
        val own = name.trim()
        if (own.isEmpty() || link == null) return
        model.edit { set("own_name", own) }
        run {
            model.sharing { this.join(link, own) }
            askPermission()
            open(link.list)
        }
    }
    LaunchedEffect(invitation) {
        if (link != null && model.db.shared[link.list]?.locked == false) open(link.list) else read()
    }

    Sheet(close) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = 24.dp).testTag("join-sheet"), Arrangement.spacedBy(16.dp)) {
            val l = look
            Text(if (l == null) tr("Shared list") else tr("Join the list?"), Modifier.semantics { heading() }, scheme.onSurface, style = Type.Sheet)
            if (l != null) {
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(scheme.primaryContainer).padding(20.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
                    Icon(Icons.People, null, tint = scheme.onPrimaryContainer)
                    Column {
                        Text(l.name, style = Type.Section, color = scheme.onPrimaryContainer)
                        Text("${taskCount(l.tasks.size)} · ${l.people.joinToString { it.ifEmpty { tr("Without a name") } }}", style = Type.Small, color = scheme.onPrimaryContainer)
                    }
                }
                Paragraph(tr("The list appears on all your devices, and you can change it together with the others."))
                NameField(name, ::join) { name = it }
            }
            Problem(error)
            if (l == null && busy) LoadingIndicator(Modifier.size(56.dp).align(Alignment.CenterHorizontally))
            if (l != null) BigButton(if (busy) tr("Connecting…") else tr("Join"), ::join, Modifier.testTag("join"), enabled = !busy && name.isNotBlank())
            else if (!busy && link != null) BigButton(tr("Try again"), ::read)
            BigButton(if (l != null) tr("Not now") else tr("Close"), close, main = false)
        }
    }
}

/** The owner has changed the secret, and this member has missed it. */
@Composable
fun LockedNotice(modifier: Modifier = Modifier) = Row(
    modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(MaterialTheme.colorScheme.tertiaryContainer).padding(16.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
) {
    val color = MaterialTheme.colorScheme.onTertiaryContainer
    Icon(Icons.Key, null, tint = color)
    Text(tr("This list has a new link. Ask the owner for it. What you change until then stays on this device."), style = Type.Strong, color = color)
}

/** The last item in the menu of a list */
@Composable
fun DeleteItem(list: TaskList, act: () -> Unit) {
    val db = LocalModel.current.db
    if (db.sharedList(list.id) != null && !db.owns(list.id)) MenuItem(tr("Leave list"), Icons.Exit, danger = true, onClick = act)
    else MenuItem(tr("Delete list"), Icons.Trash, danger = true, onClick = act)
}

/** A member leaves the list, and the owner deletes it for all. That needs a connection. */
@Composable
fun LeaveDialog(list: TaskList, close: () -> Unit, done: () -> Unit) {
    val model = LocalModel.current
    val scope = rememberCoroutineScope()
    val owner = remember { model.db.owns(list.id) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    fun leave() {
        if (busy) return
        scope.launch {
            busy = true
            error = null
            try {
                model.sharing { this.leave(list.id, keep = false) }
                close()
                done()
            } catch (e: ApiException) { error = e.sharingText }
            busy = false
        }
    }
    AlertDialog(
        close, { TextAction(if (busy) tr("Connecting…") else if (owner) tr("Delete") else tr("Leave"), ::leave, Modifier.testTag("yes"), MaterialTheme.colorScheme.error) },
        dismissButton = { TextAction(tr("Cancel"), close) },
        title = { Text(if (owner) tr("Delete list?") else tr("Leave list?"), style = Type.Sheet) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(if (owner) tr("“{0}” and all its tasks will be deleted for all members.", list.shownTitle) else tr("The list disappears from your devices. With a link from the owner you can join again."), style = Type.Body)
                Problem(error)
            }
        },
    )
}
