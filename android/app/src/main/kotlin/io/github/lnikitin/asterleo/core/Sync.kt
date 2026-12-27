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
    val sharing = Sharing(this, storage)
    val files = Attachments(this, storage)

    internal var standIn: StandIn? = null

    @Volatile
    private var api: Api? = null

    /** Breaks off a sync that is running, for example because the phone has moved to another network. */
    fun abort() { api?.abort() }

    internal fun api(server: String = storage.db.server) = Api(server, standIn).also { api = it }

    /** For files: [abort] leaves them alone, they notice themselves that the connection is gone. */
    internal fun quietApi(server: String) = Api(server, standIn)

    /**
     * Returns when both sides have the same data. It may be broken off at any point and started again.
     * With [check] the checksums are compared as well, and if they differ, all rows are compared one by one.
     *
     * First the rows of the account, because they tell which shared lists there are, and then those of each shared list. A list
     * that makes trouble does not keep the others from going on.
     */
    @Synchronized
    fun sync(check: Boolean = false) {
        var first = true
        while (true) {
            if (!exchange(null, check && first)) return
            storage.edit { openSpaces() }
            sharing.passOnLeaving()
            var trouble: ApiException? = null
            val synced = storage.db.shared.keys.filter { list ->
                try { sharing.sync(list, check && first) } catch (e: ApiException) {
                    if (e is ApiException.Offline || e is ApiException.Unauthorized) throw e
                    trouble = e
                    false
                }
            }
            val again = storage.edit {
                synced.forEach(::follow)
                joinLate()
                isWaiting(null) || synced.any(::isWaiting)
            }
            storage.save()
            if (!again) trouble?.let { throw it }
            if (!again) return
            first = false
        }
    }

    /** The same for the rows of the account, or those of the shared list [place]. False if they are not here any more. */
    internal fun exchange(place: String?, check: Boolean): Boolean {
        var checked = !check
        var refusals = 0
        while (true) {
            val start = storage.db
            val rows = start.store(place)
            if (!start.signedIn || rows == null) return false
            val keys = if (place != null) start.shared.getValue(place).keys else storage.keys ?: makeKey(start)
            val sent = start.outgoing(place)
            val asked = start.time()
            val reply = try {
                api(start.server).sync(place, keys, rows.cursor, sent, Who.Token(start.token), !checked && sent.isEmpty())
            } catch (e: ApiException.Unauthorized) {
                storage.edit { if (token == start.token) expire() }
                throw e
            } catch (e: ApiException.NeedsKey) {
                if (place != null) throw e
                if (++refusals > 3) throw ApiException.Server(409) // it says one thing and then another
                val known = api(start.server).key(start.token)
                if (known == keys.check) continue
                // The server was restored from a copy that is older than the key: the key stays.
                if (known == null && api(start.server).key(start.token, keys.check) == keys.check) continue
                if (storage.keys === keys) storage.keep(null)
                throw e
            }
            if (reply.more && reply.cursor == rows.cursor) throw ApiException.NotAsterleo() // this would never end
            var here = true
            val done = storage.edit {
                // Signed out in the meantime: the answer belongs to nobody.
                here = token == start.token && if (place == null) storage.keys === keys else shared[place]?.keys === keys
                if (!here) return@edit true
                merge(place, reply, sent, keys)
                setClock(reply.now, asked)
                // An edit in the meantime changes the sum, so only quiet moments count.
                if (reply.more || isWaiting(place)) return@edit false
                if (place == null) settle()
                if (isWaiting(place)) return@edit false
                val store = store(place)!!
                if (reply.digest != null) {
                    checked = true
                    store.forgetDeletions(keys, time())
                    if (reply.digest != store.digest(keys)) store.startOver()
                    touched = true
                }
                checked && store.cursor.isNotEmpty()
            }
            storage.save()
            if (done) return here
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
            main.startOver()
            touched = true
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
            main.startOver()
            touched = true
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
    private val synced = Channel<Unit>(Channel.CONFLATED)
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
                launch { files() }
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
            if (error == null) synced.trySend(Unit)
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

    /** Files are sent beside the changes: a large one does not hold them up. */
    private suspend fun files() {
        var pause = 500L
        var asked: Long? = null
        while (true) {
            synced.receive()
            if (storage.db.uploads.any { it.problem == NoRoom.FULL }) asked = null // the user may have deleted something
            while (true) try {
                val time = System.nanoTime() / 1_000_000_000
                if (storage.db.room == null || asked == null || time - asked > CHECK) {
                    inBackground {
                        syncer.files.askRoom()
                        syncer.files.tidy()
                    }
                    asked = time
                }
                inBackground { syncer.files.send(::nudge) }
                pause = 500
                break
            } catch (_: ApiException.Unauthorized) {
                break
            } catch (_: ApiException) {
                delay(pause)
                pause = min(30_000, pause * 2)
            }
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
                    val news = inBackground(line::close) { line.next() }
                    failures = 0
                    if (storage.db.isNews(news)) nudge()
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
