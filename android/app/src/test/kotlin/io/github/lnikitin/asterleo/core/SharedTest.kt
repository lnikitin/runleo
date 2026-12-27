package io.github.lnikitin.asterleo.core

import java.nio.file.Files
import kotlinx.serialization.json.JsonElement
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Shared lists: the links and envelopes of tests/rules.json and the histories of tests/shared.json. */
class SharedTest {
    private val rules = parseObject(shared("rules.json"))!!["shared"].obj!!
    private fun cases(name: String) = rules[name].array!!
    private fun keys(secret: JsonElement?) = Keys(unhex(secret.string!!)!!)

    @Test
    fun links() {
        for (c in cases("words").map { it.obj!! }) assertEquals(c["word"].string, keys(c["secret"]).word)
        for (c in cases("links").map { it.obj!! }) {
            val secret = keys(c["secret"]).secret
            assertEquals(c["link"].string, Link(c["id"].string!!, secret).text(c["web"].string!!))
            val found = Link.find(c["link"].string!!)!!
            assertEquals(c["id"].string, found.list)
            assertArrayEquals(secret, found.secret)
        }
        for ((text, found) in cases("found").map { it.array!! }) assertEquals(text.string, found.bool, Link.find(text.string!!) != null)
        for (c in cases("names").map { it.obj!! }) assertEquals(c["name"].string, keys(cases("words")[0].obj!!["secret"]).name(Table.entries.find { it.key == c["table"].string }!!, c["id"].string!!))
    }

    @Test
    fun envelopes() {
        fun open(c: Row, envelope: String) = Pocket.open(c["private"].string!!, c["public"].string!!, c["list"].string!!, c["check"].string!!, envelope)?.hex()
        for (c in cases("envelopes").map { it.obj!! }) assertEquals("$c", c["secret"].string, open(c, c["envelope"].string!!))
        val (a, b) = cases("envelopes").map { it.obj!! }
        assertEquals(a["secret"].string, open(b, Pocket.seal(a["private"].string!!, a["public"].string!!, a["list"].string!!, keys(a["secret"]))!!))
        assertNull(Pocket.seal(a["private"].string!!, "AAAA", "x", keys(a["secret"])))
        val new = Pocket.new()
        assertTrue(new.public.length == 86 && new.private.length == 43)
        assertNotNull(Pocket.seal(a["private"].string!!, new.public, "x", keys(a["secret"])))
    }

    /** What devices did in the tests of server/tests/test_spaces.py: every request, and the rows after it. */
    @Test
    fun histories() {
        val all = parseObject("{\"all\":${shared("shared.json")}}")!!["all"].array!!.map { it.obj!! }
        val known = all.flatMap { d -> d["known"].array!! + d["secret"]!! }.map(::keys).flatMap { listOf(it.check to it, it.word to it) }.toMap()
        fun table(key: String?) = Table.entries.find { it.key == key }!!
        all.forEachIndexed { n, device ->
            var time = 0L
            var place = ""
            val requests = ArrayDeque<Row>()
            val vault = MemoryVault().apply { save(unhex(device["secret"].string!!)) }
            val folder = Files.createTempDirectory("shared").toFile()
            var storage = Storage(folder, vault) { time }
            storage.edit { signedIn("https://s", "u", "t") }
            val standIn: StandIn = answer@{ path, body, word ->
                val next = requests.removeFirstOrNull() ?: throw AssertionError("$place: nobody expects $path $body")
                assertEquals(place, next["path"].string to next["word"].string, path to word)
                val sent = parseObject(json(body.orEmpty()).toString())!! // as it would travel
                val expected = next["body"].obj.orEmpty()
                assertEquals("$place, $path", expected - "items" - "envelopes", sent - "items" - "envelopes")
                assertEquals("$place, $path", expected["envelopes"].array.orEmpty().map { it.string }, sent["envelopes"].obj.orEmpty().keys.sorted())
                val rows = sent["items"].array.orEmpty().map { x ->
                    val (t, r) = known.getValue((sent["key"] ?: sent["word"]).string!!).open(x.obj!!["id"].string!!, x.obj!!["data"].string!!)!!
                    Triple(t.key, x.obj!!["rev"].long to x.obj!!["files"], plain(r))
                }
                assertEquals("$place, $path", expected["items"].array.orEmpty().map { x -> x.array!!.let { (t, rev, r) -> Triple(t.string, rev.long to x.array!!.getOrNull(3), plain(r.obj!!)) } }, rows.sortedBy { "${it.first}/${it.third["id"].string}" })
                when (val status = next["status"].long) {
                    0L -> null
                    null -> 200 to next["reply"].obj!!
                    else -> status.toInt() to emptyMap()
                }
            }
            device["steps"].array!!.map { it.obj!! }.forEachIndexed { i, step ->
                place = "${device["name"].string} (device $n), step $i, ${step["do"].string}"
                time = step["at"].long!!
                requests.addAll(step["http"].array.orEmpty().map { it.obj!! })
                if (i % 5 == 4) { // the app is closed and opened again
                    storage.save()
                    storage = Storage(folder, vault) { time }
                }
                val syncer = Syncer(storage).also { it.standIn = standIn }
                val with = step["with"].obj.orEmpty()
                val id = with["id"].string.orEmpty()
                val fields = with - "id" - "table" - "list_id" - "task_id" - "next_id"
                fun text(name: String) = with[name].string!!
                val pair = with["pair"].array?.let { (a, b) -> Pocket(a.string!!, b.string!!) }
                val failed = try {
                    when (step["do"].string) {
                        "add" -> storage.edit { add(null, table(text("table")), id, fields) }
                        "new_task" -> storage.edit { putTask(id, text("list_id"), fields) }
                        "new_step" -> storage.edit { putStep(id, text("task_id"), fields) }
                        "change" -> storage.edit { apply(table(text("table")), id, with - "id" - "table") }
                        "note" -> storage.edit { setNote(id, text("text"), text("start")) }
                        "finish" -> storage.edit { finish(id, true, time, with["next_id"].string, fields) }
                        "share" -> syncer.sharing.share(id, text("name"), keys(with["secret"]), text("member"), pair!!)
                        "join" -> Link.find(text("text"))?.let { syncer.sharing.join(it, text("name"), text("member"), pair!!) }
                        "remove" -> syncer.sharing.remove(id, with["who"].array!!.map { it.string!! }, keys(with["secret"]))
                        "leave" -> syncer.sharing.leave(id, keep = true)
                        "sync" -> syncer.sync(with["check"].bool == true)
                        else -> error(place)
                    }
                    false
                } catch (_: ApiException) { true }
                assertEquals(place, step["fails"].bool == true, failed)
                assertTrue("$place: ${requests.firstOrNull()?.get("path")} was not sent", requests.isEmpty())
                val db = storage.db
                assertEquals(place, step["stores"].array!!.map { it.string }.toSet(), db.shared.keys)
                for ((list, tables) in step["rows"].obj.orEmpty()) for ((t, rows) in tables.obj!!) for ((row, expected) in rows.obj!!) {
                    assertEquals("$place, $list $t $row", plain(expected.obj!!), db.store(list.ifEmpty { null })!!.row(table(t), row)?.let(::plain))
                }
                assertEquals(place, step["pending"].long, db.pending.toLong())
                assertEquals(place, step["locked"].array.orEmpty().map { it.string }, db.shared.filterValues { it.locked }.keys.toList())
            }
            val db = Database.decode(storage.db.encode())!!
            for ((name, mine) in listOf("tasks" to db.tasks, "lists" to db.lists, "todo" to db.steps)) assertEquals("$place, $name", device[name].array!!.map { plain(it.obj!!) }, mine.map { plain(it.row) })
            folder.deleteRecursively()
        }
    }
}
