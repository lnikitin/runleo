package io.github.lnikitin.asterleo.core

import java.net.URI
import java.nio.file.Files
import java.time.LocalDate
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.random.Random
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test

class MemoryVault : Vault {
    private var secret: ByteArray? = null
    override fun load() = secret
    override fun save(secret: ByteArray?) { this.secret = secret }
}

/** Runs against server/tests/chaos.py when ASTERLEO_TEST_SERVER is set. */
class ServerTest {
    private val server = System.getenv("ASTERLEO_TEST_SERVER").orEmpty()

    private fun chaos(query: String) { URI("$server/chaos?$query").toURL().readText() }

    @Before
    fun reachable() {
        assumeTrue(server.isNotEmpty())
        chaos("rate=0")
    }

    /** A phone. Its clock may be wrong, and its app may be closed at any moment. */
    inner class Device(private val skew: Long = 0) {
        val vault = MemoryVault()
        private val folder = Files.createTempDirectory("device").toFile()
        lateinit var storage: Storage
        lateinit var syncer: Syncer
        val db get() = storage.db
        private val threads = ArrayList<Thread>()

        fun syncInBackground(check: Boolean) { threads += thread { runCatching { syncer.sync(check) } } }

        init {
            start()
            storage.signIn(Api(server).login("test", "test-password", "kotlin"))
            try {
                syncer.sync()
                code = storage.keys!!.recoveryCode // the first device has made the key
            } catch (_: ApiException.NeedsKey) {
                assertTrue(syncer.unlock(Keys.read(code)!!))
                syncer.sync()
            }
        }

        /** Opens the app. Nothing of the old process may live on. */
        fun start() {
            while (threads.any { it.isAlive }) { syncer.abort(); Thread.sleep(1) }
            threads.clear()
            storage = Storage(folder, vault) { System.currentTimeMillis() + skew }
            syncer = Syncer(storage)
        }

        fun <T> edit(body: Database.() -> T): T = storage.edit(body).also { storage.save() }
    }

    @Test
    fun errors() {
        fun expect(type: Class<out ApiException>, body: () -> Unit) = assertEquals(type, runCatching(body).exceptionOrNull()?.javaClass)
        val api = Api(server)
        expect(ApiException.WrongPassword::class.java) { api.login("test", "no", "") }
        expect(ApiException.SignInFailed::class.java) { api.exchange("x", "y", "") }
        expect(ApiException.Offline::class.java) { Api("http://127.0.0.1:1").authOptions() }
        expect(ApiException.NotAsterleo::class.java) { Api("ftp://localhost").authOptions() }
        assertFalse(api.authOptions().terms)
        val a = Device()
        a.edit { signedIn(server, username, "expired") }
        expect(ApiException.Unauthorized::class.java) { a.syncer.sync() }
        assertTrue(a.db.hasAccount && !a.db.signedIn) // the data stays, the app asks to sign in again
    }

    @Test
    fun lostCode() {
        val a = Device()
        val task = a.edit { addTask("Паспорт")!! }
        a.syncer.sync()
        val b = Device()
        assertEquals("Паспорт", b.db.task(task)?.title)
        assertFalse(b.syncer.unlock(Keys.new()))
        // The user starts over on one device; the other one needs the new code and keeps its tasks.
        val offline = a.edit { addTask("Без сети")!! }
        b.syncer.replaceKey()
        b.syncer.sync()
        assertEquals(false, b.db.settings[Syncer.CODE_SAVED].bool)
        assertTrue(runCatching { a.syncer.sync() }.exceptionOrNull() is ApiException.NeedsKey && a.storage.keys == null)
        assertTrue(runCatching { a.syncer.sync() }.exceptionOrNull() is ApiException.NeedsKey)
        code = b.storage.keys!!.recoveryCode
        assertTrue(a.syncer.unlock(Keys.read(code)!!))
        for (d in listOf(a, b)) d.syncer.sync(check = true)
        assertEquals("Без сети", b.db.task(offline)?.title)
        assertEquals(a.db.tasks.map { it.row }, b.db.tasks.map { it.row })
        // Nothing of this is on the server.
        a.edit { tasks.forEach { delete(Table.TASKS, it.id) } }
        a.syncer.sync()
    }

    private companion object { var code = "" }

    @Test
    fun repeatingTaskFinishedOnTwoDevices() {
        val a = Device()
        val b = Device()
        val id = a.edit {
            val list = addList("Поездка")
            setTheme(ViewRef.Of(list), "ocean")
            setTheme(ViewRef.MyDay, "space")
            addTask("Билеты", list, due = LocalDate.of(2026, 12, 31), recurrence = Recurrence(Frequency.YEARLY))!!.also { addStep("Паспорт", it) }
        }
        a.syncer.sync()
        b.syncer.sync()
        assertEquals(31, b.db.task(id)?.recurrence?.day)
        assertEquals(listOf("Паспорт"), b.db.steps(id).map { it.title })
        assertEquals("space", b.db.theme(ViewRef.MyDay))
        val before = b.db.tasks.size
        for (d in listOf(a, b)) d.edit { setDone(id, true) }
        for (d in listOf(a, b, a)) d.syncer.sync()
        assertEquals(before + 1, a.db.tasks.size)
        assertEquals(a.db.tasks.toSet(), b.db.tasks.toSet())
        assertEquals(0, a.db.pending)
    }

    /**
     * Five devices edit the same tasks while requests get lost, apps are closed, clocks are wrong and the server is
     * restored from a copy. At the end everyone must have the same data and every edit.
     */
    @Test
    fun nothingIsLostOnABadConnection() {
        val random = Random(System.getenv("ASTERLEO_TEST_SEED")?.toLong() ?: 7)
        val devices = listOf(0L, 40 * 60_000L, -3 * 3600_000L, 700, -86_400_000).map { Device(it) }
        val home = devices[0].db.defaultList!!.id
        // Few tasks: the devices often change the same one.
        devices[0].edit { for (t in tasks) delete(Table.TASKS, t.id); repeat(8) { addTask("start $it", home) } }
        for (d in devices) d.syncer.sync()

        /** What was written to a field and when. */
        class Write(val time: Long, val value: String)
        val written = HashMap<Pair<String, String>, MutableList<Write>>()
        val deleted = HashMap<String, Long>()
        val removed = ArrayList<Pair<Device, TaskItem>>()
        val edited = HashMap<String, Long>()
        val lines = HashMap<String, MutableSet<String>>()
        var counter = 0
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(System.getenv("ASTERLEO_TEST_SECONDS")?.toLong() ?: 40)
        val began = System.nanoTime()
        var copied = false
        var restored = false
        chaos("rate=0.45")

        while (System.nanoTime() < end) {
            val d = devices.random(random)
            val now = System.currentTimeMillis()
            val n = ++counter
            val task = d.db.tasks.randomOrNull(random)
            fun wrote(field: String, value: String, id: String = task!!.id) {
                written.getOrPut(id to field) { ArrayList() }.add(Write(now, value))
                edited[id] = now
            }
            when (random.nextInt(13)) {
                12 -> if (removed.isNotEmpty() && random.nextInt(3) == 0) {
                    val (device, before) = removed.removeAt(removed.lastIndex)
                    if (device.db.task(before.id) == null) { device.edit { restore(before) }; edited[before.id] = now }
                }
                0, 1 -> if (d.db.tasks.size < 12) d.edit { addTask("new $n", home) }?.let { wrote("title", "new $n", it) }
                2, 3 -> if (task != null) { d.edit { edit(Table.TASKS, task.id, "title" to "title $n") }; wrote("title", "title $n") }
                4 -> if (task != null) { d.edit { edit(Table.TASKS, task.id, "is_important" to !task.isImportant) }; wrote("important", "${!task.isImportant}") }
                5 -> if (task != null) { val due = LocalDate.of(2027, 1, 1).plusDays(n.toLong()); d.edit { setDue(task.id, due) }; wrote("due", "$due") }
                6, 7 -> if (task != null) {
                    d.edit { setNote(task.id, (task.note + "\nline $n").trim(), task.note) }
                    edited[task.id] = now
                    lines.getOrPut(task.id) { HashSet() }.add("line $n")
                }
                8 -> if (task != null) { d.edit { setDone(task.id, !task.isDone) }; wrote("done", "${!task.isDone}") }
                9 -> if (task != null && random.nextInt(4) == 0) {
                    // Moving a task is not an edit that brings it back, but undoing the deletion is.
                    d.edit { reorder(Table.TASKS, tasks, tasks.indexOfFirst { it.id == task.id }, 0) }
                    removed.add(d to d.db.task(task.id)!!)
                    d.edit { delete(Table.TASKS, task.id) }
                    deleted[task.id] = now
                }
                10 -> if (random.nextInt(3) == 0) d.start() // the app was closed and opened again
                else -> if (d.db.tasks.size > 2) d.edit { reorder(Table.TASKS, tasks, random.nextInt(tasks.size), 0) }
            }
            // Often the next edit comes before the sync has finished, and sometimes the sync is broken off.
            if (random.nextInt(3) > 0) d.syncInBackground(check = random.nextInt(10) == 0)
            if (random.nextInt(8) == 0) d.syncer.abort()
            Thread.sleep(random.nextLong(60))
            val part = (System.nanoTime() - began).toDouble() / (end - began)
            if (!copied && part > 0.35) { chaos("copy"); copied = true }
            if (!restored && part > 0.7) { chaos("restore"); restored = true }
        }

        chaos("rate=0")
        repeat(3) { for (d in devices) d.syncer.sync(check = true) }
        println("$counter actions, ${devices[0].db.tasks.size} tasks")
        for (d in devices) {
            assertEquals(0, d.db.pending)
            assertEquals(devices[0].db.digest(devices[0].storage.keys!!), d.db.digest(d.storage.keys!!))
            assertEquals(devices[0].db.tasks, d.db.tasks)
        }
        val db = devices[0].db
        // Two devices may set the same field almost at once; which of them is later is known only up to the clocks.
        val close = System.getenv("ASTERLEO_TEST_CLOSE")?.toInt() ?: 2500
        for ((key, writes) in written) {
            val (id, field) = key
            if (id in deleted) continue
            val t = db.task(id)
            assertNotNull("task $id is lost: ${writes.map { it.value }}", t)
            val value = when (field) { "title" -> t!!.title; "important" -> "${t!!.isImportant}"; "due" -> "${t!!.due}"; else -> "${t!!.isDone}" }
            val last = writes.last().time
            val possible = writes.filter { it.time >= last - close }.map { it.value }
            assertTrue("$field of $id is $value, not $possible", value in possible)
        }
        for ((id, expected) in lines) if (id !in deleted) {
            val note = db.task(id)!!.note
            assertTrue("$expected are not all in the note of $id: $note", note.lines().containsAll(expected))
        }
        for ((id, time) in deleted) {
            val later = edited[id] ?: 0
            if (later > time + close) assertNotNull("$id was edited after it had been deleted", db.task(id))
            if (later < time - close) assertEquals("$id was deleted", null, db.task(id))
        }
    }

    @Test
    fun changesArriveAtOnce() = runBlocking {
        val a = Device()
        val b = Device()
        val errors = ArrayList<ApiException?>()
        val live = listOf(a, b).map { d -> Live(d.storage, d.syncer) { errors.add(it) } }
        val jobs = live.map { launch(Dispatchers.Default) { it.run() } }
        suspend fun arrival(from: Device, to: Device, by: Live, name: String): Long {
            val start = System.nanoTime()
            val id = from.edit { addTask(name)!! }
            by.nudge()
            withTimeout(30_000) { while (to.db.task(id) == null) delay(2) }
            return (System.nanoTime() - start) / 1_000_000
        }
        delay(1500)
        val times = (1..20).map { delay(Random.nextLong(300)); if (it % 2 == 0) arrival(a, b, live[0], "a$it") else arrival(b, a, live[1], "b$it") }.sorted()
        println("another device has an edit after ${times[10]} ms, at most ${times.last()} ms")
        assertTrue("$times", times[10] < 500 && times.last() < 1500)

        // A third of the requests fail: it takes longer, but it never stops.
        chaos("rate=0.35")
        val bad = (1..12).map { arrival(a, b, live[0], "bad$it") }.sorted()
        println("on a bad connection after ${bad[6]} ms, at most ${bad.last()} ms")
        // The server is away for a while and comes back.
        chaos("copy&restore&rate=0")
        assertTrue(arrival(b, a, live[1], "after a restart") < 30_000)
        live.forEach { it.restart() }
        assertTrue(arrival(a, b, live[0], "after a change of the network") < 5_000)
        assertEquals(null, errors.last())
        jobs.forEach { it.cancel() }
    }
}
