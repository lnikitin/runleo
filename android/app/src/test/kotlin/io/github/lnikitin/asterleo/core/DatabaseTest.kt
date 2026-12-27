package io.github.lnikitin.asterleo.core

import java.io.File
import java.nio.file.Files
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A database that has already received the default list. */
fun seeded() = Database().apply {
    signedIn("https://s", "lev", "token")
    val home = row("id" to "home", "name" to "Задачи", "is_default" to true, "position" to 0, "updated_at" to 1, "deleted" to false)
    merge(null, Reply("1.1.x", items = listOf(Table.LISTS to home + row("rev" to 1))), emptyMap(), anyKeys)
}

/** The server has taken everything in. */
internal val anyKeys = Keys(ByteArray(16))

fun Database.accept(sent: Changes = outgoing(null)) {
    var rev = main.revision
    val accepted = sent.flatMap { (t, rows) -> rows.map { RowId(t, it["id"].string!!) to ++rev } }.toMap()
    merge(null, Reply("$rev.$rev.x", accepted = accepted), sent, anyKeys)
}

class DatabaseTest {
    private val today = LocalDate.of(2026, 12, 25)

    @Test
    fun dates() {
        assertEquals("2026-12-28", "${LocalDate.of(2026, 12, 27).nextMonday}")
        assertEquals("2027-01-04", "${LocalDate.of(2026, 12, 28).nextMonday}")
        assertEquals("2026-12-21", "${today.monday}")
        assertEquals(LocalDate.of(2028, 2, 29), parseDay("2028-02-29T10:00"))
        assertNull(parseDay("tomorrow"))
        // The clock goes back on 25 October 2026.
        val berlin = ZoneId.of("Europe/Berlin")
        assertEquals(LocalDate.of(2026, 10, 25).at(9, 0, berlin), LocalDate.of(2026, 10, 24).at(9, 0, berlin).plusDays(1, berlin))
        assertEquals(today, 1_798_131_600_000.day(ZoneId.of("Asia/Manila")))
    }

    @Test
    fun roomForFiles() {
        val db = seeded()
        val id = db.addTask("Налоги")!!
        val mb = 1L shl 20
        fun file(name: String, size: Long) = Attachment(name.padStart(32, '0'), "$name.pdf", size, "A".repeat(43), 0)
        assertFalse(db.allowsFiles)
        db.changeRoom(Room(100, 250 * mb, 50 * mb, 50 * mb))
        assertEquals(listOf(true, null, NoRoom.LARGE), listOf(db.allowsFiles, db.checkFile(id, 50 * mb), db.checkFile(id, 50 * mb + 1)))
        db.addUpload(id, file("1", 30 * mb))
        assertEquals(null to NoRoom.TASK, db.checkFile(id, 20 * mb) to db.checkFile(id, 21 * mb))
        db.changeRoom(db.room!!.copy(used = 215 * mb))
        assertEquals(null to NoRoom.FULL, db.checkFile("another", 5 * mb) to db.checkFile("another", 6 * mb))
        // The data file keeps what is waiting, and another account does not get it.
        val again = Database.decode(db.encode())!!
        assertEquals(db.uploads to db.room, again.uploads to again.room)
        again.removeFile(id, db.uploads[0].file.id)
        assertEquals(0 to 1, again.uploads(id).size to again.uploads.size) // the server has to hear of it
        again.signOut()
        assertTrue(again.uploads.isEmpty() && again.room == null)
    }

    @Test
    fun repeatingTask() {
        val db = seeded()
        val due = LocalDate.of(2026, 1, 31)
        val id = db.addTask("Аренда", due = due, reminder = due.at(9), recurrence = Recurrence(Frequency.MONTHLY))!!
        db.addStep("Перевести", id)
        val other = db.copy()
        db.setDone(id, true, due.at(12))
        other.setDone(id, true, due.at(12, 1))
        val next = db.open(ViewRef.Planned).single()
        assertEquals("2026-02-28", "${next.due}")
        assertEquals(LocalDate.of(2026, 2, 28).at(9), next.reminder)
        assertEquals(31, next.recurrence?.day)
        assertEquals(listOf(false), db.steps(next.id).map { it.isDone })
        assertNull(db.task(id)?.recurrence)
        assertEquals(next.id, other.open(ViewRef.Planned).single().id)
        db.setDone(id, false)
        db.setDone(id, true, due.at(12))
        assertEquals(2, db.tasks.size)
    }

    @Test
    fun dueDateAndRepeat() {
        val db = seeded()
        val id = db.addTask("Т", recurrence = Recurrence(Frequency.MONTHLY), today = LocalDate.of(2026, 12, 31))!!
        assertEquals("2026-12-31", "${db.task(id)?.due}")
        db.setDue(id, LocalDate.of(2027, 1, 15))
        assertEquals(15, db.task(id)?.recurrence?.day)
        db.setDue(id, null)
        assertNull(db.task(id)?.recurrence)
        db.setRecurrence(id, Recurrence(Frequency.DAILY), today)
        assertEquals(today, db.task(id)?.due)
    }

    @Test
    fun assignedTasks() {
        val db = seeded()
        val list = "0000000a-0000-4000-8000-00000000000a"
        db.enter(list, ByteArray(16) { 7 }, row("epoch" to 1, "member" to "m1", "owner" to true))
        val store = db.shared.getValue(list).store
        store.put(Table.LISTS, row("id" to list, "updated_at" to 1, "name" to "Поездка"))
        for ((id, name) in listOf("m1" to "Лев", "m2" to "Анна Петрова", "m3" to "Анна")) store.put(Table.PEOPLE, row("id" to id, "updated_at" to 1, "name" to name))
        val a = db.addTask("Билеты", list, assignee = "m2")!!
        val b = db.addTask("Отель", list)!!
        fun who(id: String) = db.assignee(db.task(id)!!)?.name
        fun mine() = db.open(ViewRef.Assigned, today).map { it.id }
        assertEquals(listOf("Анна Петрова", null, listOf<String>()), listOf(who(a), who(b), mine()))
        db.assign(b, "m1")
        assertEquals(listOf(b), mine())
        db.setDone(b, true)
        assertEquals(listOf("Лев", null, listOf<String>()), listOf(db.completer(db.task(b)!!)?.name, db.completer(db.task(a)!!), mine()))
        // Somebody who has gone, and a list with other members
        db.assign(a, "m9")
        assertNull(who(a))
        db.assign(a, "m1")
        db.edit(Table.TASKS, a, "list_id" to db.defaultList!!.id)
        assertEquals(listOf(null, listOf<String>()), listOf(who(a), mine()))
    }

    /** The settings are the same on all devices, and they do what those of Microsoft To Do do. */
    @Test
    fun choices() {
        val db = seeded()
        fun ids(view: ViewRef = ViewRef.Of("home"), day: LocalDate = today) = db.open(view, day).map { it.id }
        val a = db.addTask("А")!!
        val b = db.addTask("Б")!!
        assertEquals(listOf(b, a), ids()) // new ones first
        db.setImportant(a, true)
        assertEquals(listOf(a, b), ids()) // an important one goes to the top
        db.choose(Choice.NEW_BELOW, true)
        db.choose(Choice.IMPORTANT_FIRST, false)
        val c = db.addTask("В")!!
        db.setImportant(c, true)
        assertEquals(listOf(a, b, c), ids())
        assertEquals(listOf(true, false, true, false, false), Choice.entries.map(db::chosen))

        // Due today: in My Day by itself, unless it is sent away
        db.setDue(b, today)
        assertEquals(emptyList<String>() to listOf(b), ids(ViewRef.MyDay) to db.suggestions(today).due.map { it.id })
        db.choose(Choice.DUE_IN_MY_DAY, true)
        assertEquals(listOf(b) to emptyList<String>(), ids(ViewRef.MyDay) to db.suggestions(today).due.map { it.id })
        assertEquals(emptyList<String>(), ids(ViewRef.MyDay, today.plusDays(1)))
        db.setMyDay(b, false, today)
        assertEquals(emptyList<String>() to null, ids(ViewRef.MyDay) to db.task(b)!!.myDay)
        db.setDue(b, today.plusDays(1))
        assertEquals(listOf(b), ids(ViewRef.MyDay, today.plusDays(1)))
        db.setMyDay(b, true, today.plusDays(1))
        db.choose(Choice.DUE_IN_MY_DAY, false)
        assertEquals(listOf(b), ids(ViewRef.MyDay, today.plusDays(1)))

        val all = listOf(ViewRef.MyDay, ViewRef.Important, ViewRef.Planned, ViewRef.Completed)
        db.hide(ViewRef.Important, true)
        assertEquals(listOf(true, false, true, true), all.map { db.shows(it, today) })
        db.choose(Choice.HIDE_EMPTY, true)
        assertEquals(listOf(true, false, true, false), all.map { db.shows(it, today) })
        db.hide(ViewRef.Important, false)
        db.setTheme(ViewRef.Important, "ocean")
        assertTrue(db.shows(ViewRef.Important, today) && !db.hides(ViewRef.Important))

        db.setCategories(a, listOf("Дом", " дача ", "Дом", " "))
        db.setCategories(b, listOf("Работа"))
        assertEquals(listOf("Дом", "дача") to listOf("дача", "Дом", "Работа"), db.task(a)!!.categories to db.categories)
        assertEquals(listOf(b), db.search("РАБО").inside.map { it.first.id })
        assertEquals(listOf(0, 6, 4), listOf("Дом", "Работа", "Red category").map(::categoryTone))
    }

    @Test
    fun views() {
        val db = seeded()
        val work = db.addList("Работа")
        val a = db.addTask("Б", important = true, myDay = true, today = today)!!
        val b = db.addTask("А", work, due = today.minusDays(1))!!
        val c = db.addTask("В", work, myDay = true, today = today.minusDays(1))!!
        fun ids(view: ViewRef) = db.open(view, today).map { it.id }
        assertEquals(listOf(a), ids(ViewRef.MyDay))
        assertEquals(listOf(a), ids(ViewRef.Important))
        assertEquals(listOf(b), ids(ViewRef.Planned))
        assertEquals(listOf(a, c, b), ids(ViewRef.All)) // by list, new ones first
        val s = db.suggestions(today)
        assertEquals(listOf(listOf(b), listOf(c), listOf()), listOf(s.due, s.earlier, s.recent).map { x -> x.map { it.id } })
        db.edit(Table.LISTS, work, "sort_by" to "title")
        assertEquals(listOf("А", "В"), db.open(ViewRef.Of(work)).map { it.title })
        db.setDone(b, true)
        assertEquals(listOf(b), db.done(ViewRef.Of(work)).map { it.id })
        db.addStep("купить билеты", c)
        db.setNote(a, "первая\nномер Билета 5", "")
        assertEquals(setOf("купить билеты", "номер Билета 5"), db.search(" билет ").inside.map { it.second }.toSet())
        db.deleteList(work)
        assertEquals(listOf(a), db.tasks.map { it.id })
    }

    @Test
    fun sorting() {
        val db = seeded()
        val list = db.addList("Л")
        val plain = db.addTask("б", list)!!
        val due = db.addTask("в", list, due = today)!!
        val important = db.addTask("А", list, important = true)!!
        val day = db.addTask("г", list, myDay = true)!!
        fun order(sort: TaskSort?) = db.edit(Table.LISTS, list, "sort_by" to sort?.key).run { db.open(ViewRef.Of(list)).map { it.id } }
        assertEquals(listOf(day, important, due, plain), order(null))
        assertEquals(listOf(due, day, important, plain), order(TaskSort.DUE))
        assertEquals(listOf(important, day, due, plain), order(TaskSort.IMPORTANT))
        assertEquals(listOf(day, important, due, plain), order(TaskSort.MY_DAY))
        assertEquals(listOf(important, plain, due, day), order(TaskSort.TITLE))
    }

    @Test
    fun reorder() {
        val db = seeded()
        val ids = (0..3).map { db.addTask("$it")!! }.reversed()
        assertEquals(ids, db.tasks.map { it.id })
        db.reorder(Table.TASKS, db.tasks, 0, 2)
        assertEquals(listOf(ids[1], ids[2], ids[0], ids[3]), db.tasks.map { it.id })
        repeat(60) { db.reorder(Table.TASKS, db.tasks, 3, 1) } // the gaps run out
        assertEquals(4, db.tasks.map { it.position }.distinct().size)
        db.reorder(Table.TASKS, db.tasks, 1, 0)
        db.reorder(Table.TASKS, db.tasks, 0, 3)
        assertEquals(ids.toSet(), db.tasks.map { it.id }.toSet())
    }

    @Test
    fun editDuringARequest() {
        val db = seeded()
        val id = db.addTask("Старое")!!
        db.accept()
        assertEquals(0, db.pending)
        db.edit(Table.TASKS, id, "title" to "Первое", "extra" to 5)
        val sent = db.outgoing(null)
        db.edit(Table.TASKS, id, "title" to "Новое") // while the request is on its way
        db.setNote(id, "текст", "")
        db.accept(sent)
        assertEquals("Новое", db.task(id)?.title)
        val row = db.outgoing(null).getValue(Table.TASKS).single()
        assertEquals(json(5), row["extra"]) // unknown fields are kept
        assertEquals(db.main.revision, row.rev)
        assertEquals("", row["base"].obj!!["note"].string)
        db.accept()
        assertTrue(db.outgoing(null).isEmpty() && "base" !in db.main.row(Table.TASKS, id)!!)
        db.edit(Table.TASKS, id, "title" to "Новое")
        db.setNote(id, "текст", "")
        assertEquals(0, db.pending) // nothing has changed
    }

    @Test
    fun noteChangedWhileTheUserWasTyping() {
        val db = seeded()
        val id = db.addTask("Т")!!
        db.setNote(id, "молоко", "")
        db.setNote(id, "молоко\nхлеб", "молоко")
        db.setNote(id, "чай\nмолоко", "молоко") // from another window that has not seen the bread
        assertEquals("чай\nмолоко\nхлеб", db.task(id)!!.note)
    }

    @Test
    fun differentFieldsOnTwoDevices() {
        val db = seeded()
        val id = db.addTask("Билеты")!!
        db.accept()
        val other = db.copy()
        db.edit(Table.TASKS, id, "is_important" to true)
        other.setDue(id, today)
        // The edit of the other device arrives first and is later than ours.
        val theirs = other.outgoing(null).getValue(Table.TASKS).single().wire() + row("rev" to 9)
        db.merge(null, Reply("9.9.x", items = listOf(Table.TASKS to theirs)), emptyMap(), anyKeys)
        assertTrue(db.task(id)!!.isImportant)
        assertEquals(today, db.task(id)!!.due)
        assertEquals(9, db.outgoing(null).getValue(Table.TASKS).single().rev)
    }

    @Test
    fun undoOfADeletionIsAnEdit() {
        val db = seeded()
        val id = db.addTask("Билеты")!!
        db.addTask("Другая")
        db.accept()
        db.reorder(Table.TASKS, db.tasks, 1, 0) // the last change before the deletion is only a move
        val before = db.task(id)!!
        db.delete(Table.TASKS, id)
        val deletion = db.outgoing(null).getValue(Table.TASKS).single().wire()
        assertNull(deletion["title"]) // deleted means deleted
        db.accept()
        assertNull(db.main.row(Table.TASKS, id)!!["title"])
        db.restore(before)
        val back = db.outgoing(null).getValue(Table.TASKS).single()
        assertEquals("Билеты", back["title"].string)
        assertEquals(false, mergeRows(back, deletion, linear = true, copied = false)["deleted"].bool)
    }

    @Test
    fun refusedRowsDoNotBlockTheOthers() {
        val db = seeded()
        val bad = db.addTask("bad")!!
        db.merge(null, Reply("2.2.x", rejected = setOf(RowId(Table.TASKS, bad))), db.outgoing(null), anyKeys)
        assertTrue(db.outgoing(null).isEmpty() && !db.isWaiting(null) && db.pending == 1)
        db.addTask("good")
        assertEquals(listOf("good"), db.outgoing(null).getValue(Table.TASKS).map { it["title"].string })
        db.edit(Table.TASKS, bad, "title" to "better")
        assertEquals(2, db.outgoing(null).getValue(Table.TASKS).size)
    }

    @Test
    fun damagedAndForgottenRows() {
        val db = seeded()
        val keys = Keys.new()
        val id = db.addTask("Т")!!
        val old = db.addTask("Старая")!!
        db.accept()
        val sum = db.main.digest(keys)
        // The row on the server cannot be read, but it is here: it goes there again.
        db.merge(null, Reply("7.7.x", damaged = mapOf(keys.name(Table.TASKS, id) to 7, "unknown" to 6)), emptyMap(), keys)
        assertEquals(7, db.outgoing(null).getValue(Table.TASKS).single().rev)
        assertTrue(db.main.digest(keys) != sum)
        db.accept()
        // Old deletions are only remembered by their names.
        db.delete(Table.TASKS, old)
        db.accept()
        val before = db.main.digest(keys)
        db.time = { System.currentTimeMillis() + 61 * 24 * 3600_000L }
        db.main.forgetDeletions(keys, db.time())
        assertNull(db.main.row(Table.TASKS, old))
        assertEquals(before, db.main.digest(keys))
        assertEquals(before, Database.decode(db.encode())!!.main.digest(keys))
    }

    @Test
    fun settling() {
        val db = Database().apply { signedIn("s", "u", "t") }
        assertNull(db.addTask("Т"))
        db.settle()
        assertTrue(db.defaultList!!.isDefault && db.pending == 1)
        db.settle()
        assertEquals(1, db.pending)
        val list = db.addList("Л")
        db.addTask("Т", list)
        db.delete(Table.LISTS, list) // another device has deleted it with the tasks that it knew
        db.settle()
        assertEquals(db.defaultList!!.id, db.tasks.single().listId)
    }

    @Test
    fun aListIsDeletedAfterItsTasks() {
        val db = seeded()
        val list = db.addList("Л")
        repeat(5) { db.addTask("$it", list) }
        db.accept()
        db.deleteList(list)
        assertNull(db.main.outgoing(limit = 5) { _, _ -> false }[Table.LISTS])
        assertEquals(1, db.main.outgoing(limit = 6) { _, _ -> false }.getValue(Table.LISTS).size)
    }

    @Test
    fun deviceClock() {
        val db = seeded()
        db.time = { 1_000_000 }
        db.setClock(9_000_000, 1_000_000)
        val id = db.addTask("Т")!!
        assertEquals(9_000_000, db.task(id)!!.updated)
        db.setClock(1_000_500, 1_000_000)
        assertEquals(500, db.clock)
        // The answer was ten seconds on its way.
        db.time = { 1_010_000 }
        db.setClock(1_000_700, 1_000_000)
        assertEquals(500, db.clock)
    }

    /** The server of the public service has gone, and a page elsewhere says where it is now. */
    @Test
    fun aNewAddress() {
        val signed = parseObject(shared("rules.json"))!!["signed"].obj!!
        val (line, forged) = signed["moved"].array!!.let { it[0].obj!!["line"].string!! to it[4].obj!!["line"].string!! }
        val page = java.net.ServerSocket(0, 50, java.net.InetAddress.getLoopbackAddress())
        thread(isDaemon = true) {
            while (true) page.accept().use { s ->
                s.getInputStream().read(ByteArray(4096))
                val answer = "$forged\n$line\n"
                s.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Length: ${answer.length}\r\nConnection: close\r\n\r\n$answer".toByteArray())
            }
        }
        val storage = Storage(Files.createTempDirectory("moved").toFile(), MemoryVault())
        val old = "https://api.old.example"
        fun syncer(vararg places: String) = Syncer(storage, old, Service(signed["keys"].array!!.map { it.string!! }, places = places.toList()))
        val s = syncer("http://127.0.0.1:1/x", "http://127.0.0.1:${page.localPort}/moved.txt")
        storage.signIn(SignIn("https://todo.example.com", "anna", "token"))
        assertEquals(false, s.lookForServer()) // the user has a server of their own
        assertFalse(s.follow(line))
        storage.signIn(SignIn(old, "anna", "token"))
        storage.keep(Keys(ByteArray(16) { 7 }))
        storage.edit { addTask("Налоги", addList("Дом")) }
        assertFalse(s.follow(forged) || s.follow("https://evil.example"))
        assertEquals(true, s.lookForServer())
        val new = "https://api.new.example"
        assertEquals(listOf<Any>(new, "anna", "token", 1, 7), storage.db.run { listOf<Any>(server, username, token, tasks.size, storage.keys!!.secret[0].toInt()) })
        assertEquals(new, s.publicServer)
        assertFalse(s.follow(line)) // it counts once
        // Without an account the next sign-in goes to the new address at once.
        storage.signOut()
        assertEquals(new to new, storage.db.server to s.publicServer)
        assertEquals(null, syncer().lookForServer())
        storage.signIn(SignIn(new, "anna", "token"))
        assertEquals(null, syncer("http://127.0.0.1:1/x").lookForServer())
    }

    @Test
    fun notices() {
        val db = seeded()
        val day = LocalDate.parse("2027-03-01")
        assertEquals(null, db.notice(null, day))
        db.set("ends", "2027-05-01")
        assertEquals(null, db.notice(null, day))
        db.set("ends", "2027-04-30")
        assertEquals(Notice.Ends(LocalDate.parse("2027-04-30")), db.notice(ApiException.Offline(), day))
        assertEquals(Notice.Outdated, db.notice(ApiException.OldApp(), day))
        assertEquals(Notice.Moved("https://new.example"), db.notice(ApiException.Moved("https://new.example"), day))
        for (x in listOf("eyJ.abc", "http://evil.example", "https://a@b.example", "https://b.example/#x", "javascript:x")) assertEquals(x, Notice.Outdated, db.notice(ApiException.Moved(x), day))
    }

    @Test
    fun accounts() {
        val db = seeded()
        db.addTask("Т")
        db.expire()
        assertTrue(db.hasAccount && !db.signedIn && db.tasks.size == 1)
        db.signedIn("https://s", "lev", "new")
        assertEquals(1, db.tasks.size)
        db.signedIn("https://s", "anna", "x")
        assertTrue(db.tasks.isEmpty() && db.main.cursor.isEmpty() && db.pending == 0)
    }

    @Test
    fun remindersAndThemes() {
        val db = seeded()
        val now = today.at(12)
        for (n in 0 until 5) db.addTask("$n", reminder = now + (5 - n) * 60_000)
        db.addTask("прошло", reminder = now - 60_000)
        assertEquals(listOf("4", "3", "2", "1", "0"), db.reminders(now).map { it.title })
        assertEquals(listOf("4"), db.reminders(now, now + 60_000).map { it.title })
        db.setTheme(ViewRef.MyDay, "ocean")
        db.setTheme(ViewRef.Of("home"), "forest")
        assertEquals("ocean", db.theme(ViewRef.MyDay))
        assertEquals("forest", db.theme(ViewRef.Of("home")))
        assertNull(db.theme(ViewRef.Planned))
        assertEquals(Identifiers.named("home/myday"), db.outgoing(null).getValue(Table.VIEWS).single()["id"].string)
    }

    @Test
    fun addresses() {
        assertEquals("https://todo.example.com", Api.normalize(" todo.example.com// "))
        assertEquals("http://192.168.1.10:8080", Api.normalize("http://192.168.1.10:8080"))
        org.junit.Assert.assertThrows(ApiException.NotProtected::class.java) { Api("http://todo.example.com").login("lev", "x", "") }
    }

    @Test
    fun file() {
        val folder = Files.createTempDirectory("asterleo").toFile()
        val vault = MemoryVault()
        val a = Storage(folder, vault)
        a.edit { signedIn("https://s", "lev", "t") }
        a.edit { merge(null, Reply("1.1.x", items = listOf(Table.LISTS to row("id" to "home", "is_default" to true, "updated_at" to 1, "rev" to 1))), emptyMap(), anyKeys) }
        assertTrue(a.save())
        val id = a.edit { addTask("Из файла", due = today) }!!
        val snapshot = a.db
        val pool = Executors.newFixedThreadPool(4)
        repeat(40) { n -> pool.execute { a.edit { addTask("$n") }; a.save() } }
        pool.shutdown()
        assertTrue(pool.awaitTermination(20, TimeUnit.SECONDS))
        assertEquals(1, snapshot.tasks.size) // what a screen is reading does not change
        a.save()
        val b = Storage(folder, vault).db
        assertEquals(41, b.tasks.size)
        assertEquals(a.db.task(id), b.task(id))
        assertEquals(41, b.pending)
        assertEquals("1.1.x", b.main.cursor)
        a.edit { set("x", 1) }
        a.save()
        File(folder, "asterleo.json").writeText("{") // a damaged file: the previous copy is used
        assertEquals(41, Storage(folder, vault).db.tasks.size)
    }

    @Test
    fun fileOfTheFirstApp() {
        val text = """{"rows":{"groups":[],"lists":[{"id":"d","name":"Tasks","is_default":true,"updated_at":1,"position":0}],"steps":[],
            "tasks":[{"id":"t","list_id":"d","title":"Old","updated_at":5,"position":-1.5,"reminder_at":1766620800000}]},
            "dirty":{"tasks":["t"]},"rev":7,"server":"https://s","username":"lev","token":"x","settings":{"lang":"ru"}}"""
        val db = Database.decode(text)!!
        assertEquals("Old", db.tasks.single().title)
        assertTrue(db.signedIn && db.main.cursor.isEmpty() && db.pending == 2) // everything is compared with the server
        assertEquals("ru", db.settings["lang"].string)
        assertNull(Database.decode("{"))
        assertNotNull(Database.decode(db.encode()))
        assertFalse(db.tasks.single().isDone)
    }
}
