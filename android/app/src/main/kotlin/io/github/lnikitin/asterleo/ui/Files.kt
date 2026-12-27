package io.github.lnikitin.asterleo.ui

import android.Manifest
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearWavyProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import io.github.lnikitin.asterleo.core.Attachment
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.Upload
import io.github.lnikitin.asterleo.short
import io.github.lnikitin.asterleo.sizeText
import io.github.lnikitin.asterleo.tr
import java.io.File
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import kotlin.math.roundToInt

/** Files of the task, those that are still on their way, and the ways to add some */
@Composable
fun Files(t: TaskItem, waiting: List<Upload>, modifier: Modifier) {
    val model = LocalModel.current
    val context = LocalContext.current
    val adds = model.db.allowsFiles
    val count = t.files.size + waiting.size + if (adds) 1 else 0
    var deleting by remember { mutableStateOf<Attachment?>(null) }
    fun percent(f: Attachment) = model.progress[f.id]?.let { (it * 100).roundToInt() }
    Column(modifier, Arrangement.spacedBy(2.dp)) {
        t.files.forEachIndexed { i, f ->
            val about = percent(f)?.let { tr("Loading: {0}%", it) } ?: sizeText(f.size)
            FileRow(f, about, segment(i, count, 20.dp), remove = { deleting = f }) { model.openFile(context, f) }
        }
        waiting.forEachIndexed { i, u ->
            val problem = u.problem
            val about = if (problem != null) "${problem.short}. ${tr("Try again")}" else percent(u.file)?.let { tr("Sending: {0}%", it) } ?: tr("Waiting to be sent")
            FileRow(u.file, about, segment(t.files.size + i, count, 20.dp), late = problem != null, remove = { model.edit { removeFile(t.id, u.file.id) } },
                open = if (problem == null) null else { { model.edit { retryFile(u.file.id) } } })
        }
        if (adds) AddFile(t.id, segment(count - 1, count, 20.dp))
    }
    deleting?.let { f -> Question(tr("Delete file?"), tr("“{0}” will be deleted permanently.", f.name), tr("Delete"), { deleting = null }) { model.edit { removeFile(t.id, f.id) } } }
}

@Composable
private fun FileRow(f: Attachment, about: String, shape: Shape, late: Boolean = false, remove: () -> Unit, open: (() -> Unit)?) {
    val scheme = MaterialTheme.colorScheme
    val part = LocalModel.current.progress[f.id]
    Row(
        Modifier.fillMaxWidth().clip(shape).background(scheme.surfaceBright).then(if (open == null) Modifier else Modifier.clickable(role = Role.Button, onClick = open)).heightIn(min = 68.dp).padding(start = 16.dp, end = 8.dp).testTag("file"),
        Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
    ) {
        Box(Modifier.size(40.dp).background(scheme.primaryContainer, RoundedCornerShape(12.dp)), Alignment.Center) {
            val kind = f.name.substringAfterLast('.', "").takeIf { x -> x.length in 1..4 && x.all { it.isLetterOrDigit() } }
            if (kind != null) Text(kind.uppercase(), style = Type.Tiny.copy(fontWeight = FontWeight.Bold), color = scheme.onPrimaryContainer, maxLines = 1)
            else Icon(Icons.Document, null, Modifier.size(22.dp), scheme.onPrimaryContainer)
        }
        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(f.name, style = Type.Strong, color = scheme.onSurface, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            Text(about, style = Type.Small, color = if (late) scheme.error else scheme.onSurfaceVariant)
            if (part != null) LinearWavyProgressIndicator({ part }, Modifier.fillMaxWidth().padding(top = 4.dp))
        }
        val label = "${tr("Delete file")}: ${f.name}"
        Box(Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = remove).semantics { contentDescription = label }, Alignment.Center) { Icon(Icons.Close, null, Modifier.size(20.dp), scheme.onSurfaceVariant) }
    }
}

@Composable
private fun AddFile(task: String, shape: Shape) {
    val model = LocalModel.current
    val context = LocalContext.current
    val scheme = MaterialTheme.colorScheme
    val focus = LocalFocusManager.current
    var menu by remember { mutableStateOf(false) }
    val photo = File(context.cacheDir, "photo/photo.jpg")
    val shoot = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { taken ->
        if (taken) model.addFiles(task, listOf(Uri.fromFile(photo)), "${LocalDateTime.now().format(DateTimeFormatter.ofPattern("yyyy-MM-dd HH.mm.ss"))}.jpg")
    }
    val camera = {
        photo.parentFile?.mkdirs()
        runCatching { shoot.launch(FileProvider.getUriForFile(context, "${context.packageName}.files", photo)) } // a device may have no app for it
        Unit
    }
    // The app reads the QR codes of other devices, so Android asks whether it may use the camera at all.
    val allow = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { if (it) camera() }
    val pictures = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { model.addFiles(task, it) }
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { model.addFiles(task, it) }
    Box {
        Row(
            Modifier.fillMaxWidth().clip(shape).background(scheme.surfaceBright).clickable(role = Role.Button) { focus.clearFocus(); menu = true }.heightIn(min = 56.dp).padding(start = 16.dp, end = 20.dp).testTag("add-file"),
            Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
        ) {
            Box(Modifier.size(40.dp), Alignment.Center) { Icon(Icons.Attach, null, Modifier.size(22.dp), scheme.primary) }
            Text(tr("Add file"), style = Type.Strong, color = scheme.primary)
        }
        Menu(menu, { menu = false }) {
            if (context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) MenuItem(tr("Take a photo"), Icons.Camera) {
                menu = false
                if (context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) camera() else allow.launch(Manifest.permission.CAMERA)
            }
            MenuItem(tr("Choose photos"), Icons.Photo) {
                menu = false
                pictures.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
            }
            MenuItem(tr("Choose files"), Icons.Document) {
                menu = false
                files.launch(arrayOf("*/*"))
            }
        }
    }
}
