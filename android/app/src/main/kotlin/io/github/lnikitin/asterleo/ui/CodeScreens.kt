package io.github.lnikitin.asterleo.ui

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.PersistableBundle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Keys
import io.github.lnikitin.asterleo.core.Syncer
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.tr
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The user has put off writing down the recovery code; a notice reminds of it. */
const val CODE_LATER = "code_later"

/** Asks for the PIN or the fingerprint of the phone before [act]. A phone without a lock goes on at once. */
@Composable
fun rememberOwner(act: () -> Unit): () -> Unit {
    val context = LocalContext.current
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { if (it.resultCode == Activity.RESULT_OK) act() }
    return {
        @Suppress("DEPRECATION") // the only way that works on all versions of Android
        val question = context.getSystemService(KeyguardManager::class.java).createConfirmDeviceCredentialIntent("Asterleo", tr("Confirm that it is you"))
        if (question == null) act() else ask.launch(question)
    }
}

/** A page with a title and text. */
@Composable
fun Page(close: (() -> Unit)?, title: String, content: @Composable ColumnScope.() -> Unit) {
    val scheme = MaterialTheme.colorScheme
    SystemBars(ListTheme.app)
    Column(
        Modifier.fillMaxSize().background(scheme.surfaceContainer).imePadding().verticalScroll(rememberScrollState())
            .padding(start = 20.dp, end = 20.dp, top = topSpace(false), bottom = 24.dp).navigationBarsPadding(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(Modifier.widthIn(max = 520.dp).fillMaxWidth(), Arrangement.spacedBy(16.dp)) {
            if (close != null) RoundButton(Icons.Back, tr("Back"), close)
            Text(title, Modifier.semantics { heading() }, scheme.onSurface, style = Type.Title)
            content()
        }
    }
}

@Composable
fun Paragraph(text: String) = Text(text, style = Type.Body, color = MaterialTheme.colorScheme.onSurfaceVariant)

/** @param first right after this device has made the key */
@Composable
fun CodeScreen(first: Boolean = false, close: () -> Unit) {
    val model = LocalModel.current
    val context = LocalContext.current
    val scheme = MaterialTheme.colorScheme
    val keys = model.keys ?: return
    // The code is not to be seen in the overview of open apps.
    val activity = LocalActivity.current
    if (Build.VERSION.SDK_INT >= 33) DisposableEffect(activity) {
        activity?.setRecentsScreenshotEnabled(false)
        onDispose { activity?.setRecentsScreenshotEnabled(true) }
    }
    var copied by remember { mutableStateOf(false) }
    if (copied) LaunchedEffect(Unit) { delay(2000); copied = false }
    if (first) BackHandler { model.edit { set(CODE_LATER, true) } }
    Page(if (first) null else close, if (first) tr("Save your recovery code") else tr("Recovery code")) {
        if (first) Paragraph(tr("Your tasks are encrypted on this device before they are sent. Nobody else can read them, not even the server."))
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(28.dp)).background(scheme.surfaceBright).padding(20.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
            Box(Modifier.clip(RoundedCornerShape(16.dp)).background(Color.White).padding(14.dp)) { QrCode(keys.qrText, Modifier.size(176.dp)) }
            val parts = keys.recoveryCode.split("-")
            Text(
                parts.take(4).joinToString(" ") + "\n" + parts.drop(4).joinToString(" "), Modifier.semantics { contentDescription = keys.recoveryCode }.testTag("code"),
                scheme.onSurface, style = Type.Section.copy(fontFamily = FontFamily.Monospace), textAlign = TextAlign.Center,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Chip(if (copied) tr("Copied") else tr("Copy"), false, {
                    val clip = ClipData.newPlainText("Asterleo", keys.recoveryCode)
                    // The preview of the clipboard does not show it.
                    clip.description.extras = PersistableBundle().apply { putBoolean(if (Build.VERSION.SDK_INT >= 33) ClipDescription.EXTRA_IS_SENSITIVE else "android.content.extra.IS_SENSITIVE", true) }
                    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
                    copied = true
                }, icon = Icons.Copy)
                Chip(tr("Save to…"), false, {
                    val text = "Asterleo, ${tr("Recovery code").lowercase()} (${model.db.username}): ${keys.recoveryCode}"
                    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
                }, icon = Icons.Share)
            }
        }
        Paragraph(tr("If you lose all your devices, only this code brings your tasks back. Keep it in a password manager or on paper."))
        Paragraph(tr("To connect a new device, sign in on it and scan this QR code or type the code."))
        Text(tr("Do not show this code to anyone: it opens all your tasks."), style = Type.Strong, color = scheme.onSurface)
        if (model.db.settings[Syncer.CODE_SAVED].bool == false) {
            BigButton(tr("I have saved the code"), { model.edit { set(Syncer.CODE_SAVED, true) }; close() }, Modifier.testTag("code-saved"))
            if (first) BigButton(tr("Later"), { model.edit { set(CODE_LATER, true) } }, main = false)
        }
    }
}

@Composable
internal fun QrCode(text: String, modifier: Modifier) {
    val code = remember(text) { QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 0)) }
    Canvas(modifier.aspectRatio(1f).semantics { contentDescription = "QR" }) {
        val n = code.width
        for (y in 0 until n) {
            var x = 0
            while (x < n) { // one rectangle for neighbors, so that no seams are visible
                val from = x
                while (x < n && code[x, y]) x++
                if (x > from) drawRect(Color.Black, Offset(size.width * from / n, size.height * y / n), Size(size.width * (x - from) / n, size.height / n + .5f)) else x++
            }
        }
    }
}

/** A new device needs the key of the account. */
@Composable
fun EnterCodeScreen(close: (() -> Unit)? = null) {
    val model = LocalModel.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val scheme = MaterialTheme.colorScheme
    var code by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var scanning by remember { mutableStateOf(false) }
    var startOver by remember { mutableStateOf(false) }

    fun run(action: suspend () -> Unit) {
        if (busy) return
        scope.launch {
            busy = true
            error = null
            try { action() } catch (e: ApiException) { error = e.text }
            busy = false
        }
    }

    fun enter(text: String) {
        val keys = Keys.read(text)
        if (keys == null) error = tr("There is a mistake in the code. Check the characters.")
        else run { if (model.unlock(keys)) close?.invoke() else error = tr("This is the code of another account") }
    }

    val camera = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { scanning = it }
    if (scanning) {
        BackHandler { scanning = false }
        Page({ scanning = false }, tr("Scan the QR code")) {
            Paragraph(tr("Point the camera at the QR code on your other device"))
            Scanner({ text ->
                if (Keys.read(text) != null) {
                    scanning = false
                    enter(text)
                }
            }, Modifier.fillMaxWidth())
        }
        return
    }
    Page(close, tr("Enter the recovery code")) {
        Paragraph(tr("Your tasks are encrypted, and only your devices have the key. On a device where you are already signed in, open Settings → Recovery code."))
        if (context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
            BigButton(tr("Scan the QR code"), {
                if (context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) scanning = true else camera.launch(Manifest.permission.CAMERA)
            }, icon = Icons.Scan)
        }
        OutlinedTextField(
            code, { code = it.uppercase() }, Modifier.fillMaxWidth().testTag("code-entry"), label = { Text(tr("Recovery code"), style = Type.Small) },
            textStyle = Type.Body.copy(fontFamily = FontFamily.Monospace), shape = RoundedCornerShape(20.dp), minLines = 2, isError = error != null,
            keyboardOptions = KeyboardOptions(KeyboardCapitalization.Characters, autoCorrectEnabled = false, keyboardType = KeyboardType.Password, imeAction = ImeAction.Go),
            keyboardActions = KeyboardActions { enter(code) },
        )
        error?.let { Text(it, Modifier.testTag("error"), scheme.error, style = Type.Label) }
        BigButton(if (busy) tr("Connecting…") else tr("Continue"), { enter(code) }, Modifier.testTag("code-continue"), main = false, enabled = !busy && code.isNotBlank())
        Spacer(Modifier.height(8.dp))
        TextAction(tr("I do not have the code"), { startOver = true })
        if (close == null) TextAction(tr("Sign out"), { run { model.signOut() } })
    }
    if (startOver) Question(
        tr("Start over?"),
        tr("Without the code nobody can read the tasks on the server. They will be deleted, and you will get a new code. Tasks that are still on your other devices will come back when you enter the new code there."),
        tr("Delete and start over"), { startOver = false },
    ) { run { model.replaceKey(); close?.invoke() } }
}
