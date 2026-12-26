package io.github.lnikitin.asterleo

import android.net.ConnectivityManager
import android.net.Network
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.lnikitin.asterleo.core.Api
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Brought
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.ImportException
import io.github.lnikitin.asterleo.core.Keys
import io.github.lnikitin.asterleo.core.Live
import io.github.lnikitin.asterleo.core.MicrosoftToDo
import io.github.lnikitin.asterleo.core.Row
import io.github.lnikitin.asterleo.core.Sharing
import io.github.lnikitin.asterleo.core.SignIn
import io.github.lnikitin.asterleo.core.Storage
import io.github.lnikitin.asterleo.core.Syncer
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.TodoAccess
import io.github.lnikitin.asterleo.core.TodoData
import io.github.lnikitin.asterleo.core.at
import io.github.lnikitin.asterleo.core.string
import java.time.LocalDate
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext

/** Tests ask a stand-in for Microsoft. */
fun microsoft(request: Row) = MicrosoftToDo(
    TodoAccess(request["client"].string.orEmpty(), request["tenant"].string.orEmpty()),
    request["login"].string ?: MicrosoftToDo.LOGIN, request["graph"].string ?: MicrosoftToDo.GRAPH,
)

/** The import from Microsoft To Do: [done] of [all] lists are read. */
class Reading(val done: Int = 0, val all: Int = 0, val tasks: Int = 0)

/** The data on the screen. A change is visible at once, goes to the file right after that and to the server next. */
class Model(private val app: App) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val storage = Storage(app.filesDir, PhoneVault(app.filesDir))
    val syncer = Syncer(storage)
    private val live = Live(storage, syncer) {
        error = it
        refresh()
    }

    var db by mutableStateOf(storage.db); private set
    var today: LocalDate by mutableStateOf(LocalDate.now()); private set
    var keys by mutableStateOf(storage.keys); private set
    /** Why the last sync has not worked. */
    var error by mutableStateOf<ApiException?>(null); private set
    /** The last deleted task, while it can be brought back. */
    var deleted by mutableStateOf<TaskItem?>(null)

    private var running: Job? = null
    private var outside: Job? = null
    private var shown = storage.db // what reminders and widgets know
    private var network: ConnectivityManager.NetworkCallback? = null

    /** Shows what a sync or a widget has changed. */
    fun refresh() {
        db = storage.db
        keys = storage.keys
        today = LocalDate.now()
        updateOutside()
    }

    fun <T> edit(body: Database.() -> T): T {
        val result = storage.edit(body)
        db = storage.db
        scope.launch(Dispatchers.IO) { storage.save() }
        live.nudge()
        updateOutside()
        return result
    }

    /** Brings reminders and widgets up to date, once for several quick changes. */
    private fun updateOutside() {
        if (storage.db === shown) return
        outside?.cancel()
        outside = scope.launch {
            delay(250)
            shown = storage.db
            withContext(Dispatchers.Default) { bringOutsideUpToDate() }
        }
    }

    fun bringOutsideUpToDate() {
        Reminders.refresh(app, storage)
        Widgets.update(app, storage.db)
    }

    /** An edit from a widget or a notification, outside the main thread. The app may be closed right after it. */
    fun editInBackground(body: Database.() -> Unit) {
        storage.edit(body)
        storage.save()
        bringOutsideUpToDate()
        scope.launch { refresh() }
        SyncJob.now(app)
        live.nudge()
    }

    fun delete(task: TaskItem) {
        edit { delete(Table.TASKS, task.id) }
        deleted = task
    }

    /** The app is on the screen. */
    fun start() {
        refresh()
        running = scope.launch {
            launch { live.run() }
            launch {
                while (true) { // My Day starts fresh at midnight
                    delay(LocalDate.now().plusDays(1).at(0) - System.currentTimeMillis() + 500)
                    refresh()
                }
            }
        }
        val manager = app.getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            private var last: Network? = null
            override fun onAvailable(network: Network) {
                if (last != null && last != network) live.restart()
                last = network
                live.nudge()
            }
        }
        manager.registerDefaultNetworkCallback(callback)
        network = callback
    }

    /** A request that is on its way is finished in the background; the job sends the rest even if Android closes the app. */
    fun stop() {
        running?.cancel()
        network?.let { app.getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        network = null
        scope.launch(Dispatchers.IO) {
            storage.save()
            bringOutsideUpToDate()
        }
        if (db.signedIn && db.pending > 0) SyncJob.now(app)
    }

    /** Pulling down a list. */
    suspend fun sync() = withContext(Dispatchers.IO) {
        val result = runCatching { syncer.sync() }.exceptionOrNull() as? ApiException
        withContext(Dispatchers.Main) {
            error = result
            refresh()
        }
    }

    /** Something with shared lists. It is finished even if the user leaves the screen. */
    suspend fun <T> sharing(body: Sharing.() -> T): T = scope.async {
        try { withContext(Dispatchers.IO) { syncer.sharing.body() } } finally { refresh() }
    }.await()

    /** How the user was called in the last shared list, or something to begin with */
    val ownName: String
        get() {
            db.settings["own_name"].string?.let { return it }
            val (name, host) = db.username.split("@", limit = 2).let { it[0] to it.getOrNull(1) }
            return db.ownName.ifEmpty { if (host == "privaterelay.appleid.com") "" else name.split('.', '_').joinToString(" ") { part -> part.replaceFirstChar { it.uppercase() } } }
        }

    // Account

    suspend fun signIn(s: SignIn) {
        withContext(Dispatchers.IO) { storage.signIn(s) }
        edit { set("reminded", System.currentTimeMillis()) }
        sync()
        live.nudge() // from now on it listens to the server
    }

    /** Returns false if it is the code of another account. */
    suspend fun unlock(keys: Keys): Boolean {
        val known = withContext(Dispatchers.IO) { syncer.unlock(keys) }
        if (known) {
            sync()
            live.nudge()
        }
        return known
    }

    /** The recovery code is lost: a new key and an empty account. */
    suspend fun replaceKey() {
        withContext(Dispatchers.IO) { syncer.replaceKey() }
        sync()
        live.nudge()
    }

    private suspend fun forget() {
        withContext(Dispatchers.IO) { storage.signOut() }
        edit { }
        error = null
        refresh()
    }

    suspend fun signOut() {
        val (server, token) = db.server to db.token
        forget()
        if (token.isNotEmpty()) withContext(Dispatchers.IO) { runCatching { Api(server).signOut(token) } }
    }

    suspend fun signOutEverywhere() {
        withContext(Dispatchers.IO) { Api(db.server).signOut(db.token, everywhere = true) }
        forget()
    }

    suspend fun deleteAccount() {
        withContext(Dispatchers.IO) { Api(db.server).deleteAccount(db.token) }
        forget()
    }

    // Import from Microsoft To Do. It goes on when the user leaves the screen.

    var reading by mutableStateOf<Reading?>(null); private set
    /** What Microsoft had and what has become of it. */
    var brought by mutableStateOf<Pair<TodoData, Brought>?>(null)
    var importError by mutableStateOf<ImportException?>(null)
    private var importing: Job? = null

    /** @param request what was saved before the user went to Microsoft */
    fun import(request: Row, code: String) {
        if (importing?.isActive == true) return
        importError = null
        reading = Reading()
        importing = scope.launch {
            val job = coroutineContext.job
            try {
                val microsoft = microsoft(request)
                val lists = runInterruptible(Dispatchers.IO) {
                    microsoft.read(microsoft.token(code, request["verifier"].string.orEmpty())) { done, all, tasks -> if (job.isActive) reading = Reading(done, all, tasks) }
                }
                sync() // another device may have imported or changed something
                val home = db.defaultList?.id ?: return@launch
                val data = withContext(Dispatchers.Default) { MicrosoftToDo.convert(lists, home) }
                brought = data to edit { bring(data.rows) }
            } catch (e: ImportException) {
                if (job.isActive) importError = e
            } finally {
                if (importing === job) reading = null
            }
        }
    }

    fun stopImport() {
        importing?.cancel()
        reading = null
    }

    fun bringBack() {
        val (data, before) = brought ?: return
        val now = edit { bring(data.rows, restore = true) }
        brought = data to Brought(before.added + now.added, before.changed, before.same, 0)
    }

    fun rename(table: Table, id: String, name: String) {
        name.trim().take(200).takeIf { it.isNotEmpty() }?.let { edit { edit(table, id, "name" to it) } }
    }
}
