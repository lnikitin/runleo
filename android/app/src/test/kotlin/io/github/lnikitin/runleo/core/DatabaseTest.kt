package io.github.lnikitin.runleo.core

import java.io.File
import java.nio.file.Files
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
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
    merge(Reply("1.1.x", changes = row("lists" to listOf(home))), emptyMap())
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

    private fun Database.answer(vararg tasks: Row, sent: Changes = emptyMap(), reset: Boolean = false) =
        merge(Reply("9.9.x", reset = reset, changes = row("tasks" to tasks.toList())), sent)

    @Test
    fun editDuringARequest() {
        val db = seeded()
        val id = db.addTask("Старое")!!
        db.outgoing().let { db.answer(it.getValue(Table.TASKS).single() + row("extra" to 5), sent = it) }
        val edited = db.pending
        db.edit(Table.TASKS, id, "title" to "Первое")
        val sent = db.outgoing()
        db.edit(Table.TASKS, id, "title" to "Новое") // while the request is on its way
        db.answer(sent.getValue(Table.TASKS).single(), sent = sent)
        assertEquals("Новое", db.task(id)?.title)
        assertEquals(edited + 1, db.pending)
        assertEquals(json(5), db.outgoing().getValue(Table.TASKS).single()["extra"]) // unknown fields are kept
        db.outgoing().let { db.answer(it.getValue(Table.TASKS).single(), sent = it) }
        assertTrue(db.outgoing()[Table.TASKS].isNullOrEmpty())
        val before = db.pending
        db.edit(Table.TASKS, id, "title" to "Новое")
        assertEquals(before, db.pending) // nothing has changed
    }

    @Test
    fun differentFieldsOnTwoDevices() {
        val db = seeded()
        val id = db.addTask("Билеты")!!
        db.outgoing().let { db.answer(it.getValue(Table.TASKS).single(), sent = it) }
        val other = db.copy()
        db.edit(Table.TASKS, id, "is_important" to true)
        other.setDue(id, today)
        // The edit of the other device arrives first and is later than ours.
        db.answer(other.outgoing().getValue(Table.TASKS).single())
        assertTrue(db.task(id)!!.isImportant)
        assertEquals(today, db.task(id)!!.due)
        assertEquals(1, db.outgoing().getValue(Table.TASKS).size)
    }

    @Test
    fun undoOfADeletionIsAnEdit() {
        val db = seeded()
        val id = db.addTask("Билеты")!!
        db.addTask("Другая")
        db.outgoing().let { db.answer(*it.getValue(Table.TASKS).toTypedArray(), sent = it) }
        db.reorder(Table.TASKS, db.tasks, 1, 0) // the last change before the deletion is only a move
        val before = db.task(id)!!
        db.delete(Table.TASKS, id)
        val deletion = db.outgoing()
        db.answer(*deletion.getValue(Table.TASKS).toTypedArray(), sent = deletion)
        db.restore(before)
        val back = db.outgoing().getValue(Table.TASKS).single()
        assertNull(back["stamps"]) // all its fields are new, none of them is older than the deletion
        assertEquals(false, mergeRows(back, deletion.getValue(Table.TASKS).single())["deleted"].bool)
    }

    @Test
    fun refusedRowsDoNotBlockTheOthers() {
        val db = seeded()
        val bad = db.addTask("bad")!!
        val sent = db.outgoing()
        db.merge(Reply("2.2.x", rejected = setOf(bad)), sent)
        assertTrue(db.outgoing().isEmpty())
        db.addTask("good")
        assertEquals(listOf("good"), db.outgoing().getValue(Table.TASKS).map { it["title"].string })
        db.edit(Table.TASKS, bad, "title" to "better")
        assertEquals(2, db.outgoing().getValue(Table.TASKS).size)
    }

    @Test
    fun aListIsDeletedAfterItsTasks() {
        val db = seeded()
        val list = db.addList("Л")
        repeat(5) { db.addTask("$it", list) }
        db.outgoing().let { s -> db.merge(Reply("9.9.x", changes = row(*s.map { (t, r) -> t.key to r }.toTypedArray())), s) }
        db.deleteList(list)
        assertNull(db.outgoing(limit = 5)[Table.LISTS])
        assertEquals(1, db.outgoing(limit = 6).getValue(Table.LISTS).size)
    }

    @Test
    fun deviceClock() {
        val db = seeded()
        db.time = { 1_000_000 }
        db.setClock(9_000_000)
        val id = db.addTask("Т")!!
        assertEquals(9_000_000, db.task(id)!!.updated)
        db.setClock(1_000_500)
        assertEquals(0, db.clock)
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
        assertTrue(db.tasks.isEmpty() && db.cursor.isEmpty() && db.pending == 0)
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
        assertEquals(Identifiers.named("home/myday"), db.outgoing().getValue(Table.VIEWS).single()["id"].string)
    }

    @Test
    fun addresses() {
        assertEquals("https://todo.example.com", Api.normalize(" todo.example.com// "))
        assertEquals("http://192.168.1.10:8080", Api.normalize("http://192.168.1.10:8080"))
    }

    @Test
    fun file() {
        val folder = Files.createTempDirectory("runleo").toFile()
        val a = Storage(folder)
        a.edit { signedIn("https://s", "lev", "t") }
        a.edit { merge(Reply("1.1.x", changes = row("lists" to listOf(row("id" to "home", "is_default" to true, "updated_at" to 1)))), emptyMap()) }
        assertTrue(a.save())
        val id = a.edit { addTask("Из файла", due = today) }!!
        val snapshot = a.db
        val pool = Executors.newFixedThreadPool(4)
        repeat(40) { n -> pool.execute { a.edit { addTask("$n") }; a.save() } }
        pool.shutdown()
        assertTrue(pool.awaitTermination(20, TimeUnit.SECONDS))
        assertEquals(1, snapshot.tasks.size) // what a screen is reading does not change
        a.save()
        val b = Storage(folder).db
        assertEquals(41, b.tasks.size)
        assertEquals(a.db.task(id), b.task(id))
        assertEquals(41, b.pending)
        assertEquals("1.1.x", b.cursor)
        a.edit { set("x", 1) }
        a.save()
        File(folder, "runleo.json").writeText("{") // a damaged file: the previous copy is used
        assertEquals(41, Storage(folder).db.tasks.size)
    }

    @Test
    fun fileOfTheFirstApp() {
        val text = """{"rows":{"groups":[],"lists":[{"id":"d","name":"Tasks","is_default":true,"updated_at":1,"position":0}],"steps":[],
            "tasks":[{"id":"t","list_id":"d","title":"Old","updated_at":5,"position":-1.5,"reminder_at":1766620800000}]},
            "dirty":{"tasks":["t"]},"rev":7,"server":"https://s","username":"lev","token":"x","settings":{"lang":"ru"}}"""
        val db = Database.decode(text)!!
        assertEquals("Old", db.tasks.single().title)
        assertTrue(db.signedIn && db.cursor.isEmpty() && db.pending == 1)
        assertEquals("ru", db.settings["lang"].string)
        assertNull(Database.decode("{"))
        assertNotNull(Database.decode(db.encode()))
        assertFalse(db.tasks.single().isDone)
    }
}
