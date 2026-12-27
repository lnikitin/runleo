package io.github.lnikitin.asterleo.core

/** How a character of a [NoteDraft] looks. [kind] is that of its whole line: text or a heading. */
data class Ink(val styles: Set<Style> = emptySet(), val link: String = "", val kind: LineKind = LineKind.TEXT)

/** Characters that look the same, up to [end] */
data class Stretch(val end: Int, val ink: Ink)

/**
 * A note while it is edited: the text as the user sees it, with bullets and numbers, and how its characters look. Every change
 * gives a new draft with the new places of the selection, [from] and [to].
 */
class NoteDraft(val text: String, val runs: List<Stretch>, val from: Int = 0, val to: Int = from) {
    fun inkAt(i: Int): Ink = runs.find { i < it.end }?.ink ?: Ink()

    private fun inks(): MutableList<Ink> = ArrayList<Ink>(text.length).apply { for (p in runs) while (size < p.end) add(p.ink) }

    private fun lineStart(i: Int) = text.lastIndexOf('\n', i - 1) + 1
    private fun lineEnd(i: Int) = text.indexOf('\n', i).let { if (it < 0) text.length else it }

    /** The beginnings of the lines that are at least partly chosen */
    private fun chosen(): List<Int> = buildList {
        var i = lineStart(from)
        while (true) {
            add(i)
            i = lineEnd(i) + 1
            if (i > maxOf(from, to - 1)) break
        }
    }

    // What the user types

    /** The field has [new] in it. What is typed looks like the text before it, or as [typing] says. */
    fun typed(new: String, from: Int, to: Int, typing: Set<Style>? = null): NoteDraft {
        if (new == text) return NoteDraft(text, runs, from, to)
        // The end of what has changed is where the cursor is.
        val tail = minOf(new.length - to.coerceIn(0, new.length), text.length)
        var after = 0
        while (after < tail && new[new.length - 1 - after] == text[text.length - 1 - after]) after++
        var before = 0
        while (before < minOf(new.length, text.length) - after && new[before] == text[before]) before++
        val added = new.substring(before, new.length - after)
        val gone = text.length - after - before
        val old = inks()
        val left = old.getOrNull(before - 1).takeIf { before > 0 && text[before - 1] != '\n' }
        val right = old.getOrNull(before + gone).takeIf { before + gone < text.length }
        val base = left ?: right ?: Ink()
        val ink = base.copy(styles = typing ?: left?.styles ?: emptySet(), link = if (left != null && left.link == right?.link) left.link else "")
        val inks = old.apply {
            subList(before, before + gone).clear()
            addAll(before, List(added.length) { ink })
        }
        val draft = NoteDraft(new, joined(inks), from, to)
        return when {
            added == "\n" && gone == 0 -> draft.goesOn(before)
            gone == 1 && added.isEmpty() -> draft.withoutPrefix(before, this)
            added == " " && gone == 0 -> draft.beginsList(before)
            else -> draft
        }.settled()
    }

    /** After the end of an item comes the next one, and after an empty one the list is over. */
    private fun goesOn(at: Int): NoteDraft {
        val start = lineStart(at)
        val line = text.substring(start, at)
        val prefix = PREFIX.find(line)?.value ?: return this
        if (line.length == prefix.length) return replaced(start, at + 1, "")
        val number = prefix.trim().removeSuffix(".").toIntOrNull()
        return replaced(at + 1, at + 1, if (number == null) prefix else prefix.replace("$number", "${number + 1}"))
    }

    /** Deleting the space after a bullet deletes the bullet. */
    private fun withoutPrefix(at: Int, before: NoteDraft): NoteDraft {
        val start = lineStart(at)
        val prefix = PREFIX.find(before.text.substring(start, before.lineEnd(start)))?.value ?: return this
        return if (at == start + prefix.length - 1) replaced(start, at, "") else this
    }

    private fun beginsList(at: Int): NoteDraft {
        val start = lineStart(at)
        return if (text.substring(start, at).trim(' ') in setOf("-", "*")) replaced(at - 1, at, "•") else this
    }

    private fun replaced(from: Int, to: Int, new: String): NoteDraft {
        val inks = inks()
        val ink = Ink(kind = inks.getOrNull(from)?.kind ?: LineKind.TEXT)
        inks.subList(from, to).clear()
        inks.addAll(from, List(new.length) { ink })
        fun moved(i: Int) = if (i >= to) i + new.length - (to - from) else minOf(i, from + new.length)
        return NoteDraft(text.replaceRange(from, to, new), joined(inks), moved(this.from), moved(this.to))
    }

    private fun isInside(i: Int) = i > 0 && i < text.length && text[i].isLowSurrogate() && text[i - 1].isHighSurrogate()

    /** A line is a heading as a whole, and there are neither headings in lists nor formatted bullets. */
    private fun settled(): NoteDraft {
        val inks = inks()
        var start = 0
        while (start < text.length) {
            val end = lineEnd(start)
            val prefix = PREFIX.find(text.substring(start, end))?.value?.length ?: 0
            // What comes after the end of a heading is no heading, unless it was one before.
            val kind = if (prefix > 0 || start == end) LineKind.TEXT else inks[start].kind
            for (i in start until minOf(end + 1, text.length)) {
                // An emoji of two characters looks the same as a whole.
                val new = if (isInside(i)) inks[i - 1] else if (i < start + prefix || i == end) Ink(kind = kind) else inks[i].copy(kind = kind)
                if (inks[i] != new) inks[i] = new
            }
            start = end + 1
        }
        return NoteDraft(text, joined(inks), from, to)
    }

    // The buttons

    /** All that is chosen has this style. */
    fun has(style: Style) = from < to && (from until to).all { text[it] == '\n' || style in inkAt(it).styles }
    val kind get() = if (from >= text.length || lineStart(from) == lineEnd(from)) LineKind.TEXT else inkAt(lineStart(from)).kind
    private fun prefixAt(start: Int) = PREFIX.find(text.substring(start, lineEnd(start)))?.value.orEmpty()
    val list get() = prefixAt(lineStart(from)).let { if (it.isEmpty()) null else if ('•' in it) LineKind.BULLET else LineKind.NUMBER }

    private fun inked(from: Int, to: Int, change: (Ink) -> Ink) = NoteDraft(text, joined(inks().apply { for (i in from until to) this[i] = change(this[i]) }), this.from, this.to).settled()

    fun toggle(style: Style): NoteDraft = has(style).let { on -> inked(from, to) { it.copy(styles = if (on) it.styles - style else it.styles + style) } }

    /** The link that is chosen or where the cursor is: its place and its address */
    private fun around(): Pair<IntRange, String>? {
        val inks = inks()
        val at = listOf(from, from - 1).find { i -> inks.getOrNull(i)?.link.orEmpty().isNotEmpty() }
        if (at == null) return addresses(text).find { from in it.first..it.last + 1 }?.let { it to text.substring(it) }
        val link = inks[at].link
        return (at downTo 0).takeWhile { inks[it].link == link }.last()..(at until text.length).takeWhile { inks[it].link == link }.last() to link
    }
    val link get() = if (from == to) around()?.second.orEmpty() else inkAt(from).link

    /** What is chosen, or the link where the cursor is, gets this address. If there is neither, the address itself is written. */
    fun link(address: String): NoteDraft {
        val place = if (from < to) from until to else around()?.first
        if (place != null) return inked(place.first, place.last + 1) { it.copy(link = address) }
        val text = text.replaceRange(from, to, address)
        return typed(text, from + address.length, from + address.length)
    }

    /** The same draft of a note that has become [note] on another device. The cursor stays where it is. */
    fun follow(note: String): NoteDraft {
        val new = of(note)
        val same = text.commonPrefixWith(new.text).length
        val tail = text.commonSuffixWith(new.text).length
        fun moved(i: Int) = if (i <= same) i else if (text.length - i <= tail) maxOf(new.text.length - (text.length - i), same) else minOf(same, new.text.length)
        fun whole(i: Int) = if (new.isInside(i)) i - 1 else i
        return NoteDraft(new.text, new.runs, whole(moved(from)), whole(maxOf(moved(from), moved(to))))
    }

    /** Text, a heading or a smaller one */
    fun become(kind: LineKind): NoteDraft {
        val plain = if (kind == LineKind.TEXT) this else toggleList(null)
        return plain.chosen().fold(plain) { d, start -> NoteDraft(d.text, joined(d.inks().apply { for (i in start until minOf(d.lineEnd(start) + 1, d.text.length)) this[i] = this[i].copy(kind = kind) }), d.from, d.to) }.settled()
    }

    /** Makes a list of the chosen lines, or none if they are such a list already. */
    fun toggleList(kind: LineKind?): NoteDraft {
        val new = kind.takeIf { it != list }
        var draft = this
        chosen().withIndex().reversed().forEach { (n, start) ->
            val prefix = draft.prefixAt(start)
            val level = prefix.takeWhile { it == ' ' }
            draft = draft.replaced(start, start + prefix.length, when (new) {
                LineKind.BULLET -> "$level• "
                LineKind.NUMBER -> "$level${n + 1}. "
                else -> ""
            })
        }
        return draft.settled()
    }

    // The note

    fun lines(): List<NoteLine> {
        var start = 0
        return text.split("\n").map { line ->
            val prefix = PREFIX.find(line)?.value.orEmpty()
            val spans = ArrayList<Span>()
            var i = start + prefix.length
            val end = start + line.length
            while (i < end) {
                val run = runs.first { i < it.end }
                val to = minOf(run.end, end)
                spans += Span(text.substring(i, to), run.ink.styles, run.ink.link)
                i = to
            }
            val level = prefix.takeWhile { it == ' ' }.length / 2
            val made = when {
                prefix.isEmpty() -> NoteLine(if (line.isEmpty()) LineKind.TEXT else inkAt(start).kind, spans)
                '•' in prefix -> NoteLine(LineKind.BULLET, spans, level)
                else -> NoteLine(LineKind.NUMBER, spans, level, prefix.trim().removeSuffix(".").toInt())
            }
            start = end + 1
            made.withLinks()
        }
    }

    /** The note that this draft of [note] has become. A note that nobody has touched stays exactly as it was. */
    fun note(note: String): String = if (same(of(note))) note else editedNote(note, lines())

    private fun same(other: NoteDraft) = text == other.text && runs == other.runs

    companion object {
        private val PREFIX = Regex("^(?:  ){0,5}(?:• |[1-9][0-9]{0,3}\\. )")

        fun of(note: String): NoteDraft {
            val text = StringBuilder()
            val inks = ArrayList<Ink>()
            readNote(note).forEachIndexed { i, line ->
                val kind = if (line.kind == LineKind.HEADING || line.kind == LineKind.SUBHEADING) line.kind else LineKind.TEXT
                fun put(s: String, ink: Ink) { text.append(s); repeat(s.length) { inks += ink } }
                if (i > 0) put("\n", Ink())
                put(line.prefix, Ink())
                for (s in line.spans) put(s.text, Ink(s.styles, if (s.isBare) "" else s.link, kind)) // it is a link as long as it is an address
            }
            return NoteDraft("$text", joined(inks), text.length).settled()
        }

        private fun joined(inks: List<Ink>): List<Stretch> = buildList {
            inks.forEachIndexed { i, ink -> if (i + 1 == inks.size || inks[i + 1] != ink) add(Stretch(i + 1, ink)) }
        }
    }
}
