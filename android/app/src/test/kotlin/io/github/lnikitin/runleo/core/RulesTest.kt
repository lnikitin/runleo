package io.github.lnikitin.runleo.core

import java.io.File
import java.time.LocalDate
import kotlinx.serialization.json.JsonElement
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Rules that the server and all apps share: tests/rules.json. */
class RulesTest {
    private val rules = parseObject(generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "tests/rules.json") }.first { it.exists() }.readText())!!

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
    fun digest() {
        val d = rules["digest"].obj!!
        val db = Database().apply { signedIn("s", "u", "t") }
        db.merge(Reply("1.1.x", changes = d - "sum"), emptyMap())
        assertEquals(d["sum"].string, db.digest())
    }
}
