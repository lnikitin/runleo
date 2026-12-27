package io.github.lnikitin.asterleo

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Handler
import io.github.lnikitin.asterleo.core.ApiException
import kotlin.concurrent.thread

/** Syncs while the app is closed: every quarter of an hour, and as soon as possible when there is something to send. */
class SyncJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        thread(name = "sync") {
            val error = runCatching {
                model.syncer.sync(check = params.jobId == REGULAR)
                if (model.storage.db.uploads.isNotEmpty()) {
                    model.syncer.files.send()
                    model.syncer.sync() // now the tasks have the files
                    model.syncer.files.send() // and nothing is waiting any more
                }
            }.exceptionOrNull()
            model.bringOutsideUpToDate()
            Handler(mainLooper).post { model.refresh() }
            // Android tries again later, with a growing pause.
            jobFinished(params, params.jobId == NOW && error is ApiException && error !is ApiException.Unauthorized && error !is ApiException.OldApp && error !is ApiException.Moved)
        }
        return true
    }

    /** The connection is gone or the time is up. The sync goes on where it was. */
    override fun onStopJob(params: JobParameters) = params.jobId == NOW

    companion object {
        private const val REGULAR = 1
        private const val NOW = 2

        private fun job(context: Context, id: Int) = JobInfo.Builder(id, ComponentName(context, SyncJob::class.java))
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setPersisted(true)

        fun plan(context: Context) {
            val jobs = context.getSystemService(JobScheduler::class.java)
            if (jobs.getPendingJob(REGULAR) == null) jobs.schedule(job(context, REGULAR).setPeriodic(15 * 60_000L).build())
        }

        fun now(context: Context) {
            val info = job(context, NOW).setBackoffCriteria(10_000, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
            if (Build.VERSION.SDK_INT >= 31) info.setExpedited(true)
            context.getSystemService(JobScheduler::class.java).schedule(info.build())
        }
    }
}
