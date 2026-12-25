package io.github.lnikitin.runleo

import android.app.Application
import android.content.Context
import android.content.res.Configuration

class App : Application() {
    lateinit var model: Model
        private set

    override fun onCreate() {
        super.onCreate()
        mark("app")
        model = Model(this)
        applyLanguage(model.db)
        SyncJob.plan(this)
        mark("app ready")
    }

    override fun onConfigurationChanged(new: Configuration) {
        super.onConfigurationChanged(new)
        applyLanguage(model.db)
        Widgets.update(this, model.db)
    }
}

/** The one model of the process: screens, widgets, reminders and background work share it. */
val Context.model get() = (applicationContext as App).model

fun mark(what: String) { android.util.Log.i("uitest", "START $what ${android.os.SystemClock.uptimeMillis() - android.os.Process.getStartUptimeMillis()}") }
