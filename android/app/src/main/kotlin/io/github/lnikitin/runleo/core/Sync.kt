package io.github.lnikitin.runleo.core

import kotlin.math.min
import kotlin.random.Random
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull

/** Sends local changes and takes in those from other devices. */
class Syncer(private val storage: Storage) {
    @Volatile
    private var api: Api? = null

    /** Breaks off a sync that is running, for example because the phone has moved to another network. */
    fun abort() { api?.abort() }

    /**
     * Returns when both sides have the same data. It may be broken off at any point and started again.
     * With [check] the checksums are compared as well, and if they differ, all rows are compared one by one.
     */
    @Synchronized
    fun sync(check: Boolean = false) {
        var reading = false // from the beginning: first find out what the server has, then send only what it lacks
        var checked = false
        while (true) {
            val start = storage.db
            if (!start.signedIn) return
            if (start.cursor.isEmpty()) reading = true
            val sent = if (reading) emptyMap() else start.outgoing()
            val api = Api(start.server).also { api = it }
            val reply = try {
                api.sync(start.cursor, sent, start.token, check && !checked && sent.isEmpty())
            } catch (e: ApiException.Unauthorized) {
                storage.edit { if (token == start.token) expire() }
                throw e
            }
            val mine = storage.edit {
                // Signed out in the meantime: the answer belongs to nobody.
                if (token != start.token) return@edit false
                merge(reply, sent)
                setClock(reply.now)
                // An edit in the meantime changes the sum, so only quiet moments count.
                if (reply.digest != null && !reply.more && pending == 0) {
                    checked = true
                    if (reply.digest != digest()) startOver()
                }
                true
            }
            storage.save()
            if (!mine) return
            reading = reply.more && (reading || reply.reset)
            val now = storage.db
            if (!reply.more && now.cursor.isNotEmpty() && now.outgoing(1).isEmpty()) return
        }
    }
}

/** Keeps the data of an open app up to date: sends every edit at once and hears from the server about those of others. */
class Live(private val storage: Storage, private val syncer: Syncer, private val report: (ApiException?) -> Unit) {
    private val wake = Channel<Unit>(Channel.CONFLATED)
    private val restarts = MutableStateFlow(0)
    private val connected = MutableStateFlow(false)

    /** There is something to send or to fetch. */
    fun nudge() { wake.trySend(Unit) }

    /** The network has changed: the old connections may be dead without anyone noticing. */
    fun restart() {
        syncer.abort()
        restarts.value++
    }

    /** Runs until it is cancelled. A request that is sending something at that moment is finished in the background. */
    suspend fun run() {
        restarts.collectLatest {
            connected.value = false
            coroutineScope {
                launch { exchange() }
                launch { listen() }
            }
        }
    }

    private suspend fun exchange() {
        var pause = 0L
        var lastCheck: Long? = null
        while (true) {
            val time = System.nanoTime() / 1_000_000_000
            val check = lastCheck == null || time - lastCheck > CHECK
            val error = try {
                inBackground { syncer.sync(check) }
                null
            } catch (e: ApiException) { e }
            if (error == null && check) lastCheck = time
            report(error)
            connected.value = error == null
            pause = when (error) {
                null -> 0
                is ApiException.TooManyRequests -> 20_000
                else -> min(30_000, maxOf(300, pause * 2))
            }
            // Without a connection it is tried again and again. An edit does not have to wait for the next attempt.
            if (pause == 0L) wake.receive() else withTimeoutOrNull(pause + Random.nextLong(pause / 2)) { wake.receive() }
        }
    }

    private suspend fun listen() {
        var failures = 0
        while (true) {
            connected.first { it }
            val db = storage.db
            if (!db.signedIn) {
                connected.value = false // until the round after the next sign-in
                continue
            }
            val api = Api(db.server)
            val latest = try {
                inBackground(api::abort) { api.waitForChange(db.revision, db.token) }
            } catch (_: ApiException) { null }
            if (latest != null) {
                failures = 0
                if (latest <= storage.db.revision) continue // our own change or half a minute of silence
            } else {
                // If only this request does not work, a sync at growing intervals takes its place.
                if (failures > 0) delay(min(30_000L, 125L shl min(failures, 8)))
                failures++
            }
            connected.value = false
            nudge()
        }
    }

    /** Runs a call that blocks. A cancelled coroutine does not wait for its end. */
    private suspend fun <T> inBackground(onCancel: () -> Unit = {}, call: () -> T): T = suspendCancellableCoroutine { c ->
        c.invokeOnCancellation { onCancel() }
        Dispatchers.IO.dispatch(c.context) { c.resumeWith(runCatching(call)) }
    }

    private companion object {
        const val CHECK = 6 * 3600L
    }
}
