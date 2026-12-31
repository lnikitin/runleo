package io.github.lnikitin.asterleo.core

import java.io.File
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.serialization.json.JsonElement
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

internal fun shared(name: String) = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "tests/$name") }.first { it.exists() }.readText()

/** Without the order of the keys and of the stamps. 1 and 1.0 are the same. */
internal fun plain(r: Row): Map<String, JsonElement> = r.mapValues { (_, v) -> v.obj?.let { json(plain(it)) } ?: v.double?.let(::json) ?: v }.toSortedMap()

/** Rules that the server and all apps share: tests/rules.json. */
class RulesTest {
    private val rules = parseObject(shared("rules.json"))!!

    private fun cases(key: String) = rules[key].array!!.map { it.obj!! }
    private fun cases(part: String, key: String) = rules[part].obj!![key].array!!.map { it.obj!! }

    private fun line(v: Row) = NoteLine(
        LineKind.entries[listOf("text", "h1", "h2", "bullet", "number").indexOf(v["kind"].string)],
        v["spans"].array!!.map { it.obj!! }.map { s -> Span(s["text"].string!!, Style.entries.filterIndexed { i, _ -> "biu"[i] in s["style"].string!! }.toSet(), s["link"].string!!) },
        v["level"].long!!.toInt(), v["number"].long!!.toInt(),
    )

    @Test
    fun activity() {
        for (c in cases("activity", "happened")) {
            val old = c["old"].obj?.takeIf { !it.deleted }?.let { Before(it["is_completed"].bool == true, it["assigned_to"].string) }
            val found = happened(old, c["new"].obj!!, "me", c["since"].long!!)?.let { listOf(it.first.name.lowercase(), it.second) }
            assertEquals("$c", c["result"].array?.map { it.string }, found)
        }
        for (c in cases("activity", "worth")) assertEquals("$c", c["result"].bool, c["row"].obj!!.worthTelling("me", c["told"].long!!))
    }

    @Test
    fun identifiers() = rules["identifiers"].obj!!.forEach { (name, id) -> assertEquals(id.string, Identifiers.named(name)) }

    @Test
    fun recurrence() {
        for (c in cases("recurrence")) {
            val rule = Recurrence.parse(c["rule"].toString())!!
            val due = LocalDate.parse(c["due"].string)
            assertEquals("$c", c["next"].string, "${rule.next(due, parseDay(c["today"].string) ?: due)}")
            assertEquals(rule, Recurrence.parse(rule.encoded))
        }
        assertNull(Recurrence.parse("{"))
        assertNull(Recurrence.parse(null))
    }

    @Test
    fun importFromToDo() {
        val c = rules["todo"].obj!!
        val lists = c["lists"].array!!.map { it.obj!! }
        val data = MicrosoftToDo.convert(lists, c["home"].string!!, ZoneId.of(c["zone"].string))
        for ((table, rows) in c["rows"].obj!!) {
            val made = data.rows[Table.entries.find { it.key == table }]!!
            assertEquals(rows.array!!.map { it.obj!!["id"] }, made.map { it["id"] })
            for ((a, b) in rows.array!!.zip(made)) assertEquals(a.obj!!.toSortedMap().toString(), b.toSortedMap().toString())
        }
        assertEquals(c["look"].obj!!["recurrence"].array!!.map { it.string }, data.recurrence)
        assertEquals(c["look"].obj!!["attachments"].array!!.map { it.string }, data.attachments)
        for (x in c["again"].array!!.map { it.obj!! })
            assertEquals(x["name"].string, x["fields"].obj!!.toSortedMap().toString(), imported(Table.TASKS, x["old"].obj!!, x["new"].obj!!).toSortedMap().toString())
        val db = Database()
        db.settle()
        assertEquals(Brought(18, 0, 0, 0), db.bring(data.rows))
        assertEquals(Brought(0, 0, 18, 0), db.bring(data.rows))
        val first = db.tasks.first()
        db.delete(Table.TASKS, first.id)
        assertEquals(Brought(0, 0, 17, 1), db.bring(data.rows))
        assertNull(db.task(first.id))
        assertEquals(Brought(1, 0, 17, 0), db.bring(data.rows, restore = true))
        assertEquals(first.title, db.task(first.id)!!.title)
    }

    @Test
    fun recoveryCode() {
        for (c in cases("codes")) {
            val keys = Keys.read(c["code"].string!!)!!
            assertEquals(c["secret"].string, keys.secret.joinToString("") { "%02x".format(it) })
            assertEquals(c["code"].string, keys.recoveryCode)
            assertEquals(keys.check, Keys.read(" " + keys.qrText.lowercase().replace('0', 'o').replace('1', 'l') + "\n")!!.check)
        }
        for (wrong in rules["wrong_codes"].array!!) assertNull(Keys.read(wrong.string!!))
    }

    @Test
    fun encryption() {
        val c = rules["encryption"].obj!!
        val keys = Keys(c["secret"].string!!.chunked(2).map { it.toInt(16).toByte() }.toByteArray())
        assertEquals(c["check"].string, keys.check)
        for ((i, r) in c["rows"].array!!.map { it.obj!! }.withIndex()) {
            val table = Table.entries.find { it.key == r["table"].string }!!
            val row = r["row"].obj!!
            assertEquals(r["name"].string, keys.name(table, row["id"].string!!))
            assertEquals(table to row, keys.open(r["name"].string!!, r["data"].string!!))
            assertEquals(r["data"].string, keys.seal(table, row, ByteArray(12) { (i + 1).toByte() })) // the order of the fields, too
        }
        for (f in c["foreign"].array!!) f.array!!.let { (name, data) -> assertNull(keys.open(name.string!!, data.string!!)) }
        val row = row("id" to "t", "title" to "Паспорт", "updated_at" to 1, "rev" to 7, "base" to row("note" to "private"))
        val name = keys.name(Table.TASKS, "t")
        assertEquals(Table.TASKS to row - "rev" - "base", keys.open(name, keys.seal(Table.TASKS, row)))
        assertNotEquals(keys.seal(Table.TASKS, row), keys.seal(Table.TASKS, row))
        assertNull(Keys.new().open(name, keys.seal(Table.TASKS, row)))
    }

    /** What the operator has signed, and rows that a newer app has sealed */
    @Test
    fun signedMessages() {
        val signed = rules["signed"].obj!!
        val keys = signed["keys"].array!!.map { it.string!! }
        for (x in signed["moved"].array!!.map { it.obj!! }) {
            val expected = x["result"].array?.let { it[0].string!! to it[1].long!! }
            assertEquals("$x", expected, moved(x["line"].string!!, keys, x["here"].string!!, x["number"].long!!))
        }
        assertEquals(null, moved(signed["moved"].array!![0].obj!!["line"].string!!, emptyList(), "https://api.old.example", 0))
        for (x in rules["newer"].array!!.map { it.array!! }) assertEquals("$x", x[1].bool, Keys.isNewer(x[0].string!!))
        val built = Service.read(File(generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "design/service.json").exists() }, "design/service.json").readText())
        built.keys.forEach { assertTrue(Pocket.point(it) != null) }
        assertTrue(built.store.startsWith("https://play.google.com/") && built.files.startsWith("https://github.com/"))
    }

    @Test
    fun merge() {
        for (c in cases("merge")) {
            val merged = mergeRows(c["local"].obj!!, c["remote"].obj!!, c["linear"].bool == true, c["copied"].bool == true)
            assertEquals(c["name"].string, plain(c["result"].obj!!), plain(merged))
        }
    }

    @Test
    fun notes() {
        for (c in cases("notes")) assertEquals("$c", c["result"].string, mergeText(c["base"].string!!, c["ours"].string!!, c["theirs"].string!!))
        val people = listOf("Анна Петрова", "Lev", "Петя", "anna").map { Person(it, it) }
        for (c in cases("marks", "read")) {
            val lines = c["lines"].array!!.map { line(it.obj!!) }
            assertEquals("$c", lines, readNote(c["note"].string!!))
            assertEquals("$c", c["plain"].string, plainNote(c["note"].string!!))
            assertEquals("$c", c["again"].string, writeNote(lines))
        }
        for (c in cases("marks", "write")) assertEquals("$c", c["note"].string, writeNote(c["lines"].array!!.map { line(it.obj!!) }))
        for (c in cases("marks", "edited")) assertEquals("$c", c["result"].string, editedNote(c["note"].string!!, c["lines"].array!!.map { line(it.obj!!) }))
        for (c in cases("marks", "received")) {
            val (title, text, address) = c["given"].array!!.map { it.string!! }
            assertEquals("$c", c["result"].array!!.map { it.string }, received(title, text, address).toList())
        }
        for (c in cases("marks", "pages")) assertEquals("$c", c["note"].string, writeNote(noteOfPage(c["page"].string!!)))
        for (c in cases("mentions")) {
            val wanted = c["result"].array?.let { (rest, who) -> rest.string to who.array!!.map { it.string } }
            assertEquals("$c", wanted, mention(c["text"].string!!, people)?.let { (rest, who) -> rest to who.map { it.name } })
        }
        for (c in cases("tones")) assertEquals("$c", c["result"].array!!.map { it.long!!.toInt() }, tones(c["members"].array!!.map { it.string!! }))
        for (c in cases("joined")) assertEquals("$c", c["result"].string, joinText(c["a"].string!!, c["b"].string!!))
        for (c in cases("versions")) assertEquals(c["mark"].string, row("note" to c["note"], "updated_at" to c["at"]).version)
    }

    /** How files are sealed and named, and which fields of a row are files */
    @Test
    fun files() {
        val c = rules["files"].obj!!
        val whole = ByteArray((1 shl 20) + 5) { (it.toLong() * it % 251).toByte() }
        for (x in c["parts"].array!!.map { it.obj!! }) {
            val (size, part) = x["size"].long!! to x["part"].long!!.toInt()
            val f = Attachment(c["id"].string!!, "", size, Base64.getUrlEncoder().withoutPadding().encodeToString(unhex(c["key"].string!!)), 0)
            val text = whole.copyOfRange(minOf(part shl 20, size.toInt()), minOf(part + 1 shl 20, size.toInt()))
            val sealed = f.seal(part, text, unhex(c["nonce"].string!!)!!)
            assertEquals(listOf(x["length"].long, x["sealed"].long, x["sha256"].string), listOf(f.length, sealed.size.toLong(), sha256(sealed).hex()))
            assertArrayEquals(text, f.open(part, sealed))
            for (wrong in listOf(f.open(part + 1, sealed), f.open(part, sealed.copyOfRange(1, sealed.size)), f.copy(size = size + (1 shl 15)).open(part, sealed), f.open(0, ByteArray(0)))) assertNull(wrong)
        }
        for (x in c["imported"].array!!.map { it.obj!! }) assertEquals(x["id"].string to x["key"].string, Keys(unhex(x["secret"].string!!)!!).file(x["source"].string!!))
        val row = c["row"].obj!!
        assertEquals(c["files"].array!!.map { plain(it.obj!!) }, row.files.map { plain(it.row() + row("id" to it.id)) })
        assertEquals(c["needed"].array!!.map { it.string }, row.needed)
        assertEquals(plain(c["wire"].array!![1].obj!!), plain(row.wire()))
        val deleted = row + row("deleted" to true)
        assertEquals(plain(c["wire"].array!![0].obj!!) to emptyList<String>(), plain(deleted.wire()) to deleted.needed)
        for ((name, wanted) in c["names"].array!!.map { it.array!! }) assertEquals(wanted.string, fileName(name.string!!))
        for ((size, text, unit) in c["sizes"].array!!.map { it.array!! }) assertEquals(text.string to (unit.string == "MB"), sizeText(size.long!!))
    }

    @Test
    fun digest() {
        val c = rules["digest"].obj!!
        val db = Database()
        val keys = Keys.new()
        db.merge(null, Reply("1.1.x", damaged = c["items"].array!!.associate { it.obj!!["id"].string!! to it.obj!!["rev"].long!! }), emptyMap(), keys)
        assertEquals(c["sum"].string, db.main.digest(keys))
    }

    @Test
    fun protection() = rules["protected"].array!!.forEach { assertEquals("$it", it.array!![1].bool, Api.isProtected(it.array!![0].string!!)) }

    /** Even a server that means harm cannot undo what a device has seen. */
    @Test
    fun anOldVersionDoesNotComeBack() {
        val known = rules["rollback"].obj!!["known"].obj!!
        val db = Database()
        db.merge(null, Reply("5.5.x", items = listOf(Table.TASKS to known + row("rev" to 5))), emptyMap(), anyKeys)
        assertEquals(0, db.pending)
        db.merge(null, Reply("6.6.x", items = listOf(Table.TASKS to rules["rollback"].obj!!["older"].obj!! + row("rev" to 6))), emptyMap(), anyKeys)
        val now = db.tasks.single().row
        assertEquals(plain(known), plain(now.wire()))
        assertEquals(listOf(6L, 1L), listOf(now.rev, db.pending.toLong()))
        db.setClock(Long.MAX_VALUE, 0)
        assertEquals(4_102_444_800_000.0, (db.time() + db.clock).toDouble(), 10_000.0)
    }

    /** What a device did in the simulations of server/tests/test_model.py, step by step. */
    @Test
    fun histories() {
        fun table(key: JsonElement?) = Table.entries.find { it.key == key.string }!!
        for (history in parseObject("{\"all\":${shared("histories.json")}}")!!["all"].array!!.map { it.obj!! }) {
            val db = Database().apply { signedIn("s", "u", "t") }
            val sent = HashMap<Int, Changes>()
            history["steps"].array!!.map { it.obj!! }.forEachIndexed { i, step ->
                val place = "history ${history["seed"]}, step $i"
                val fields = step["fields"].obj.orEmpty()
                db.time = { step["at"].long!! }
                step["add"].array?.let { (t, id) -> db.add(null, table(t), id.string!!, fields) }
                step["edit"].array?.let { (t, id) -> db.edit(table(t), id.string!!, *fields.toList().toTypedArray()) }
                step["note"].string?.let { db.setNote(it, step["text"].string!!, step["start"].string!!) }
                step["send"].obj?.let { request ->
                    assertEquals(place, request["cursor"].string, db.main.cursor)
                    val mine = db.outgoing(null)
                    sent[i] = mine
                    val expected = request["items"].array!!.map { it.array!! }.associate { (t, rev, r) -> (table(t) to r.obj!!["id"].string) to (rev.long to plain(r.obj!!)) }
                    assertEquals(place, expected, mine.flatMap { (t, rows) -> rows.map { (t to it["id"].string) to (maxOf(it.rev, 0) to plain(it.wire())) } }.toMap())
                }
                step["take"].long?.let { number ->
                    val r = step["reply"].obj!!
                    db.merge(null, Reply(
                        r["cursor"].string!!, r["more"].bool!!, r["reset"].bool!!, r["now"].long!!, r["copy"].long!!,
                        r["accepted"].array!!.associate { it.array!!.let { (t, id, rev) -> RowId(table(t), id.string!!) to rev.long!! } },
                        r["items"].array!!.map { it.array!!.let { (t, rev, row) -> table(t) to row.obj!! + row("rev" to rev) } },
                    ), sent.getValue(number.toInt()), anyKeys)
                    db.setClock(r["now"].long!!, history["steps"].array!![number.toInt()].obj!!["at"].long!!)
                }
                if ("settle" in step) db.settle()
                for ((t, rows) in step["rows"].obj.orEmpty()) for ((id, expected) in rows.obj!!) {
                    assertEquals("$place, $t $id", plain(expected.obj!!), plain(db.main.row(table(json(t)), id)!!))
                }
                step["pending"].long?.let { assertEquals(place, it, db.pending.toLong()) }
            }
        }
    }
}
