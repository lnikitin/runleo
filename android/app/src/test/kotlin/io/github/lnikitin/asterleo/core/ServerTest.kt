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
    inner class Device(private val skew: Long = 0, name: String = "test") {
        val vault = MemoryVault()
        private val folder = Files.createTempDirectory("device").toFile()
        lateinit var storage: Storage
        lateinit var syncer: Syncer
        val db get() = storage.db
        private val threads = ArrayList<Thread>()

        fun syncInBackground(check: Boolean) { threads += thread { runCatching { syncer.sync(check) } } }

        init {
            start()
            storage.signIn(Api(server).login(name, "test-password", "kotlin"))
            try {
                syncer.sync()
                codes[name] = storage.keys!!.recoveryCode // the first device has made the key
            } catch (_: ApiException.NeedsKey) {
                assertTrue(syncer.unlock(Keys.read(codes.getValue(name))!!))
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

    /** The import brings the files of To Do, but only once, and not those that the user has removed here. */
    @Test
    fun filesFromMicrosoft() {
        val address = System.getenv("ASTERLEO_TEST_MICROSOFT")
        assumeTrue(address != null)
        val a = Device()
        val b = Device()
        a.edit { tasks.forEach { delete(Table.TASKS, it.id) } }
        val microsoft = MicrosoftToDo(TodoAccess("client", "common"), address, "$address/v1.0")
        fun import(d: Device, goOn: Boolean = true): Pair<Int, Int> {
            val data = MicrosoftToDo.convert(microsoft.read("plain"), d.db.defaultList!!.id)
            assertTrue(data.hasFiles)
            d.edit { bring(data.rows, restore = true) }
            return d.syncer.files.bring(microsoft, "plain", data) { _, all -> assertEquals(1, all); goOn }.let { (added, left) -> added to left.attachments.size }
        }
        fun rent(d: Device) = d.db.tasks.first { it.title == "Оплатить аренду" }
        assertEquals(listOf(0 to 1, 3 to 0, 0 to 0), listOf(import(a, goOn = false), import(a), import(a))) // skipped, brought, on their way
        a.syncer.sync()
        a.syncer.files.send()
        a.syncer.sync()
        assertEquals(0 to 0, import(a))
        b.syncer.sync()
        val files = rent(b).files.sortedBy { it.name }
        assertEquals(listOf("Квитанция_ март.jpg" to 40_000L, "Пустой.txt" to 0L, "Счёт 42.pdf" to 2_900_000L), files.map { it.name to it.size })
        val name = "Счёт 42.pdf".toByteArray()
        assertTrue(b.syncer.files.fetch(files[2]).readBytes().contentEquals(ByteArray(2_900_000) { name[it % name.size] }))
        b.edit { removeFile(rent(b).id, files[2].id) }
        assertEquals((0 to 0) to 2, import(b) to rent(b).files.size)
        a.edit { delete(Table.TASKS, rent(a).id) }
        a.syncer.sync()
    }

    /** Files are sent and opened over a bad connection, and the app is closed in the middle. */
    @Test
    fun filesArrive() {
        val grain = 1L shl 14
        val a = Device()
        val b = Device()
        fun keep(what: () -> Boolean) = assertTrue((1..500).any { runCatching(what).getOrDefault(false) || run { Thread.sleep(20); false } })
        a.edit { tasks.forEach { delete(Table.TASKS, it.id) } }
        a.syncer.sync()
        a.syncer.files.send()
        a.syncer.files.askRoom()
        val before = a.db.room!!.used
        val tasks = List(3) { a.edit { addTask("File $it")!! } }
        val content = listOf(0, 5, 2_500_000).mapIndexed { n, size -> ByteArray(size) { ((it.toLong() * it + n) % 251).toByte() } }
        for (n in 0..2) assertEquals(null, a.syncer.files.add(tasks[n], "$n.bin", content[n].size.toLong()) { content[n].inputStream() })
        a.syncer.files.add(tasks[1], "Copy.txt", -1) { "copy".byteInputStream() }
        assertEquals(NoRoom.LARGE to NoRoom.UNREADABLE, a.syncer.files.add(tasks[0], "x", (50L shl 20) + 1) { null } to a.syncer.files.add(tasks[0], "x", 1) { null })
        a.syncer.sync()
        b.syncer.sync()
        assertTrue(b.db.task(tasks[2])!!.files.isEmpty()) // not before it has arrived
        chaos("rate=0.3")
        runCatching { a.syncer.files.send() }
        a.storage.save()
        a.start()
        val shown = java.util.concurrent.ConcurrentLinkedQueue<Float>()
        a.syncer.files.moved = { shown += a.syncer.files.progress.values }
        keep {
            a.syncer.files.send()
            a.syncer.sync()
            a.db.uploads.isEmpty()
        }
        assertTrue(shown.all { it in 0f..1f })
        keep { b.syncer.sync(); b.db.task(tasks[1])?.files?.size == 2 }
        for (n in 0..2) keep { b.syncer.files.fetch(b.db.task(tasks[n])!!.files[0]).let { it.name == "$n.bin" && it.readBytes().contentEquals(content[n]) } }
        chaos("rate=0")
        a.syncer.files.askRoom()
        assertEquals((3 + 153) * grain, a.db.room!!.used - before)
        // One is removed, one goes with its task, and one is cancelled before it is sent.
        val copy = a.db.task(tasks[1])!!.files.first { it.name == "Copy.txt" }
        a.syncer.files.add(tasks[0], "no", 2) { "no".byteInputStream() }
        a.edit {
            removeFile(tasks[1], copy.id)
            removeFile(tasks[0], uploads[0].file.id)
            delete(Table.TASKS, tasks[2])
        }
        a.syncer.sync()
        a.syncer.files.send()
        b.syncer.sync()
        assertEquals(listOf(2 * grain, 0L, 1L), listOf(a.db.room!!.used - before, a.db.uploads.size.toLong(), b.db.task(tasks[1])!!.files.size.toLong()))
        assertTrue((runCatching { b.syncer.files.fetch(copy.copy(id = "0".repeat(32))) }.exceptionOrNull() as? ApiException.Server)?.status == 404)
        val copies = { b.storage.directory.resolve("files").listFiles().orEmpty().size }
        assertEquals(3, copies())
        b.syncer.files.tidy()
        assertEquals(2, copies())
        b.storage.signOut()
        assertEquals(0, copies())
        println("files have arrived over a bad connection")
    }

    /** Another device has a newer app, which seals its rows in a way that this one does not know. */
    @Test
    fun aNewerApp() {
        val (a, b) = Device() to Device()
        val task = a.edit { addTask("Old", defaultList!!.id)!! }
        a.syncer.sync()
        b.syncer.sync()
        val keys = a.storage.keys!!
        val name = keys.name(Table.TASKS, task)
        fun send(vararg items: Row) = Api(server).call("sync", row("protocol" to 3, "key" to keys.check, "cursor" to "", "items" to items.toList()), Who.Token(a.db.token))["items"].array!!.map { it.obj!! }
        fun stored(id: String = name) = send().first { it["id"].string == id }
        val later = "Ag" + "A".repeat(82)
        val new = "%032x".format(System.nanoTime())
        send(row("id" to name, "rev" to stored()["rev"], "data" to later), row("id" to new, "rev" to 0, "data" to later))
        b.edit { edit(Table.TASKS, task, "title" to "Mine") }
        b.syncer.sync(true)
        val other = b.edit { addTask("Other", defaultList!!.id)!! }
        b.syncer.sync(true)
        assertEquals(later, stored()["data"].string)
        assertEquals(listOf<Any?>(true, 1, "Mine"), listOf(b.db.isBehind, b.db.pending, b.db.task(task)?.title))
        a.syncer.sync(true)
        assertEquals("Other" to "Old", a.db.task(other)?.title to a.db.task(task)?.title)
        // Even an app that starts again and compares everything leaves it alone.
        b.start()
        b.syncer.sync(true)
        assertEquals(later to true, stored()["data"].string to b.db.isBehind)
        // The newer app has written the row the old way again: now both changes come together.
        send(row("id" to name, "rev" to stored()["rev"], "data" to keys.seal(Table.TASKS, a.db.main.row(Table.TASKS, task)!! + row("note" to "from the new app"))))
        b.syncer.sync(true)
        a.syncer.sync(true)
        assertEquals("Mine" to 0, a.db.task(task)?.title to b.db.pending)
        send(row("id" to new, "rev" to stored(new)["rev"], "data" to "AQ==")) // the server forgets it for the next tests
        b.syncer.sync(true)
        assertFalse(b.db.isBehind)
    }

    /** The user's own server has moved: the app says so, and goes over when the user agrees. */
    @Test
    fun anotherAddress() {
        val a = Device()
        val old = java.net.ServerSocket(0, 50, java.net.InetAddress.getLoopbackAddress())
        thread(isDaemon = true) {
            val body = row("detail" to "The server has moved", "moved" to server).let { json(it).toString() }
            while (true) old.accept().use { s ->
                s.getInputStream().read(ByteArray(65536))
                s.getOutputStream().write("HTTP/1.1 410 Gone\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body".toByteArray())
            }
        }
        a.syncer.moveTo("http://127.0.0.1:${old.localPort}")
        val task = a.edit { addTask("On the way", defaultList!!.id)!! }
        val error = runCatching { a.syncer.sync() }.exceptionOrNull() as? ApiException.Moved
        assertEquals(Notice.Moved(server), a.db.notice(error, LocalDate.parse("2027-01-01")))
        // Nobody can know that about the server of the public service without the signature of its operator.
        val public = Syncer(a.storage, a.db.server)
        for (what in listOf<() -> Unit>({ public.sync() }, { public.authOptions(a.db.server) })) assertTrue(runCatching(what).exceptionOrNull() is ApiException.OldApp)
        assertTrue(runCatching { a.syncer.authOptions(a.db.server) }.exceptionOrNull() is ApiException.Moved)
        a.syncer.moveTo(server)
        a.syncer.sync(true)
        val b = Device()
        assertEquals("On the way" to 0, b.db.task(task)?.title to a.db.pending)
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
        codes["test"] = b.storage.keys!!.recoveryCode
        assertTrue(a.syncer.unlock(Keys.read(codes.getValue("test"))!!))
        for (d in listOf(a, b)) d.syncer.sync(check = true)
        assertEquals("Без сети", b.db.task(offline)?.title)
        assertEquals(a.db.tasks.map { it.row }, b.db.tasks.map { it.row })
        // Nothing of this is on the server.
        a.edit { tasks.forEach { delete(Table.TASKS, it.id) } }
        a.syncer.sync()
    }

    private companion object { val codes = HashMap<String, String>() }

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
            assertEquals(devices[0].db.main.digest(devices[0].storage.keys!!), d.db.main.digest(d.storage.keys!!))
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

    /** What the others do in a shared list is told once, and joining it is no news. */
    @Test
    fun othersAreHeard() {
        val (lev, anna) = listOf("l" to 0L, "a" to -3 * 3600_000L).map { (x, skew) ->
            val name = "h$x${System.currentTimeMillis() % 1_000_000_000}"
            chaos("user=$name")
            Device(skew, name)
        }
        val news = ArrayList<String>()
        anna.syncer.heard = { all -> news += all.map { "${it.deed} ${it.who} ${it.title}" } }
        val list = lev.edit { addList("Ремонт").also { addTask("Купить краску", it) } }
        lev.syncer.sharing.share(list, "Лев")
        anna.syncer.sharing.join(Link.find(lev.syncer.sharing.link(list))!!, "Анна")
        fun heard(): List<String> {
            lev.syncer.sync()
            anna.syncer.sync()
            anna.syncer.sync()
            return news.toList().also { news.clear() }
        }
        assertEquals(emptyList<String>(), heard())
        lev.edit { addTask("Измерить стены", list) }
        assertEquals(listOf("ADDED Лев Измерить стены"), heard())
        lev.edit { setDone(tasks.first { it.title == "Купить краску" }.id, true) }
        Thread.sleep(5)
        lev.edit { assign(tasks.first { it.title == "Измерить стены" }.id, anna.db.member(list)) }
        assertEquals(listOf("COMPLETED Лев Купить краску", "ASSIGNED Лев Измерить стены"), heard())
        anna.edit { addTask("Кисти", list) }
        assertEquals(emptyList<String>(), heard())
        anna.syncer.wake("cR3f_-xK4Qm9LzT7vWs2Bn") // the own server cannot do it, and that is no reason for an error
    }

    /**
     * Three people with two devices each, on a bad connection: they share lists, join them, change the secret and edit the same
     * tasks. The server is restored from a copy in between.
     */
    @Test
    fun nothingIsLostBetweenPeople() {
        val random = Random((System.getenv("ASTERLEO_TEST_SEED")?.toLong() ?: 7) + 1000)
        val devices = listOf(0L to 40 * 60_000L, -3 * 3600_000L to 700L, 0L to -86_400_000L).flatMapIndexed { n, (first, second) ->
            val name = "p${System.currentTimeMillis() % 1_000_000_000}$n"
            chaos("user=$name")
            listOf(Device(first, name), Device(second, name))
        }
        val (a, b) = devices
        val lists = listOf("Поездка", "Дом").map { a.edit { addList(it) } }
        for ((n, list) in lists.withIndex()) repeat(3) { k -> a.edit { addTask("start $n$k", list) } }
        fun join(d: Device, list: String) = d.syncer.sharing.join(Link.find(a.syncer.sharing.link(list))!!, "Гость")
        a.syncer.sharing.share(lists[0], "Лев")
        b.syncer.sync()
        for (n in listOf(2, 4)) {
            join(devices[n], lists[0])
            devices[n + 1].syncer.sync()
            assertEquals(3, devices[n + 1].db.tasks.count { it.listId == lists[0] })
        }
        val look = devices[2].syncer.sharing.look(Link.find(a.syncer.sharing.link(lists[0]))!!)
        assertEquals(listOf("Поездка", 3, 3), listOf(look.name, look.people.size, look.tasks.size))

        val titles = HashMap<String, MutableList<Pair<Long, String>>>()
        val lines = HashMap<String, MutableSet<String>>()
        val moved = HashSet<String>()
        val deeds = IntArray(3)
        val began = System.nanoTime()
        val end = began + TimeUnit.SECONDS.toNanos(System.getenv("ASTERLEO_TEST_SECONDS")?.toLong() ?: 40)
        var (counter, copied, restored) = Triple(0, false, false)
        chaos("rate=0.3")
        while (System.nanoTime() < end) {
            val n = ++counter
            val k = random.nextInt(6)
            val d = devices[k]
            val now = System.currentTimeMillis()
            val task = d.db.tasks.randomOrNull(random) ?: continue
            val list = d.db.lists.random(random).id
            fun tried(deed: Int, body: () -> Unit) { if (runCatching(body).isSuccess) deeds[deed]++ }
            when (random.nextInt(24)) {
                in 0..2 -> if (d.db.tasks.size < 20) titles[d.edit { addTask("new $n", list)!! }] = mutableListOf(now to "new $n")
                in 3..7 -> {
                    d.edit { edit(Table.TASKS, task.id, "title" to "title $n") }
                    titles.getOrPut(task.id) { ArrayList() }.add(now to "title $n")
                }
                in 8..11 -> {
                    d.edit { setNote(task.id, "${task.note}\nline $n", task.note) }
                    lines.getOrPut(task.id) { HashSet() }.add("line $n")
                }
                12, 13 -> d.edit { setDone(task.id, !task.isDone) }
                14 -> d.edit { edit(Table.TASKS, task.id, "is_important" to !task.isImportant) }
                15 -> if (task.listId != list && random.nextBoolean()) {
                    d.edit { edit(Table.TASKS, task.id, "list_id" to list) }
                    moved += task.id // if others edit it in the old place at that moment, it stays there for them, too
                }
                16 -> d.start()
                17, 18 -> if (k < 2) tried(0) { d.syncer.sharing.share(lists[1], "Лев") }
                19, 20 -> if (k > 1 && lists[1] in a.db.shared && lists[1] !in d.db.shared) tried(1) { join(d, lists[1]) }
                21 -> if (k < 2) tried(2) { d.syncer.sharing.remove(lists[0], emptyList()) }
            }
            if (random.nextInt(3) > 0) d.syncInBackground(check = random.nextInt(10) == 0)
            if (random.nextInt(8) == 0) d.syncer.abort()
            Thread.sleep(random.nextLong(60))
            val part = (System.nanoTime() - began).toDouble() / (end - began)
            if (!copied && part > 0.35) { chaos("copy"); copied = true }
            if (!restored && part > 0.7) { chaos("restore"); restored = true }
        }
        chaos("rate=0")
        repeat(4) { for (d in devices) d.syncer.sync(check = true) }
        println("$counter actions, with shared lists: shared ${deeds[0]}, joined ${deeds[1]}, new secrets ${deeds[2]}")
        // Whoever has missed a new secret on the way gets a new link.
        for ((n, d) in devices.withIndex()) for (list in d.db.shared.filterValues { it.locked }.keys) {
            println("device $n needs a new link")
            join(d, list)
        }
        repeat(4) { for (d in devices) d.syncer.sync(check = true) }
        for ((one, two) in devices.chunked(2)) {
            assertEquals(one.db.tasks, two.db.tasks)
            assertEquals(one.db.lists, two.db.lists)
        }
        for (list in lists) {
            val all = devices.filter { list in it.db.shared }.map { d -> d.db.tasks.filter { it.listId == list && it.id !in moved }.map { listOf(it.id, it.title, it.note, it.isDone) } }
            assertEquals("$all", if (all.isEmpty()) 0 else 1, all.toSet().size)
        }
        assertTrue(lists[0] in devices[4].db.shared && devices.all { it.db.pending == 0 })
        val found = devices.flatMap { it.db.tasks }.associateBy { it.id }
        for ((id, writes) in titles) if (id !in moved) {
            assertNotNull("$id is lost: $writes", found[id])
            assertTrue("${found[id]!!.title} instead of $writes", writes.any { it.first >= writes.last().first - 2500 && it.second == found[id]!!.title })
        }
        for ((id, expected) in lines) if (id !in moved) assertTrue("$expected are not all in ${found[id]!!.note}", found[id]!!.note.lines().containsAll(expected))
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

        // The network swallows a request, and nobody notices for some time.
        chaos("swallow=1")
        val lost = arrival(a, b, live[0], "lost")
        println("after a lost request it is there after $lost ms")
        assertTrue("$lost", lost in 5000..9000)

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
