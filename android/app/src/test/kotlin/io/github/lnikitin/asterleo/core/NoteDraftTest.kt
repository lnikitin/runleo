package io.github.lnikitin.asterleo.core

import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NoteDraftTest {
    /** Types into the draft at the cursor. */
    private fun NoteDraft.type(s: String, typing: Set<Style>? = null) = s.fold(this) { d, c -> d.typed(d.text.replaceRange(d.from, d.to, "$c"), d.from + 1, d.from + 1, typing) }
    private fun NoteDraft.back() = if (from < to) typed(text.removeRange(from, to), from, from) else (if (text[from - 1].isLowSurrogate()) 2 else 1).let { typed(text.removeRange(from - it, from), from - it, from - it) }
    private fun NoteDraft.choose(from: Int, to: Int) = NoteDraft(text, runs, from, to)
    private fun NoteDraft.choose(s: String) = choose(text.indexOf(s), text.indexOf(s) + s.length)

    @Test
    fun typing() {
        val d = NoteDraft.of("").type("План на ").type("неделю", setOf(Style.BOLD)).type(", см. www.a.b", emptySet()).type("\n- хлеб\n2 * 3\n")
        assertEquals("План на **неделю**, см. www.a.b\n- хлеб\n- 2 * 3\n- ", d.note(""))
        assertEquals("План на неделю, см. www.a.b\n• хлеб\n• 2 * 3\nконец", d.type("\nконец").text) // an empty item ends the list
        assertEquals("1. раз\n2. два\n", NoteDraft.of("").type("1. раз\nдва\n").back().text)
        assertEquals("• a\nb", NoteDraft.of("- a\n- b").choose(6, 6).back().text) // the bullet goes as a whole
    }

    @Test
    fun buttons() {
        val d = NoteDraft.of("один два три\nещё").choose("два")
        assertEquals("один **два** три\nещё", d.toggle(Style.BOLD).note("один два три\nещё"))
        assertEquals("один два три\nещё", d.toggle(Style.BOLD).toggle(Style.BOLD).note(""))
        assertEquals("один [два](https://a.b) три\nещё", d.link("https://a.b").note(""))
        assertEquals("# один два три\nещё", d.become(LineKind.HEADING).note(""))
        assertEquals("один два три\nещё", d.become(LineKind.SUBHEADING).become(LineKind.TEXT).note(""))
        val all = d.choose(0, d.text.length)
        assertEquals("1. один два три\n2. ещё", all.toggleList(LineKind.NUMBER).note(""))
        assertEquals("- один два три\n- ещё", all.toggleList(LineKind.NUMBER).toggleList(LineKind.BULLET).note(""))
        assertEquals("один два три\nещё", all.toggleList(LineKind.BULLET).toggleList(LineKind.BULLET).note(""))
        assertEquals("## один два три\n## ещё", all.toggleList(LineKind.BULLET).become(LineKind.SUBHEADING).note(""))
        // A new line after a heading is no heading, and a heading can be broken into two.
        assertEquals("# a\nb", NoteDraft.of("# a").type("\nb").note(""))
        // An address is a link by itself, also after it has been changed.
        assertEquals("https://a.b/xc", NoteDraft.of("https://a.b/c").run { choose(12, 12) }.type("x").note(""))
        assertEquals("https://a.b", NoteDraft.of("https://a.b").link)
        assertEquals("[ab](https://c.d) e", NoteDraft.of("[ab](https://a.b) e").choose(1, 1).link("https://c.d").note(""))
        assertEquals("a https://c.d", NoteDraft.of("a ").link("https://c.d").note(""))
        assertEquals("ab e", NoteDraft.of("[ab](https://a.b) e").choose(1, 1).link("").note(""))
        assertEquals("[a](https://b.c)d", NoteDraft.of("[a](https://b.c)").type("d").note(""))
    }

    @Test
    fun following() {
        fun at(old: String, i: Int, new: String) = NoteDraft.of(old).choose(i, i).follow(new).from
        assertEquals(3, at("one two", 3, "one three"))
        assertEquals(9, at("one two", 7, "zero one two").let { it - 3 })
        assertEquals(0, at("one", 2, "two"))
    }

    /** Whatever happens, the text is what the field has, and the note says the same. */
    @Test
    fun addressesEndWithTheLine() {
        assertEquals(listOf(4..30, 38..47), addresses("см. https://example.com/seats_1\nместо www.uzr.uz\nи"))
    }

    @Test
    fun anything() {
        val r = Random(3)
        val bits = listOf("a", "б ", "\n", "* ", "- ", "1. ", "• ", "**", "🙂", "https://a.b", "# ", " ", "x")
        repeat(3000) {
            val start = List(r.nextInt(8)) { bits.random(r) }.joinToString("")
            var d = NoteDraft.of(start)
            assertEquals(start, d.note(start))
            repeat(r.nextInt(1, 12)) {
                fun whole(i: Int) = if (i < d.text.length && d.text[i].isLowSurrogate()) i - 1 else i
                val a = whole(r.nextInt(d.text.length + 1))
                val b = maxOf(a, whole(r.nextInt(a, d.text.length + 1)))
                d = when (r.nextInt(10)) {
                    0 -> d.choose(a, b).toggle(Style.entries.random(r))
                    1 -> d.choose(a, b).become(listOf(LineKind.TEXT, LineKind.HEADING, LineKind.SUBHEADING).random(r))
                    2 -> d.choose(a, b).toggleList(listOf(LineKind.BULLET, LineKind.NUMBER).random(r))
                    3 -> d.choose(a, b).link("https://x.y")
                    4 -> if (b == 0) d else d.choose(a, b).let { if (a == 0 && b == 0) it else if (a < b || a > 0) it.back() else it }
                    5 -> d.follow(List(r.nextInt(8)) { bits.random(r) }.joinToString(""))
                    else -> d.choose(a, b).run { bits.random(r).let { typed(text.replaceRange(from, to, it), from + it.length, from + it.length) } }
                }
                assertEquals(d.text.length, d.runs.lastOrNull()?.end ?: 0)
                assertTrue(d.from in 0..d.to && d.to <= d.text.length)
            }
            val note = d.note(start)
            // Only the invisible sign, the ends of strange lists and the width of tabs may differ.
            assertEquals(d.text, plainNote(note))
            assertEquals(note, NoteDraft.of(note).note(note))
        }
    }
}
