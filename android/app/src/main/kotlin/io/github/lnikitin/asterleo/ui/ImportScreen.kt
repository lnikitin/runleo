package io.github.lnikitin.asterleo.ui

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.Reading
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.Api
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Brought
import io.github.lnikitin.asterleo.core.ImportException
import io.github.lnikitin.asterleo.core.TodoAccess
import io.github.lnikitin.asterleo.core.TodoData
import io.github.lnikitin.asterleo.core.obj
import io.github.lnikitin.asterleo.core.row
import io.github.lnikitin.asterleo.core.string
import io.github.lnikitin.asterleo.microsoft
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private const val HELP = "https://github.com/lnikitin/runleo#3-moving-from-microsoft-to-do"

/** Copies everything from Microsoft To Do. */
@Composable
fun ImportScreen(close: () -> Unit) {
    val model = LocalModel.current
    val router = LocalRouter.current

    // Microsoft opens in the browser, and Android may close the app meanwhile.
    LaunchedEffect(router.import) {
        val link = router.import ?: return@LaunchedEffect
        router.import = null
        val request = model.db.settings["import"].obj ?: return@LaunchedEffect
        if (link.getQueryParameter("state") != request["state"].string) return@LaunchedEffect
        model.edit { set("import", null) }
        val code = link.getQueryParameter("code")
        if (code != null) model.import(request, code)
        else model.importError = if (link.getQueryParameter("error") == "access_denied") ImportException.Cancelled() else ImportException.Refused()
    }

    val brought = model.brought
    val reading = model.reading
    Page(close, if (brought == null) tr("Import from Microsoft To Do") else tr("Import finished")) {
        when {
            brought != null -> Finished(brought.first, brought.second) { model.brought = null; close(); router.go(Screen.Home.LISTS) }
            reading != null -> Progress(reading)
            else -> Start()
        }
    }
}

@Composable
private fun Start() {
    val model = LocalModel.current
    val context = LocalContext.current
    var access by remember { mutableStateOf<TodoAccess?>(null) }
    var missing by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(attempt) {
        try {
            access = withContext(Dispatchers.IO) { Api(model.db.server).authOptions().todo }
            missing = access == null
            error = null
        } catch (e: ApiException) { error = e.text }
    }

    fun open(access: TodoAccess) {
        model.importError = null
        val request = row("state" to Api.secret(), "verifier" to Api.secret(), "client" to access.client, "tenant" to access.tenant)
        model.edit { set("import", request) }
        val page = microsoft(request).signInUrl(request["state"].string!!, request["verifier"].string!!)
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(page)).putExtras(Bundle().apply { putBinder("android.support.customtabs.extra.SESSION", null) })
        if (runCatching { context.startActivity(intent) }.isFailure) error = tr("Could not open the browser")
    }

    Paragraph(tr("Lists, tasks, steps, notes, files, due dates, reminders and recurrences are copied. Nothing changes in Microsoft To Do."))
    Paragraph(tr("This device gets the tasks directly from Microsoft and encrypts them. The Asterleo server sees neither the tasks nor the permission to read them."))
    Paragraph(tr("You can repeat the import at any time: there will be no duplicates, and what you have changed in Asterleo stays."))
    Paragraph(tr("Groups of lists, My Day and themes are not copied."))
    (model.importError?.text ?: error)?.let { Text(it, Modifier.testTag("error"), MaterialTheme.colorScheme.error, style = Type.Label) }
    val ready = access
    when {
        ready != null -> BigButton(tr("Continue with Microsoft"), { open(ready) }, Modifier.testTag("with-microsoft"))
        missing -> {
            Text(tr("This server is not set up for the import. Its administrator can turn it on."), style = Type.Strong, color = MaterialTheme.colorScheme.onSurface)
            BigButton(tr("Instructions"), { context.openPage(HELP) }, main = false)
        }
        error != null -> BigButton(tr("Try again"), { attempt++ })
        else -> Box(Modifier.fillMaxWidth(), Alignment.Center) { LoadingIndicator(Modifier.size(56.dp)) }
    }
}

@Composable
private fun Progress(reading: Reading) {
    val model = LocalModel.current
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(28.dp)).background(MaterialTheme.colorScheme.surfaceBright).padding(24.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
        LoadingIndicator(Modifier.size(72.dp))
        Text(if (reading.files) tr("Copying the files…") else tr("Reading your tasks…"), style = Type.Strong, color = MaterialTheme.colorScheme.onSurface)
        if (reading.files) Paragraph(tr("Tasks with files: {0} of {1}", reading.done, reading.all))
        else if (reading.all > 0) {
            Paragraph(tr("Lists: {0} of {1}", reading.done, reading.all))
            Paragraph(tr("Tasks: {0}", reading.tasks))
        }
    }
    if (!reading.files) BigButton(tr("Cancel"), { model.stopImport() }, main = false)
    else if (model.filesGoOn) BigButton(tr("Skip the files"), { model.skipFiles() }, Modifier.testTag("skip-files"), main = false)
}

@Composable
private fun Finished(data: TodoData, brought: Brought, close: () -> Unit) {
    val model = LocalModel.current
    val scheme = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(28.dp)).background(scheme.surfaceBright).padding(24.dp), Arrangement.spacedBy(4.dp)) {
        Text(tr("Tasks added: {0}", brought.added), Modifier.testTag("import-added"), scheme.onSurface, style = Type.Section)
        if (brought.files > 0) Paragraph(tr("Files added: {0}", brought.files))
        if (brought.changed > 0) Paragraph(tr("Tasks updated: {0}", brought.changed))
        if (brought.same > 0) Paragraph(tr("Already up to date: {0}", brought.same))
        if (brought.deleted > 0) {
            Paragraph(tr("Deleted in Asterleo and not brought back: {0}", brought.deleted))
            Chip(tr("Bring back"), false, model::bringBack)
        }
    }
    Tasks(tr("Check the recurrence of these tasks: Asterleo repeats them in a simpler way."), data.recurrence)
    Tasks(tr("Not all files of these tasks were copied. They are still in Microsoft To Do."), data.attachments)
    BigButton(tr("Continue"), close, Modifier.testTag("import-close"))
}

/** Tasks that need a look. A tap opens one of them. */
@Composable
private fun Tasks(title: String, ids: List<String>) {
    val db = LocalModel.current.db
    val router = LocalRouter.current
    val scheme = MaterialTheme.colorScheme
    val tasks = ids.mapNotNull(db::task)
    if (tasks.isEmpty()) return
    Text(title, Modifier.padding(top = 8.dp), scheme.onSurface, style = Type.Strong)
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        tasks.forEachIndexed { i, t ->
            Text(
                t.title, Modifier.fillMaxWidth().clip(segment(i, tasks.size, 20.dp)).background(scheme.surfaceBright)
                    .clickable(role = Role.Button) { router.open(Screen.Task(t.id)) }.heightIn(min = 52.dp).padding(horizontal = 16.dp, vertical = 14.dp),
                scheme.onSurface, style = Type.Body, maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
