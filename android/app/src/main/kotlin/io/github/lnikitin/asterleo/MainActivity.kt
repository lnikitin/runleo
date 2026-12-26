package io.github.lnikitin.asterleo

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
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

    private fun follow(intent: Intent) { intent.data?.takeIf { it.scheme == "asterleo" }?.let(router::follow) }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putStringArrayList("screens", router.save())
    }

    override fun onStart() {
        super.onStart()
        model.start()
    }

    override fun onStop() {
        super.onStop()
        model.stop()
    }

    companion object {
        /** Opens a place in the app: myday, planned, add, task/ID, list/ID. */
        fun link(context: Context, place: String) =
            Intent(Intent.ACTION_VIEW, Uri.parse("asterleo://$place"), context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}
