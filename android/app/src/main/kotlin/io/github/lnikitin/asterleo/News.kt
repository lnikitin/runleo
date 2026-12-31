package io.github.lnikitin.asterleo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import io.github.lnikitin.asterleo.core.Activity
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Deed
import io.github.lnikitin.asterleo.core.bool

/** What others have done in the shared lists, as notifications. The texts are written on this phone: the server and Google do not know them. */
object News {
    private const val CHANNEL = "activity"
    /** Reminders have the same tags and another number. */
    const val ID = 1
    /** A setting of this device */
    const val OFF = "activity_off"

    fun areOn(db: Database) = db.settings[OFF].bool != true

    /** One for each task, or one for the list if much has happened. A newer one about the same task takes the place of the old one. */
    fun show(context: Context, db: Database, all: List<Activity>) {
        if (!areOn(db)) return
        for ((list, own) in all.groupBy { it.list }) {
            val name = db.list(list)?.title.orEmpty()
            if (own.size > 3) show(context, list, name, tr("Changes: {0}", own.size), "list/$list")
            else for (a in own) show(context, a.task, listOf(a.who, name).filter { it.isNotEmpty() }.joinToString(" · "), text(a), "list/$list/${a.task}")
        }
    }

    private fun text(a: Activity) = when (a.deed) {
        Deed.ADDED -> tr("New task: {0}", a.title)
        Deed.COMPLETED -> tr("Completed: {0}", a.title)
        Deed.ASSIGNED -> tr("Assigned to you: {0}", a.title)
    }

    private fun show(context: Context, tag: String, title: String, text: String, place: String) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, tr("Shared list activity"), NotificationManager.IMPORTANCE_DEFAULT).apply {
            description = tr("When others add or complete a task or assign one to you")
        })
        val open = PendingIntent.getActivity(context, 0, MainActivity.link(context, place), PendingIntent.FLAG_IMMUTABLE)
        fun builder(title: String) = Notification.Builder(context, CHANNEL).setSmallIcon(R.drawable.ic_notification).setColor(0xFF0F766E.toInt())
            .setContentTitle(title).setContentIntent(open).setAutoCancel(true)
        manager.notify(tag, ID, builder(title).setContentText(text).setCategory(Notification.CATEGORY_SOCIAL).setPublicVersion(builder("Asterleo").build()).build())
    }
}
