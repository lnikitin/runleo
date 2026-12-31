package io.github.lnikitin.asterleo

import android.content.Context
import android.os.Handler
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Row
import io.github.lnikitin.asterleo.core.long
import io.github.lnikitin.asterleo.core.obj
import io.github.lnikitin.asterleo.core.string

/**
 * Lets the server wake this phone up when another member has done something in a shared list. Only Google can do that for an app that is
 * closed, and it learns nothing but the moment, see cloud/src/push.ts. On a phone without the services of Google, or with a server
 * that does not offer this, the app finds the changes out by itself every quarter of an hour.
 */
object Push {
    /** What the app has to know of the server's project at Google. The server tells it, so an app for all servers needs nothing built in. */
    private const val PROJECT = "push"
    private const val ASKED = "push_asked"
    private const val DAY = 24 * 3600_000L

    /** The sign-in for which Google has been asked since the app has been started */
    private var known: String? = null

    /** Before a message comes */
    fun start(context: Context, db: Database) { db.settings[PROJECT].obj?.let { open(context, it) } }

    private fun open(context: Context, project: Row): Boolean = runCatching {
        fun value(name: String) = project[name].string.orEmpty()
        val options = FirebaseOptions.Builder().setProjectId(value("project")).setApplicationId(value("app")).setApiKey(value("key")).setGcmSenderId(value("sender")).build()
        val old = FirebaseApp.getApps(context).firstOrNull()
        if (old?.options != options) {
            old?.delete()
            FirebaseApp.initializeApp(context, options)
        }
    }.isSuccess

    /** The server could not be told: the next time that the app is opened. */
    @Synchronized
    fun again() { known = null }

    /** Whenever the app is opened, and after everything that this depends on. Not on the main thread. */
    @Synchronized
    fun refresh(context: Context, model: Model) {
        val storage = model.storage
        val db = storage.db
        if (!db.signedIn || db.shared.isEmpty() || !News.areOn(db) || !Reminders.areOn(context)) {
            if (known == null) return
            if (runCatching { model.syncer.wake(null) }.isSuccess) known = null
            return
        }
        if (known == db.token) return
        val now = System.currentTimeMillis()
        if (now - (db.settings[ASKED].long ?: 0) > DAY) {
            val project = runCatching { model.syncer.authOptions(db.server).second.push }.getOrElse { return }
            storage.edit {
                set(PROJECT, project)
                set(ASKED, now)
            }
        }
        if (!open(context, storage.db.settings[PROJECT].obj ?: return)) return
        // The answer comes to PushService.
        if (runCatching { FirebaseMessaging.getInstance().register() }.isSuccess) known = db.token
    }
}

/** Messages of Google come here, also if the app is closed. */
class PushService : FirebaseMessagingService() {
    override fun onRegistered(installationId: String) { if (runCatching { model.syncer.wake(installationId) }.isFailure) Push.again() }

    override fun onMessageReceived(message: RemoteMessage) {
        // What the sync brings is told by the model. Without a connection Android tries it again soon.
        if (runCatching { model.syncer.sync() }.isFailure) SyncJob.now(this)
        model.bringOutsideUpToDate()
        Handler(mainLooper).post { model.refresh() }
    }
}
