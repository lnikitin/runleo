package io.github.lnikitin.asterleo.core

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

    private fun api(server: String) = Api(server).also { api = it }

    /**
     * Returns when both sides have the same data. It may be broken off at any point and started again.
     * With [check] the checksums are compared as well, and if they differ, all rows are compared one by one.
     */
    @Synchronized
    fun sync(check: Boolean = false) {
        var reading = false // from the beginning: first find out what the server has, then send only what it lacks
        var checked = !check
        var refusals = 0
        while (true) {
            val start = storage.db
            if (!start.signedIn) return
            val keys = storage.keys ?: makeKey(start)
            if (start.cursor.isEmpty()) reading = true
            val sent = if (reading) emptyMap() else start.outgoing()
            val asked = start.time()
            val reply = try {
                api(start.server).sync(keys, start.cursor, sent, start.token, !checked && sent.isEmpty())
            } catch (e: ApiException.Unauthorized) {
                storage.edit { if (token == start.token) expire() }
                throw e
            } catch (e: ApiException.NeedsKey) {
                if (++refusals > 3) throw ApiException.Server(409) // it says one thing and then another
                val known = api(start.server).key(start.token)
                if (known == keys.check) continue
                // The server was restored from a copy that is older than the key: the key stays.
                if (known == null && api(start.server).key(start.token, keys.check) == keys.check) continue
                if (storage.keys === keys) storage.keep(null)
                throw e
            }
            if (reply.more && reply.cursor == start.cursor) throw ApiException.NotAsterleo() // this would never end
            val done = storage.edit {
                // Signed out in the meantime: the answer belongs to nobody.
                if (token != start.token || storage.keys !== keys) return@edit true
                merge(reply, sent, keys)
                setClock(reply.now, asked)
                reading = reply.more && (reading || reply.reset)
                // An edit in the meantime changes the sum, so only quiet moments count.
                if (reply.more || cursor.isEmpty() || isWaiting) return@edit false
                settle()
                if (isWaiting) return@edit false
                if (reply.digest != null) {
                    checked = true
                    forgetDeletions(keys)
                    if (reply.digest != digest(keys)) startOver()
                }
                checked && cursor.isNotEmpty()
            }
            storage.save()
            if (done) return
        }
    }

    /** The first device of an account makes the key, any other one needs the recovery code. */
    private fun makeKey(db: Database): Keys {
        if (api(db.server).key(db.token) != null) throw ApiException.NeedsKey()
        val keys = Keys.new()
        storage.keep(keys) // before the request: its answer may get lost
        storage.edit { set(CODE_SAVED, false) }
        if (api(db.server).key(db.token, keys.check) == keys.check) return keys
        storage.keep(null)
        storage.edit { set(CODE_SAVED, null) }
        throw ApiException.NeedsKey()
    }

    /** The user has entered the recovery code or scanned it. Returns false if it is the code of another account. */
    @Synchronized
    fun unlock(keys: Keys): Boolean {
        val db = storage.db
        if ((api(db.server).key(db.token) ?: api(db.server).key(db.token, keys.check)) != keys.check) return false
        storage.keep(keys)
        storage.edit {
            startOver()
            set(CODE_SAVED, true)
        }
        return true
    }

    /** The code is lost and with it everything on the server. What is on this device stays. */
    @Synchronized
    fun replaceKey() {
        val db = storage.db
        val old = api(db.server).key(db.token)
        val keys = Keys.new()
        storage.keep(keys)
        storage.edit {
            startOver()
            set(CODE_SAVED, false)
        }
        if (api(db.server).key(db.token, keys.check, old) != keys.check) throw ApiException.NeedsKey()
    }

    companion object {
        /** False until the user has written down the recovery code that this device has made. */
        const val CODE_SAVED = "code_saved"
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
                is ApiException.NeedsKey, is ApiException.OldApp -> 30_000 // only the user can help
                else -> min(30_000, maxOf(300, pause * 2))
            }
            // Without a connection it is tried again and again. An edit does not have to wait for the next attempt.
            if (pause == 0L) wake.receive() else withTimeoutOrNull(pause + Random.nextLong(pause / 2)) { wake.receive() }
        }
    }

    /** Keeps a connection open over which the server tells about changes of other devices. */
    private suspend fun listen() {
        var failures = 0
        while (true) {
            connected.first { it }
            val db = storage.db
            val keys = storage.keys
            if (!db.signedIn || keys == null) {
                connected.value = false // until the round after the next sign-in
                continue
            }
            val line = Line(db.server, keys, db.token)
            try {
                inBackground(line::close) { line.open() }
                while (true) {
                    val latest = inBackground(line::close) { line.next() }
                    failures = 0
                    if (latest > storage.db.revision) nudge()
                }
            } catch (_: ApiException) {
                // If only this connection does not work, a sync at growing intervals takes its place.
                if (failures > 0) delay(min(30_000L, 125L shl min(failures, 8)))
                failures++
            } finally {
                line.close()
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
