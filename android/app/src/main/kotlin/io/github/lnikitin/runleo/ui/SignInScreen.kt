package io.github.lnikitin.runleo.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import io.github.lnikitin.runleo.BuildConfig
import io.github.lnikitin.runleo.core.Api
import io.github.lnikitin.runleo.core.ApiException
import io.github.lnikitin.runleo.core.AuthOptions
import io.github.lnikitin.runleo.core.obj
import io.github.lnikitin.runleo.core.row
import io.github.lnikitin.runleo.core.string
import io.github.lnikitin.runleo.language
import io.github.lnikitin.runleo.text
import io.github.lnikitin.runleo.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private fun deviceName(context: Context): String =
    runCatching { Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME) }.getOrNull() ?: "${Build.MANUFACTURER} ${Build.MODEL}"

/** @param close leaves the screen when the user is only signing in again */
@Composable
fun SignInScreen(close: (() -> Unit)? = null) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val scheme = MaterialTheme.colorScheme
    val public = BuildConfig.SERVER
    var server by rememberSaveable { mutableStateOf(model.db.server.ifEmpty { public }) }
    var username by rememberSaveable { mutableStateOf(model.db.username) }
    var password by remember { mutableStateOf("") }
    var options by remember { mutableStateOf<AuthOptions?>(null) }
    var ownServer by rememberSaveable { mutableStateOf(public.isEmpty() || server != public) }
    var withPassword by rememberSaveable { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    fun run(action: suspend () -> Unit) {
        if (busy) return
        scope.launch {
            busy = true
            error = null
            try { action() } catch (e: ApiException) { error = e.text }
            busy = false
        }
    }

    suspend fun ask() {
        val found = withContext(Dispatchers.IO) { Api(server).authOptions() }
        model.edit { set("terms", found.terms) }
        withPassword = withPassword || found.providers.isEmpty()
        options = found
    }

    // Android 17 asks the user before an app may talk to a computer on the local network.
    val local = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { run { ask() } }
    fun connect() {
        if (server.isBlank()) return
        if (Build.VERSION.SDK_INT >= 37 && isLocal(server) && context.checkSelfPermission(LOCAL_NETWORK) != PackageManager.PERMISSION_GRANTED) local.launch(LOCAL_NETWORK)
        else run { ask() }
    }

    fun signIn() = run {
        val s = withContext(Dispatchers.IO) { Api(server).login(username.trim(), password, deviceName(context)) }
        model.signIn(s)
        close?.invoke()
    }

    /** Google and others open in the browser, so the app never sees the password. Android may close the app meanwhile. */
    fun browse(provider: String) {
        val api = Api(server)
        val state = Api.secret()
        val verifier = Api.secret()
        model.edit { set("sso", row("server" to api.server, "state" to state, "verifier" to verifier)) }
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(api.startUrl(provider, state, verifier, language)))
        // A browser that supports it opens as a sheet of this app.
        intent.putExtras(Bundle().apply { putBinder("android.support.customtabs.extra.SESSION", null) })
        if (runCatching { context.startActivity(intent) }.isFailure) error = tr("Could not open the browser")
    }

    LaunchedEffect(Unit) { if (server.isNotEmpty()) connect() }
    LaunchedEffect(router.signIn) {
        val link = router.signIn ?: return@LaunchedEffect
        snapshotFlow { busy }.first { !it }
        router.signIn = null
        val request = model.db.settings["sso"].obj ?: return@LaunchedEffect
        if (link.getQueryParameter("state") != request["state"].string) return@LaunchedEffect
        model.edit { set("sso", null) }
        run {
            val code = link.getQueryParameter("code") ?: throw ApiException.Refused(link.getQueryParameter("error") ?: "failed")
            val s = withContext(Dispatchers.IO) { Api(request["server"].string.orEmpty()).exchange(code, request["verifier"].string.orEmpty(), deviceName(context)) }
            model.signIn(s)
            close?.invoke()
        }
    }

    SystemBars(ListTheme.byId.getValue("philippines"))
    Box(Modifier.fillMaxSize(), Alignment.BottomCenter) {
        Backdrop(ListTheme.byId.getValue("philippines"), Modifier.fillMaxSize())
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top)).padding(horizontal = 24.dp).padding(top = 72.dp), Arrangement.spacedBy(8.dp)) {
            Text("RunLeo", style = Type.Huge, color = Color.White)
            Text(tr("Tasks, lists and reminders on your phone and computer"), Modifier.widthIn(max = 480.dp), Color.White, style = Type.Section.copy(fontWeight = androidx.compose.ui.text.font.FontWeight.Medium, fontSize = Type.Body.fontSize * 1.2f, lineHeight = Type.Body.lineHeight * 1.2f))
        }
        if (close != null) Box(Modifier.align(Alignment.TopStart).padding(16.dp).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top))) {
            RoundButton(Icons.Back, tr("Back"), close)
        }
        Column(
            Modifier.widthIn(max = 560.dp).fillMaxWidth().imePadding().clip(RoundedCornerShape(topStart = 36.dp, topEnd = 36.dp)).background(scheme.surfaceContainerLow)
                .animateContentSize().verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, top = 24.dp).navigationBarsPadding().padding(bottom = 16.dp),
            Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally,
        ) {
            error?.let { Text(it, Modifier.fillMaxWidth().padding(bottom = 8.dp).testTag("error"), scheme.error, style = Type.Label, textAlign = TextAlign.Center) }
            val o = options
            when {
                o == null && ownServer -> {
                    Field(server, { server = it }, tr("Server address"), "server", KeyboardType.Uri, ImeAction.Go) { connect() }
                    BigButton(if (busy) tr("Connecting…") else tr("Continue"), { connect() }, Modifier.testTag("connect"), enabled = !busy)
                }
                o == null -> if (busy) LoadingIndicator(Modifier.size(56.dp)) else BigButton(tr("Try again"), { connect() })
                withPassword -> {
                    Field(username, { username = it }, tr("Username"), "username", KeyboardType.Email, ImeAction.Next, androidx.compose.ui.autofill.ContentType.Username)
                    Field(password, { password = it }, tr("Password"), "password", KeyboardType.Password, ImeAction.Go, androidx.compose.ui.autofill.ContentType.Password) { signIn() }
                    BigButton(if (busy) tr("Connecting…") else tr("Sign in"), { signIn() }, Modifier.testTag("sign-in"), enabled = !busy)
                }
                else -> o.providers.forEachIndexed { i, p ->
                    val name = when (p) { "google" -> "Google"; "microsoft" -> "Microsoft"; "apple" -> "Apple"; else -> return@forEachIndexed }
                    BigButton(tr("Continue with $name"), { browse(p) }, Modifier.testTag("with-$p"), main = i == 0, enabled = !busy)
                }
            }
            if (o != null && o.providers.isNotEmpty()) TextAction(if (withPassword) tr("Back") else tr("Sign in with a password"), { withPassword = !withPassword }, Modifier.testTag("by-password"))
            if (o != null || !ownServer) TextAction(if (public.isEmpty() || ownServer) tr("Another server") else tr("I have my own server"), {
                options = null
                error = null
                ownServer = true
                withPassword = false
                if (server == public) server = ""
            }, Modifier.testTag("another-server"))
            else if (public.isNotEmpty()) TextAction(tr("Back"), { server = public; ownServer = false; connect() })
            if (o?.terms == true) Terms(Api.normalize(server))
        }
    }
}

private const val LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"

/** An address at home: a private range, a name without a dot or one of the local network. */
private fun isLocal(address: String): Boolean {
    val host = Uri.parse(Api.normalize(address)).host ?: return false
    return '.' !in host || host.endsWith(".local") || host.endsWith(".lan") || host.endsWith(".home.arpa") ||
        Regex("""(10|127)\..*|192\.168\..*|172\.(1[6-9]|2\d|3[01])\..*|169\.254\..*""").matches(host)
}

@Composable
private fun Field(
    value: String, set: (String) -> Unit, label: String, tag: String, type: KeyboardType, action: ImeAction,
    content: androidx.compose.ui.autofill.ContentType? = null, act: (() -> Unit)? = null,
) = OutlinedTextField(
    value, set, Modifier.fillMaxWidth().semantics { if (content != null) contentType = content }.testTag(tag), label = { Text(label, style = Type.Small) }, textStyle = Type.Body,
    singleLine = true, shape = RoundedCornerShape(20.dp), visualTransformation = if (type == KeyboardType.Password) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = type, imeAction = action),
    keyboardActions = if (act == null) KeyboardActions.Default else KeyboardActions { act() },
)

/** The translation holds two links in the form [text]({0}/page). */
@Composable
private fun Terms(server: String) {
    val style = TextLinkStyles(SpanStyle(textDecoration = TextDecoration.Underline))
    val text = tr("By signing in, you accept the [terms of service]({0}/terms) and the [privacy policy]({0}/privacy).", server)
    Text(buildAnnotatedString {
        var from = 0
        for (m in Regex("""\[(.+?)]\((.+?)\)""").findAll(text)) {
            append(text.substring(from, m.range.first))
            withLink(LinkAnnotation.Url(m.groupValues[2], style)) { append(m.groupValues[1]) }
            from = m.range.last + 1
        }
        append(text.substring(from))
    }, style = Type.Tiny, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
}
