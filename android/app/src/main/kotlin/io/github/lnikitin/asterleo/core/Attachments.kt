package io.github.lnikitin.asterleo.core

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.security.GeneralSecurityException
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.concurrent.thread

/*
 * Files of tasks: how they are sealed and named, which of them a row has, and how they get to the server and back.
 * server/tools/asterleo.py explains the fields, rust/server/src/files.rs the requests.
 *
 * A file that the user adds is copied to the folder `files` next to the data file, so it can be sent later and opened at any time.
 * The field of the task is written when all of it has arrived: whoever sees the name can also get the file.
 */

/** The fields of a task with its files */
internal const val FILE = "file/"

/** Bytes in one part */
private const val PART = 1 shl 20

/** The server sees the length of a file rounded up to this. */
private const val GRAIN = 1 shl 14

/** Files of one task */
private const val MANY = 100

/** Parts that are on their way at the same time */
private const val AT_ONCE = 3

/** What this device keeps to open it again */
private const val KEPT = 300L shl 20

private val fileId = Regex("[0-9a-f]{32}")
private val fileKey = Regex("[A-Za-z0-9_-]{43}")

/** @property name every system can store it, and it does not pretend to be of another kind */
data class Attachment(val id: String, val name: String, val size: Long, internal val key: String, val at: Long) {
    /** How much room it takes on the server */
    internal val length get() = maxOf((size + GRAIN - 1) / GRAIN, 1) * GRAIN
    internal val parts get() = ((length + PART - 1) / PART).toInt()

    internal fun row() = row("name" to name, "size" to size, "key" to key, "at" to at)

    private fun cipher(mode: Int, n: Int, nonce: ByteArray): Cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
        init(mode, SecretKeySpec(Base64.getUrlDecoder().decode(key), "AES"), GCMParameterSpec(128, nonce))
        updateAAD("asterleo/file/1/$id/$n/$length".toByteArray())
    }

    /** Part [n], of which [text] is the content. Nobody can put it in another place or into another file, or cut the file off. */
    internal fun seal(n: Int, text: ByteArray, nonce: ByteArray = Keys.bytes(12)): ByteArray =
        byteArrayOf(1) + nonce + cipher(Cipher.ENCRYPT_MODE, n, nonce).doFinal(text.copyOf(minOf(length - n.toLong() * PART, PART.toLong()).toInt()))

    /** Null if this is not part [n] of the file. */
    internal fun open(n: Int, sealed: ByteArray): ByteArray? = try {
        if (sealed.size < 29 || sealed[0] != 1.toByte()) null
        else cipher(Cipher.DECRYPT_MODE, n, sealed.copyOfRange(1, 13)).doFinal(sealed, 13, sealed.size - 13).let { it.copyOf((size - n.toLong() * PART).coerceIn(0, it.size.toLong()).toInt()) }
    } catch (_: GeneralSecurityException) { null }

    internal companion object {
        /** Members of a shared list may write what they like, so only what can be a file counts. */
        fun parse(id: String, v: Row): Attachment? {
            val name = v["name"].string ?: return null
            val size = v["size"].long?.takeIf { it in 0 until (1L shl 40) } ?: return null
            val key = v["key"].string?.takeIf(fileKey::matches) ?: return null
            return if (fileId.matches(id)) Attachment(id, fileName(name), size, key, v["at"].long ?: 0) else null
        }
    }
}

/** A name that every system can store and that does not pretend to be of another kind. */
fun fileName(given: String): String {
    val hidden = { c: Char -> c < ' ' || c in '\u007f'..'\u009f' || c in '\u200b'..'\u200f' || c in '\u2028'..'\u202e' || c == '\u2060' || c in '\u2066'..'\u2069' || c == '\ufeff' }
    val name = given.filterNot(hidden).map { if (it in "/\\:*?\"<>|") '_' else it }.joinToString("").trim(' ', '.')
    val dot = name.lastIndexOf('.').takeIf { it >= 0 && name.codePointCount(it + 1, name.length) <= 16 } ?: name.length
    var base = name.substring(0, dot)
    while (base.toByteArray().size > 180) base = base.substring(0, base.offsetByCodePoints(base.length, -1)) // systems count bytes
    val short = base.trimEnd(' ', '.') + name.substring(dot)
    return when {
        short.isEmpty() -> "file"
        Regex("(?i)con|prn|aux|nul|com[1-9]|lpt[1-9]").matches(short.substringBefore('.')) -> "_$short"
        else -> short
    }
}

/** What people read: "1.2" and true for MB, or false for KB */
fun sizeText(size: Long): Pair<String, Boolean> {
    if (size <= 999 * 1024) return "${maxOf((size + 1023) / 1024, 1)}" to false
    val tenths = (size * 10 + (1 shl 19)) shr 20
    return (if (tenths < 100) "${tenths / 10}.${tenths % 10}" else "${(size + (1 shl 19)) shr 20}") to true
}

internal val Row.files: List<Attachment>
    get() = entries.mapNotNull { (f, v) -> if (f.startsWith(FILE)) v.obj?.let { Attachment.parse(f.removePrefix(FILE), it) } else null }.sortedWith(compareBy({ it.at }, { it.id })).take(MANY)

/** What the server is told: the files that this row needs. */
internal val Row.needed get() = if (deleted) emptyList() else files.map { it.id }

/** Why a file is not sent */
enum class NoRoom {
    /** It is larger than the server allows. */
    LARGE,
    /** The files of the task are. */
    TASK,
    /** The user has no room for more files. */
    FULL,
    /** It cannot be read, or there is no space left on the device. */
    UNREADABLE
}

/** A file that is not on the server yet */
data class Upload(val task: String, val file: Attachment, val problem: NoRoom? = null, internal val state: State = State.WAITING) {
    enum class State {
        WAITING,
        /** The task has the file, and the server hears of it with the next sync. */
        SENT,
        /** The server has to hear of it. */
        CANCELLED
    }

    internal fun row() = file.row() + row("id" to file.id, "task" to task, "state" to state.name, "problem" to problem?.name)

    internal companion object {
        fun parse(v: Row): Upload? = Attachment.parse(v["id"].string.orEmpty(), v)?.let { file ->
            Upload(v["task"].string.orEmpty(), file, NoRoom.entries.find { it.name == v["problem"].string }, State.entries.find { it.name == v["state"].string } ?: State.WAITING)
        }
    }
}

/** What the server allows, and what is taken, in bytes. [file]: one file, [task]: all files of one task */
data class Room(val used: Long, val limit: Long, val file: Long, val task: Long) {
    internal fun row() = row("used" to used, "limit" to limit, "file" to file, "task" to task)

    internal companion object {
        fun parse(v: Row): Room = listOf("used", "limit", "file", "task").map { maxOf(v[it].long ?: 0, 0) }.let { (a, b, c, d) -> Room(a, b, c, d) }
    }
}

/** Sends and gets the files. All calls block. */
class Attachments internal constructor(private val syncer: Syncer, private val storage: Storage) {
    private val folder = File(storage.directory, "files")
    private val current = ConcurrentHashMap<String, Float>()

    /** How much of a file has been sent or fetched, by its id, from 0 to 1 */
    val progress: Map<String, Float> get() = current.toMap()

    /** Something about the progress has changed. */
    @Volatile
    var moved: () -> Unit = {}

    private fun show(id: String, part: Float?) {
        if (part == null) current.remove(id) else current[id] = part
        moved()
    }

    /** Where a file is on this device, if it is */
    fun local(f: Attachment): File? = File(File(folder, f.id), f.name).takeIf { it.isFile && it.length() == f.size }

    /** The user may have deleted files in the meantime, here or on another device: only the server knows how much room there is now. */
    private fun check(task: String, size: Long): NoRoom? {
        val known = storage.db.checkFile(task, size)
        if (known != NoRoom.FULL) return known
        try { askRoom() } catch (_: ApiException) {}
        return storage.db.checkFile(task, size)
    }

    /** Adds a file to a task. It is sent by [send]. Returns why that is not possible. [size] may be unknown: -1 */
    fun add(task: String, name: String, size: Long, content: () -> InputStream?): NoRoom? =
        add(task, name, size, Keys.bytes(16).hex() to Base64.getUrlEncoder().withoutPadding().encodeToString(Keys.bytes(32)), content)

    private fun add(task: String, name: String, size: Long, own: Pair<String, String>, content: () -> InputStream?): NoRoom? {
        check(task, maxOf(size, 0))?.let { return it }
        val partial = File(folder, "${Identifiers.random()}.tmp")
        try {
            folder.mkdirs()
            val limit = storage.db.room?.file ?: Long.MAX_VALUE
            val length = (content() ?: return NoRoom.UNREADABLE).use { from ->
                partial.outputStream().use { to ->
                    val buffer = ByteArray(1 shl 16)
                    var all = 0L
                    while (true) {
                        val n = from.read(buffer)
                        if (n < 0) break
                        all += n
                        if (all > limit) return NoRoom.LARGE
                        to.write(buffer, 0, n)
                    }
                    to.fd.sync()
                    all
                }
            }
            check(task, length)?.let { return it }
            val file = Attachment(own.first, fileName(name), length, own.second, 0)
            keep(partial, file)
            storage.edit { addUpload(task, file) }
            storage.save()
            return null
        } catch (_: IOException) {
            return NoRoom.UNREADABLE
        } catch (_: SecurityException) { // the other app does not let us read it any more
            return NoRoom.UNREADABLE
        } finally {
            partial.delete()
        }
    }

    /**
     * Brings the files of the tasks in [data], which are here already. They are sent like any other file. Returns how many have come and the
     * tasks whose files have not all come. [progress] is asked before each file: it gets the number of tasks and returns false if the user
     * does not want to go on.
     */
    fun bring(microsoft: MicrosoftToDo, token: String, data: TodoData, progress: (Int, Int) -> Boolean): Pair<Int, TodoData> {
        try { askRoom() } catch (_: ApiException) {}
        val keys = storage.keys
        if (keys == null || !storage.db.allowsFiles) return 0 to data
        val left = ArrayList<String>()
        var added = 0
        var goesOn = true
        val partial = File(folder.apply { mkdirs() }, "${Identifiers.random()}.tmp")
        for ((i, entry) in data.files.entries.withIndex()) {
            val (task, place) = entry
            val db = storage.db
            if (db.main.live(Table.TASKS, task) == null) {
                // A deleted one has no files if the user brings it back. What happens to a task in a shared list is up to its members.
                if (db.task(task) == null && db.main.entity(Table.TASKS, task)?.row?.files?.isEmpty() == true) left += task
                continue
            }
            fun next() = progress(i, data.files.size)
            var all = goesOn && next()
            if (all) try {
                for (f in microsoft.files(token, place)) {
                    val own = keys.file(f.id)
                    if (storage.db.knowsFile(task, own.first)) continue // here already, or the user has removed it here
                    val came = next() && check(task, f.size) == null && add(task, f.name, f.size, own) {
                        microsoft.content(token, place, f.id, partial)
                        partial.inputStream()
                    } == null
                    if (came) added++ else all = false
                }
            } catch (e: ImportException) {
                goesOn = e !is ImportException.Offline
                all = false
            } finally {
                partial.delete()
            }
            if (!all) left += task
        }
        return added to data.leaving(left)
    }

    private fun keep(partial: File, f: Attachment): File {
        val place = File(File(folder, f.id).apply { mkdirs() }, f.name)
        if (!partial.renameTo(place)) throw IOException("${f.id} has no place")
        return place
    }

    /**
     * Sends what is waiting, one file after the other. An upload that has been broken off goes on where it was. [arrived] is called when
     * there is something for the next sync.
     */
    @Synchronized
    fun send(arrived: () -> Unit = {}) {
        var changed = false
        while (true) {
            val db = storage.db
            val u = db.nextUpload() ?: break
            if (!db.signedIn) return
            val id = u.file.id
            val api = syncer.quietApi(db.server)
            fun needed() = storage.db.task(u.task)?.files.orEmpty().any { it.id == id }
            if (u.state == Upload.State.WAITING && db.task(u.task) != null) {
                val problem = try {
                    if (sendFile(api, db.token, u.file)) {
                        storage.edit { arrived(id) }
                        arrived()
                    }
                    null
                } catch (_: ApiException.LimitReached) {
                    NoRoom.LARGE
                } catch (e: ApiException.Server) {
                    if (e.status == 507) NoRoom.FULL else throw e
                } catch (_: ApiException.Damaged) {
                    NoRoom.UNREADABLE
                } finally {
                    show(id, null)
                }
                if (problem != null) storage.edit { setUpload(id) { it.copy(problem = problem) } }
            } else {
                // Cancelled, or somebody has deleted the task in the meantime.
                if (u.state != Upload.State.SENT || !needed()) try {
                    api.call("files/$id/delete", emptyMap(), Who.Token(db.token))
                } catch (_: ApiException.Server) {}
                storage.edit { dropUpload(id) }
                if (!needed()) File(folder, id).deleteRecursively()
            }
            storage.save()
            changed = true
        }
        if (changed) askRoom()
    }

    /** False if the user has cancelled it. */
    private fun sendFile(api: Api, token: String, f: Attachment): Boolean {
        val source = local(f) ?: throw ApiException.Damaged()
        val have = api.call("files/${f.id}", row("size" to f.length), Who.Token(token))["have"].string?.takeIf { it.length == f.parts } ?: throw ApiException.NotAsterleo()
        fun waits() = storage.db.uploads.any { it.file.id == f.id && it.state == Upload.State.WAITING }
        eachPart(f, have.indices.filter { have[it] != '1' }) { n ->
            if (!waits()) return@eachPart
            val from = n.toLong() * PART
            val text = ByteArray((f.size - from).coerceIn(0, PART.toLong()).toInt())
            try {
                RandomAccessFile(source, "r").use {
                    it.seek(from)
                    it.readFully(text)
                }
            } catch (_: IOException) {
                throw ApiException.Damaged()
            }
            api.part(f.id, n, token, f.seal(n, text))
        }
        return waits()
    }

    /** Runs [body] for each of the parts, a few of them at once, until one fails for good. */
    private fun eachPart(f: Attachment, parts: List<Int>, body: (Int) -> Unit) {
        val waiting = ConcurrentLinkedQueue(parts)
        val done = AtomicInteger(f.parts - parts.size)
        val failure = AtomicReference<Throwable?>()
        show(f.id, done.get().toFloat() / f.parts)
        val work = {
            while (failure.get() == null) {
                val n = waiting.poll() ?: break
                var pause = 1000L
                while (true) try {
                    body(n)
                    show(f.id, done.incrementAndGet().toFloat() / f.parts)
                    break
                } catch (e: Exception) {
                    if (e !is ApiException.Offline && e !is ApiException.TooManyRequests || pause > 4000 || failure.get() != null) {
                        failure.compareAndSet(null, e)
                        break
                    }
                    Thread.sleep(pause)
                    pause *= 2
                }
            }
        }
        val others = List(minOf(AT_ONCE, parts.size) - 1) { thread(name = "files") { work() } }
        work()
        others.forEach { it.join() }
        failure.get()?.let { throw it }
    }

    /** Gets a file from the server if it is not here yet. */
    fun fetch(f: Attachment): File {
        local(f)?.let { return it }
        val db = storage.db
        if (!db.signedIn) throw ApiException.Unauthorized()
        val api = syncer.quietApi(db.server)
        val partial = File(folder, "${Identifiers.random()}.tmp")
        try {
            folder.mkdirs()
            RandomAccessFile(partial, "rw").use { out ->
                out.setLength(f.size)
                eachPart(f, List(f.parts) { it }) { n ->
                    val part = api.part(f.id, n, db.token)
                    val text = f.open(n, part) ?: throw if (part.firstOrNull().let { it != null && it != 1.toByte() }) ApiException.OldApp() else ApiException.Damaged()
                    synchronized(out) {
                        out.seek(n.toLong() * PART)
                        out.write(text)
                    }
                }
            }
            return keep(partial, f)
        } catch (_: IOException) {
            throw ApiException.DiskFull()
        } finally {
            partial.delete()
            show(f.id, null)
        }
    }

    /** Asks the server how much room there is. */
    fun askRoom() {
        val db = storage.db
        if (!db.signedIn) return
        val room = try {
            Room.parse(syncer.quietApi(db.server).call("files", who = Who.Token(db.token)))
        } catch (e: ApiException.Server) {
            if (e.status == 404) Room(0, 0, 0, 0) else throw e // an older server
        }
        if (storage.db.room != room) storage.edit { if (token == db.token) changeRoom(room) }
    }

    /** Deletes the copies of files that no task has any more, and the oldest ones if they take up much space. */
    fun tidy() {
        val db = storage.db
        val waiting = db.uploads.map { it.file.id }.toSet()
        val known = db.tasks.flatMap { it.files }.map { it.id }.toSet()
        var size = 0L
        for (f in folder.listFiles().orEmpty().sortedByDescending { it.lastModified() }) when {
            f.isFile -> if (System.currentTimeMillis() - f.lastModified() > 24 * 3600_000) f.delete() // the app was stopped in the middle
            f.name in waiting -> Unit
            f.name !in known -> f.deleteRecursively()
            else -> {
                size += f.listFiles().orEmpty().sumOf { it.length() }
                if (size > KEPT) f.deleteRecursively()
            }
        }
    }
}
