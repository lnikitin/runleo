package io.github.lnikitin.asterleo

import android.app.Application
import android.content.Context
import android.content.res.Configuration

class App : Application() {
    lateinit var model: Model
        private set

    override fun onCreate() {
        super.onCreate()
        model = Model(this)
        applyLanguage(model.db)
        Push.start(this, model.db)
        SyncJob.plan(this)
    }

    override fun onConfigurationChanged(new: Configuration) {
        super.onConfigurationChanged(new)
        applyLanguage(model.db)
        Widgets.update(this, model.db)
    }
}

/** The one model of the process: screens, widgets, reminders and background work share it. */
val Context.model get() = (applicationContext as App).model
