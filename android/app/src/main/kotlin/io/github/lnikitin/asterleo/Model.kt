package io.github.lnikitin.asterleo

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import io.github.lnikitin.asterleo.core.Api
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.Attachment
import io.github.lnikitin.asterleo.core.Brought
import io.github.lnikitin.asterleo.core.Choice
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.ImportException
import io.github.lnikitin.asterleo.core.Keys
import io.github.lnikitin.asterleo.core.Live
import io.github.lnikitin.asterleo.core.MicrosoftToDo
import io.github.lnikitin.asterleo.core.Row
import io.github.lnikitin.asterleo.core.Service
import io.github.lnikitin.asterleo.core.Sharing
import io.github.lnikitin.asterleo.core.SignIn
import io.github.lnikitin.asterleo.core.Storage
import io.github.lnikitin.asterleo.core.Syncer
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.TodoAccess
import io.github.lnikitin.asterleo.core.TodoData
import io.github.lnikitin.asterleo.core.at
import io.github.lnikitin.asterleo.core.chosen
import io.github.lnikitin.asterleo.core.string
import java.io.File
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

/** The import from Microsoft To Do: [done] of [all] lists are read, or, with [files], the files of so many tasks are here. */
class Reading(val done: Int = 0, val all: Int = 0, val tasks: Int = 0, val files: Boolean = false)

/** The data on the screen. A change is visible at once, goes to the file right after that and to the server next. */
class Model(private val app: App) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val storage = Storage(app.filesDir, PhoneVault(app.filesDir))
    val service = Service.read(BuildConfig.SERVICE)
    val syncer = Syncer(storage, BuildConfig.SERVER, service)
    private val live = Live(storage, syncer) {
        error = it
        refresh()
    }

    var db by mutableStateOf(storage.db); private set
    var today: LocalDate by mutableStateOf(LocalDate.now()); private set
    var keys by mutableStateOf(storage.keys); private set
    /** Why the last sync has not worked. */
    var error by mutableStateOf<ApiException?>(null); private set
    /** The last deleted tasks, while they can be brought back */
    var deleted by mutableStateOf<List<TaskItem>>(emptyList())
    /** The tasks that will be deleted if the user says yes, and what happens then */
    var leaving by mutableStateOf<Pair<List<TaskItem>, () -> Unit>?>(null)

    /** Something that the user should know */
    var said by mutableStateOf<String?>(null)
    /** How much of the files has been sent or fetched, by their ids */
    var progress by mutableStateOf<Map<String, Float>>(emptyMap()); private set

    init {
        if (service.moved.isNotEmpty() && syncer.follow(service.moved)) db = storage.db // this version may know of a move that the previous one did not
        syncer.files.moved = { scope.launch { progress = syncer.files.progress } }
        // Whoever looks at the app sees there what the others have done.
        syncer.heard = { if (!isOnScreen) News.show(app, storage.db, it) }
    }

    @Volatile
    private var isOnScreen = false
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

    // Files of tasks

    /** Files that other apps have offered. They are copied first, which may take a moment. [name] is for one that has none of its own. */
    fun addFiles(task: String, files: List<Uri>, name: String? = null) {
        scope.launch {
            val problems = LinkedHashSet<String>()
            for (uri in files) {
                val problem = withContext(Dispatchers.IO) {
                    val (own, size) = describe(uri)
                    val problem = syncer.files.add(task, name ?: own, size) { runCatching { app.contentResolver.openInputStream(uri) }.getOrNull() }
                    if (uri.scheme == "file") uri.path?.let { File(it).delete() } // a new photo, and now the task has it
                    problem?.text(name ?: own, storage.db.room)
                }
                if (problem != null) problems += problem
                refresh()
                live.nudge()
            }
            if (problems.isNotEmpty()) say(problems.joinToString(" "))
        }
    }

    fun nameOf(file: Uri) = describe(file).first

    /** Its name and size; the size is -1 if nobody knows it. */
    private fun describe(uri: Uri): Pair<String, Long> {
        val known = runCatching {
            app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) to (if (it.isNull(1)) -1 else it.getLong(1)) else null
            }
        }.getOrNull()
        return (known?.first ?: uri.lastPathSegment?.substringAfterLast('/') ?: "file") to (known?.second ?: -1)
    }

    /** Fetches the file if it is not here and shows it in another app. */
    fun openFile(context: Context, file: Attachment) {
        if (file.id in progress) return
        scope.launch {
            try {
                val here = withContext(Dispatchers.IO) { syncer.files.fetch(file) }
                val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", here)
                val kind = MimeTypeMap.getSingleton().getMimeTypeFromExtension(here.extension.lowercase()) ?: "application/octet-stream"
                val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, kind).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                try {
                    context.startActivity(view)
                } catch (_: ActivityNotFoundException) {
                    // No app shows such files, but there are some that can keep them or send them on.
                    val send = Intent(Intent.ACTION_SEND).setType(kind).putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    context.startActivity(Intent.createChooser(send, file.name))
                }
            } catch (e: ApiException) { say(e.fileText) }
        }
    }

    fun askRoom() {
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { syncer.files.askRoom() } }
            refresh()
        }
    }

    private fun say(text: String) {
        deleted = emptyList()
        said = text
    }

    /** Deletes the tasks, if the user wants so after a question. [after] is called when they go. */
    fun delete(tasks: List<TaskItem>, after: () -> Unit = {}) {
        if (tasks.isEmpty()) return
        if (db.chosen(Choice.ASK_BEFORE_DELETING)) {
            leaving = tasks to after
            return
        }
        after()
        edit { for (t in tasks) delete(Table.TASKS, t.id) }
        said = null
        deleted = tasks
    }

    /** From now on the server wakes this phone up if the user wants to hear of shared lists, and not any more if not. */
    fun listenForOthers() { scope.launch(Dispatchers.IO) { Push.refresh(app, this@Model) } }

    fun tellActivity(on: Boolean) {
        edit { set(News.OFF, if (on) null else true) }
        listenForOthers()
    }

    /** The app is on the screen. */
    fun start() {
        isOnScreen = true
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
        isOnScreen = false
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

    /**
     * Goes on to the end even if the screen that has begun it is gone meanwhile. A sign-in sees to that itself: as soon as the
     * account is open, another screen comes, and what is left to do would never be done.
     */
    private suspend fun <T> toTheEnd(body: suspend () -> T): T = scope.async { body() }.await()

    /** Something with shared lists */
    suspend fun <T> sharing(body: Sharing.() -> T): T = toTheEnd {
        try { withContext(Dispatchers.IO) { syncer.sharing.body() } } finally {
            refresh()
            listenForOthers()
        }
    }

    /** How the user was called in the last shared list, or something to begin with */
    val ownName: String
        get() {
            db.settings["own_name"].string?.let { return it }
            val (name, host) = db.username.split("@", limit = 2).let { it[0] to it.getOrNull(1) }
            return db.ownName.ifEmpty { if (host == "privaterelay.appleid.com") "" else name.split('.', '_').joinToString(" ") { part -> part.replaceFirstChar { it.uppercase() } } }
        }

    // Account

    suspend fun signIn(s: SignIn) = toTheEnd {
        withContext(Dispatchers.IO) { storage.signIn(s) }
        edit { set("reminded", System.currentTimeMillis()) }
        sync()
        live.nudge() // from now on it listens to the server
    }

    /** Opens the page with the new version. Android only takes it from where this one has come from. */
    fun update(context: Context) {
        val installer = runCatching {
            if (Build.VERSION.SDK_INT >= 30) app.packageManager.getInstallSourceInfo(app.packageName).installingPackageName
            else @Suppress("DEPRECATION") app.packageManager.getInstallerPackageName(app.packageName)
        }.getOrNull()
        val page = if (installer == "com.android.vending") service.store else service.files
        if (runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(page))) }.isFailure) say(tr("Could not open the browser"))
    }

    /** The user's own server has another address now, and the user knows about it. */
    suspend fun moveTo(server: String) = toTheEnd {
        withContext(Dispatchers.IO) { syncer.moveTo(server) }
        error = null
        sync()
        live.restart()
    }

    /** Returns false if it is the code of another account. */
    suspend fun unlock(keys: Keys): Boolean = toTheEnd {
        val known = withContext(Dispatchers.IO) { syncer.unlock(keys) }
        if (known) {
            sync()
            live.nudge()
        }
        known
    }

    /** The recovery code is lost: a new key and an empty account. */
    suspend fun replaceKey() = toTheEnd {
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

    suspend fun signOut() = toTheEnd {
        val (server, token) = db.server to db.token
        forget()
        if (token.isNotEmpty()) withContext(Dispatchers.IO) { runCatching { Api(server).signOut(token) } }
        Unit
    }

    suspend fun signOutEverywhere() = toTheEnd {
        withContext(Dispatchers.IO) { Api(db.server).signOut(db.token, everywhere = true) }
        forget()
    }

    suspend fun deleteAccount() = toTheEnd {
        withContext(Dispatchers.IO) { Api(db.server).deleteAccount(db.token) }
        forget()
    }

    // Import from Microsoft To Do. It goes on when the user leaves the screen.

    var reading by mutableStateOf<Reading?>(null); private set
    /** What Microsoft had and what has become of it. */
    var brought by mutableStateOf<Pair<TodoData, Brought>?>(null)
    var importError by mutableStateOf<ImportException?>(null)
    private var importing: Job? = null
    /** False when the user does not want to wait for the files */
    var filesGoOn by mutableStateOf(true); private set

    /** @param request what was saved before the user went to Microsoft */
    fun import(request: Row, code: String) {
        if (importing?.isActive == true) return
        importError = null
        reading = Reading()
        filesGoOn = true
        importing = scope.launch {
            val job = coroutineContext.job
            try {
                val microsoft = microsoft(request)
                var token = ""
                val lists = runInterruptible(Dispatchers.IO) {
                    token = microsoft.token(code, request["verifier"].string.orEmpty())
                    microsoft.read(token) { done, all, tasks -> if (job.isActive) reading = Reading(done, all, tasks) }
                }
                sync() // another device may have imported or changed something
                val home = db.defaultList?.id ?: return@launch
                val data = withContext(Dispatchers.Default) { MicrosoftToDo.convert(lists, home) }
                val result = edit { bring(data.rows) }
                if (!data.hasFiles) { brought = data to result; return@launch }
                val (files, left) = withContext(Dispatchers.IO) {
                    syncer.files.bring(microsoft, token, data) { done, all ->
                        scope.launch {
                            if (!job.isActive) return@launch
                            reading = Reading(done, all, files = true)
                            refresh()
                            live.nudge()
                        }
                        filesGoOn
                    }
                }
                refresh()
                live.nudge()
                brought = left to result.copy(files = files)
            } catch (e: ImportException) {
                if (job.isActive) importError = e
            } finally {
                if (importing === job) reading = null
            }
        }
    }

    /** The tasks are here already. The file that is on its way still comes. */
    fun skipFiles() { filesGoOn = false }

    fun stopImport() {
        importing?.cancel()
        reading = null
    }

    fun bringBack() {
        val (data, before) = brought ?: return
        val now = edit { bring(data.rows, restore = true) }
        brought = data to before.copy(added = before.added + now.added, deleted = 0)
    }

    fun rename(table: Table, id: String, name: String) {
        name.trim().take(200).takeIf { it.isNotEmpty() }?.let { edit { edit(table, id, "name" to it) } }
    }
}
