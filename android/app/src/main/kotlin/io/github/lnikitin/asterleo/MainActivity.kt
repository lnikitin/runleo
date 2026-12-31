package io.github.lnikitin.asterleo

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.core.content.IntentCompat
import io.github.lnikitin.asterleo.core.received
import io.github.lnikitin.asterleo.ui.Root

class MainActivity : ComponentActivity() {
    private val router = Router()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        applyLanguage(model.db)
        if (savedInstanceState == null) follow(intent) else savedInstanceState.getStringArrayList("screens")?.let(router::restore)
        setContent { Root(model, router) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        follow(intent)
    }

    private fun follow(intent: Intent) {
        if (intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE) return take(intent)
        intent.data?.takeIf { it.scheme == "asterleo" }?.let(router::follow)
    }

    /** Another app shares something: it becomes a new task. */
    private fun take(intent: Intent) {
        val files = if (intent.action == Intent.ACTION_SEND) listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
        else IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty().filterNotNull()
        // Asterleo can open its own files, and nobody else may make it send them.
        val others = files.filter { it.scheme == "content" && it.authority?.endsWith("$packageName.files") == false }.take(20)
        val title = intent.getStringExtra(Intent.EXTRA_SUBJECT) ?: intent.getStringExtra(Intent.EXTRA_TITLE)
        val (name, note) = received(title.orEmpty(), intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty().take(100_000))
        if (name.isEmpty() && others.isEmpty()) return
        router.go(Screen.Home.MY_DAY)
        router.draft = Draft(shared = Shared(name.ifEmpty { model.nameOf(others[0]).substringBeforeLast('.') }, note, others))
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putStringArrayList("screens", router.save())
    }

    override fun onStart() {
        super.onStart()
        model.start()
    }

    override fun onResume() {
        super.onResume()
        model.listenForOthers() // also after the question for the permission
    }

    override fun onStop() {
        super.onStop()
        model.stop()
    }

    companion object {
        /** Opens a place in the app: myday, planned, add, task/ID, list/ID, list/ID/TASK. */
        fun link(context: Context, place: String) =
            Intent(Intent.ACTION_VIEW, Uri.parse("asterleo://$place"), context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}
