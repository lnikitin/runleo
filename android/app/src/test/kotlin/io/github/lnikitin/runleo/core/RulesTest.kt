package io.github.lnikitin.runleo.core

import java.io.File
import java.time.LocalDate
import kotlinx.serialization.json.JsonElement
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Rules that the server and all apps share: tests/rules.json. */
class RulesTest {
    private fun shared(name: String) = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "tests/$name") }.first { it.exists() }.readText()
    private val rules = parseObject(shared("rules.json"))!!

    private fun cases(key: String) = rules[key].array!!.map { it.obj!! }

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

    /** Without the order of the keys and of the stamps. */
    private fun plain(r: Row): Map<String, JsonElement> = r.toSortedMap()

    @Test
    fun merge() {
        for (c in cases("merge")) {
            val (a, b, result) = listOf("a", "b", "result").map { c[it].obj!! }
            for ((local, remote) in listOf(a to b, b to a)) {
                val merged = mergeRows(local, remote)
                // The text of a deleted row that comes from the server is empty and stays empty.
                val expected = if (result["deleted"].bool == true && merged["title"].string == "") result + row("title" to "") else result
                assertEquals(c["name"].string, plain(expected), plain(merged))
            }
        }
    }

    @Test
    fun unsent() {
        for (c in cases("unsent")) {
            val remote = c["remote"].obj!!
            assertEquals(c["name"].string, plain(c["result"].obj ?: remote), plain(mergeRows(c["local"].obj!!, remote)))
        }
    }

    @Test
    fun digest() {
        val d = rules["digest"].obj!!
        val db = Database().apply { signedIn("s", "u", "t") }
        db.merge(Reply("1.1.x", changes = d - "sum"), emptyMap())
        assertEquals(d["sum"].string, db.digest())
    }

    /** What a device did in the simulations of server/tests/test_model.py, step by step. */
    @Test
    fun histories() {
        fun same(expected: Row, actual: Row, place: String) = assertEquals(place, plain(expected), plain(actual))
        for (history in parseObject("{\"all\":${shared("histories.json")}}")!!["all"].array!!.map { it.obj!! }) {
            val db = Database().apply { signedIn("s", "u", "t") }
            val sent = HashMap<Int, Changes>()
            var reading = false
            history["steps"].array!!.map { it.obj!! }.forEachIndexed { i, step ->
                val place = "history ${history["seed"]}, step $i"
                val fields = step["fields"].obj.orEmpty()
                db.time = { step["at"].long!! }
                step["add"].string?.let { db.add(Table.TASKS, it, fields) }
                step["edit"].string?.let { db.edit(Table.TASKS, it, *fields.toList().toTypedArray()) }
                step["note"].string?.let { db.setNote(it, step["text"].string!!, step["start"].string!!) }
                step["send"].obj?.let { request ->
                    assertEquals(place, request["cursor"].string, db.cursor)
                    if (db.cursor.isEmpty()) reading = true
                    val mine = if (reading) emptyMap() else db.outgoing()
                    sent[i] = mine
                    for (t in listOf(Table.LISTS, Table.TASKS)) {
                        val expected = request["changes"].obj!![t.key].array.orEmpty().map { it.obj!! }.sortedBy { it["id"].string }
                        val actual = mine[t].orEmpty().sortedBy { it["id"].string }
                        assertEquals(place, expected.map { it["id"] }, actual.map { it["id"] })
                        expected.zip(actual).forEach { (a, b) -> same(a, b, place) }
                    }
                }
                step["take"].long?.let { number ->
                    val r = step["reply"].obj!!
                    val reply = Reply(r["cursor"].string!!, r["more"].bool!!, r["reset"].bool!!, r["changes"].obj!!, now = r["now"].long!!)
                    db.merge(reply, sent.getValue(number.toInt()))
                    db.setClock(reply.now)
                    reading = reply.more && (reading || reply.reset)
                    for ((id, expected) in step["rows"].obj!!) same(expected.obj!!, db.row(Table.TASKS, id)!!, "$place, task $id")
                    assertEquals(place, step["pending"].long, db.pending.toLong())
                }
            }
        }
    }
}
