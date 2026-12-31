package io.github.lnikitin.asterleo

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Storage
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.at
import io.github.lnikitin.asterleo.core.day
import io.github.lnikitin.asterleo.core.long
import io.github.lnikitin.asterleo.core.plusDays
import io.github.lnikitin.asterleo.core.reminders
import java.time.LocalDate
import kotlin.concurrent.thread

/** One alarm is set for the nearest reminder. When it goes off, everything due is shown and the next alarm is set. */
object Reminders {
    private const val CHANNEL = "reminders"
    private const val LATE = 12 * 3600_000L

    @Synchronized
    fun refresh(context: Context, storage: Storage) {
        val now = System.currentTimeMillis()
        val db = storage.db
        // If the phone was off, reminders of the last hours are shown when it is on again.
        val seen = maxOf(db.settings["reminded"].long ?: now, now - LATE)
        val due = if (db.hasAccount) db.reminders(seen, now) else emptyList()
        due.forEach { show(context, db, it) }
        if (due.isNotEmpty() || now - (db.settings["reminded"].long ?: 0) > 3600_000) {
            storage.edit { set("reminded", now) }
            storage.save()
        }
        removeFinished(context, db)
        setAlarm(context, if (db.hasAccount) db.reminders(now).firstOrNull()?.reminder else null)
    }

    /** Reminders to the minute need a permission. Without it they may come a few minutes late. */
    fun areExact(context: Context) = Build.VERSION.SDK_INT < 31 || context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    fun areOn(context: Context) = context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    private fun setAlarm(context: Context, at: Long?) {
        val alarms = context.getSystemService(AlarmManager::class.java)
        val intent = PendingIntent.getBroadcast(context, 0, Intent(context, ReminderReceiver::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        if (at == null) alarms.cancel(intent)
        else if (areExact(context)) alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent)
        else alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent)
        // At midnight My Day starts fresh in the widgets as well. That does not have to wake the phone.
        alarms.set(AlarmManager.RTC, LocalDate.now().plusDays(1).at(0), PendingIntent.getBroadcast(context, 1, Intent(context, ReminderReceiver::class.java), PendingIntent.FLAG_IMMUTABLE))
    }

    private fun show(context: Context, db: Database, t: TaskItem) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, tr("Reminders"), NotificationManager.IMPORTANCE_HIGH).apply { description = tr("Task reminders") })
        val today = LocalDate.now()
        val text = listOfNotNull(db.list(t.listId)?.title, t.due?.let { tr("Due: {0}", it.text(today).inPhrase()).inPhrase() }).joinToString(" · ")
        fun action(name: String, label: String) = Notification.Action.Builder(null, tr(label), PendingIntent.getBroadcast(
            context, 0, Intent(context, ReminderReceiver::class.java).setAction(name).setData(Uri.parse("task:${t.id}")), PendingIntent.FLAG_IMMUTABLE)).build()
        val open = PendingIntent.getActivity(context, 0, MainActivity.link(context, "task/${t.id}"), PendingIntent.FLAG_IMMUTABLE)
        fun builder(title: String) = Notification.Builder(context, CHANNEL).setSmallIcon(R.drawable.ic_notification).setColor(0xFF0F766E.toInt())
            .setContentTitle(title).setCategory(Notification.CATEGORY_REMINDER).setContentIntent(open).setAutoCancel(true)
            .setWhen(t.reminder ?: 0).setShowWhen(true)
        manager.notify(t.id, 0, builder(t.title).setContentText(text).setPublicVersion(builder("Asterleo").build())
            .addExtras(android.os.Bundle().apply { putLong("at", t.reminder ?: 0) })
            .addAction(action("done", "Mark as completed")).addAction(action("hour", "In an hour")).addAction(action("tomorrow", "Tomorrow")).build())
    }

    /** Finished or put off on another device: the notification is no longer needed. */
    private fun removeFinished(context: Context, db: Database) {
        val manager = context.getSystemService(NotificationManager::class.java)
        for (n in manager.activeNotifications) {
            if (n.id == News.ID) continue
            val t = db.task(n.tag ?: continue)
            if (t == null || t.isDone || t.reminder != n.notification.extras.getLong("at")) manager.cancel(n.tag, n.id)
        }
    }

    fun perform(action: String?, id: String, db: Database, now: Long = System.currentTimeMillis()) {
        val t = db.task(id) ?: return
        val today = now.day()
        when (action) {
            "done" -> db.setDone(id, true)
            "hour" -> db.setReminder(id, now + 3600_000)
            "tomorrow" -> {
                val at = t.reminder ?: now
                db.setReminder(id, at.plusDays(maxOf(1, today.toEpochDay() + 1 - at.day().toEpochDay())))
                if (t.due != null && t.due <= today) db.setDue(id, today.plusDays(1))
            }
        }
    }
}

/** The alarm, the buttons of a notification, and everything that makes Android forget the alarm. */
class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val result = goAsync()
        val id = intent.data?.schemeSpecificPart
        thread {
            try {
                if (id != null) context.model.editInBackground { Reminders.perform(intent.action, id, this) }
                else context.model.bringOutsideUpToDate()
            } finally {
                result.finish()
            }
        }
    }
}
