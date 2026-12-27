package io.github.lnikitin.asterleo.core

/*
 * Notes with formatting. A note stays plain text in which a few signs stand for the formatting; server/tools/marks.py explains
 * them, and tests/rules.json checks that all cores agree.
 */

private const val JOINER = '\u2060'
private const val DEEPEST = 5
private const val LONGEST_NAME = 500
private const val LONGEST_ADDRESS = 2000
private val SCHEMES = listOf("https://", "http://", "mailto:", "tel:")

enum class LineKind { TEXT, HEADING, SUBHEADING, BULLET, NUMBER }

enum class Style(internal val sign: String) { BOLD("**"), ITALIC("*"), UNDERLINE("__") }

private val back = listOf(Style.UNDERLINE, Style.ITALIC, Style.BOLD) // the order in which signs are closed

/** Text that looks the same. [link] is an address or empty. */
data class Span(val text: String, val styles: Set<Style> = emptySet(), val link: String = "")

data class NoteLine(val kind: LineKind = LineKind.TEXT, val spans: List<Span> = emptyList(), val level: Int = 0, val number: Int = 0) {
    val text get() = spans.joinToString("") { it.text }
    /** What stands before the text: a bullet or a number, with spaces for the level */
    val prefix get() = "  ".repeat(level) + when (kind) {
        LineKind.BULLET -> "• "
        LineKind.NUMBER -> "$number. "
        else -> ""
    }
}

private fun space(c: Char) = c == ' ' || c == '\t' || c == '\r' || c == '\u00a0' || c == '\u3000'
private fun word(c: Char?) = c != null && c.isLetterOrDigit()

// Reading

fun readNote(note: String): List<NoteLine> = note.split("\n").map(::readLine)

/** What the user sees of a note, for searching, notifications and previews */
fun plainNote(note: String): String = readNote(note).joinToString("\n") { it.prefix + it.text }

private fun readLine(text: String): NoteLine {
    val start = text.indexOfFirst { it != ' ' && it != '\t' }.let { if (it < 0) text.length else it }
    val level = minOf(text.take(start).sumOf { if (it == ' ') 1L else 2L }.toInt() / 2, DEEPEST)
    val rest = text.substring(start)
    if (rest.length > 1 && rest[0] in "-*•" && rest[1] == ' ') return NoteLine(LineKind.BULLET, spans(rest.substring(2)), level)
    val digits = rest.take(5).takeWhile { it in '0'..'9' }.length
    if (digits in 1..4 && rest[0] != '0' && rest.startsWith(". ", digits)) return NoteLine(LineKind.NUMBER, spans(rest.substring(digits + 2)), level, rest.take(digits).toInt())
    val signs = rest.take(7).takeWhile { it == '#' }.length
    if (start == 0 && signs in 1..6 && rest.startsWith(" ", signs)) return NoteLine(if (signs == 1) LineKind.HEADING else LineKind.SUBHEADING, spans(rest.substring(signs + 1)))
    return NoteLine(spans = spans(text))
}

private class Piece(val text: String, val link: String, val sign: Style? = null, val opens: Boolean = false, val closes: Boolean = false)

private fun spans(s: String): List<Span> {
    val pieces = ArrayList<Piece>()
    var i = 0
    var end = -1
    var after = 0
    var address = ""
    while (i < s.length) {
        if (i == end) {
            i = after
            end = -1
            address = ""
            continue
        }
        val c = s[i]
        val before = s.getOrNull(i - 1)
        if (c == JOINER) {
            // A character may consist of two.
            val n = if (i + 2 < s.length && s[i + 1].isHighSurrogate()) 2 else 1
            pieces += Piece(s.substring(i + 1, minOf(i + 1 + n, s.length)), address)
            i += 1 + n
        } else if (c == '*' || c == '_') {
            var n = 1
            while (s.getOrNull(i + n) == c) n++
            val behind = s.getOrNull(i + n)
            val signs = when {
                c == '_' -> if (n == 2) listOf(Style.UNDERLINE) else emptyList()
                n == 1 -> listOf(Style.ITALIC)
                n == 2 -> listOf(Style.BOLD)
                n == 3 -> listOf(Style.BOLD, Style.ITALIC)
                else -> emptyList()
            }
            if (signs.isEmpty()) pieces += Piece(s.substring(i, i + n), address)
            for (sign in signs) pieces += Piece(
                sign.sign, address, sign,
                opens = behind != null && !space(behind) && (sign == Style.BOLD || !word(before)),
                closes = before != null && !space(before) && (sign == Style.BOLD || !word(behind)),
            )
            i += n
        } else {
            val found = if (c == '[' && end < 0) link(s, i) else null
            val alone = if (end < 0 && (c == 'h' || c == 'w') && !word(before)) bare(s, i) else 0
            if (found != null) {
                end = found.first
                after = found.second
                address = found.third
                i++
            } else if (alone > 0) {
                val text = s.substring(i, i + alone)
                pieces += Piece(text, if (c == 'w') "https://$text" else text)
                i += alone
            } else {
                val from = i++
                while (i < s.length && i != end && s[i] != JOINER && s[i] !in "*_[hw") i++
                pieces += Piece(s.substring(from, i), address)
            }
        }
    }
    val last = Style.entries.associateWith { sign -> pieces.indexOfLast { it.sign == sign && it.closes } } // the last ones that can close
    val on = LinkedHashSet<Style>()
    val out = ArrayList<Span>()
    pieces.forEachIndexed { k, p ->
        if (p.sign != null) {
            if (p.sign in on) { if (p.closes) { on -= p.sign; return@forEachIndexed } }
            else if (p.opens && k < last.getValue(p.sign)) { on += p.sign; return@forEachIndexed }
        }
        out.put(Span(p.text, on.toSet(), p.link))
    }
    return out
}

private fun MutableList<Span>.put(new: Span) {
    val last = lastOrNull()
    if (last != null && last.styles == new.styles && last.link == new.link) this[lastIndex] = last.copy(text = last.text + new.text)
    else if (new.text.isNotEmpty()) add(new)
}

/** `[text](address)` at this place: where the text ends, where everything ends, and the address */
private fun link(s: String, i: Int): Triple<Int, Int, String>? {
    var k = i + 1
    while (k < s.length && k - i <= LONGEST_NAME) {
        when {
            s[k] == JOINER -> k++
            s[k] == '[' -> return null
            s[k] == ']' && s.getOrNull(k + 1) == '(' -> {
                val stop = s.indexOf(')', k + 2)
                if (stop < 0 || stop - k > LONGEST_ADDRESS + 2) return null
                val address = s.substring(k + 2, stop)
                return if (k > i + 1 && address.isNotEmpty() && safeAddress(address) == address) Triple(k, stop + 1, address) else null
            }
        }
        k++
    }
    return null
}

/** The address as it can stand in a note, or nothing if it is none that an app should open */
fun safeAddress(address: String): String {
    val a = address.trim()
    val known = SCHEMES.any { a.startsWith(it, ignoreCase = true) && a.length > it.length }
    if (!known || a.length > LONGEST_ADDRESS || a.any { space(it) || it == JOINER || it == '\n' }) return ""
    return a.replace("(", "%28").replace(")", "%29")
}

/** The length of an address that starts here, or 0 */
private fun bare(s: String, i: Int): Int {
    val head = listOf("https://", "http://", "www.").find { s.startsWith(it, i) }?.length ?: return 0
    if (!word(s.getOrNull(i + head))) return 0
    var k = i
    while (k < s.length && k - i < LONGEST_ADDRESS && !space(s[k]) && s[k] != JOINER && s[k] !in "\n<>\"[]") k++
    while (k > i + head && (s[k - 1] in ".,;:!?'*_»”" || s[k - 1] == ')' && s.substring(i, k).let { t -> t.count { it == '(' } < t.count { it == ')' } })) k--
    return k - i
}

/** The same line, where the addresses that stand in the text are links. For what comes from a page or an editor. */
fun NoteLine.withLinks(): NoteLine {
    val out = ArrayList<Span>()
    for (s in spans) {
        var start = 0
        var i = 0
        while (s.link.isEmpty() && i < s.text.length) {
            val n = if ((s.text[i] == 'h' || s.text[i] == 'w') && !word(s.text.getOrNull(i - 1))) bare(s.text, i) else 0
            if (n > 0) {
                val address = s.text.substring(i, i + n)
                out.put(s.copy(text = s.text.substring(start, i)))
                out.put(s.copy(text = address, link = if (address[0] == 'w') "https://$address" else address))
                start = i + n
            }
            i += maxOf(n, 1)
        }
        out.put(s.copy(text = s.text.substring(start)))
    }
    return copy(spans = out)
}

/** Where addresses stand in a text */
fun addresses(text: String): List<IntRange> = buildList {
    var i = 0
    while (i < text.length) {
        val n = if ((text[i] == 'h' || text[i] == 'w') && !word(text.getOrNull(i - 1))) bare(text, i) else 0
        if (n > 0) add(i until i + n)
        i += maxOf(n, 1)
    }
}

/** The link is nothing but the address in its text. */
internal val Span.isBare get() = link.isNotEmpty() && (link == text || link == "https://$text" && text.startsWith("www."))

/** A new task from what another app shares: its title, and the rest for the note */
fun received(title: String, text: String, address: String = ""): Pair<String, String> {
    val (name, body, link) = listOf(title, text, address).map { it.replace("\r\n", "\n").trim() }
    val lines = body.split("\n").toMutableList()
    val first = name.replace("\n", " ").ifEmpty { lines.removeAt(0).trim() }.ifEmpty { link }
    val rest = listOf(lines.joinToString("\n").trim(), if (link in body) "" else link).filter { it.isNotEmpty() && it != first }
    // An address alone is the title. In the note it can be opened.
    return first.take(1000) to if (rest.isEmpty() && safeAddress(first).isNotEmpty()) first else rest.joinToString("\n")
}

/** The note after it has been edited: these lines, and those that are still the same as they were written before */
fun editedNote(note: String, lines: List<NoteLine>): String {
    val before = note.split("\n").associateBy { writeNote(listOf(readLine(it))) }
    return lines.joinToString("\n") { line -> writeNote(listOf(line)).let { before[it] ?: it } }
}

// Writing

/** The note that shows these lines. Whatever happens to rare formatting, the text always comes out as it is. */
fun writeNote(lines: List<NoteLine>): String = lines.joinToString("\n") { written(it.tidy()) }

/** The same line without what no note can say: formatted spaces at the ends of a part, empty parts, strange addresses */
fun NoteLine.tidy(): NoteLine {
    val text = StringBuilder()
    val styles = ArrayList<Set<Style>>()
    val links = ArrayList<String>()
    for (s in spans) {
        val link = if (s.link.isEmpty()) "" else safeAddress(s.link)
        for (c in s.text) if (c != JOINER) {
            text.append(if (c == '\n') ' ' else c)
            styles += s.styles
            links += link
        }
    }
    for (sign in Style.entries) {
        var i = 0
        while (i < text.length) {
            var k = i
            while (k < text.length && sign in styles[k]) k++
            for (run in listOf(i until k, k - 1 downTo i)) for (n in run) {
                if (!space(text[n])) break
                styles[n] = styles[n] - sign
            }
            i = maxOf(k, i + 1)
        }
    }
    val out = ArrayList<Span>()
    var from = 0
    for (n in 1..text.length) if (n == text.length || styles[n] != styles[from] || links[n] != links[from]) {
        out.put(Span(text.substring(from, n), styles[from], links[from]))
        from = n
    }
    val list = kind == LineKind.BULLET || kind == LineKind.NUMBER
    return NoteLine(kind, out, if (list) level.coerceIn(0, DEEPEST) else 0, if (kind == LineKind.NUMBER) number.coerceIn(1, 9999) else 0)
}

private fun written(line: NoteLine): String {
    val start = line.kind == LineKind.TEXT
    val prefix = "  ".repeat(line.level) + when (line.kind) {
        LineKind.TEXT -> ""
        LineKind.HEADING -> "# "
        LineKind.SUBHEADING -> "## "
        LineKind.BULLET -> "- "
        LineKind.NUMBER -> "${line.number}. "
    }
    // From the plainest way to the safest one: the first that is read as it was meant is taken.
    val all = Style.entries.toSet()
    for ((escape, alone, styles) in listOf(
        Triple(false, true, all), Triple(true, true, all), Triple(true, false, all), Triple(true, false, all - Style.ITALIC), Triple(true, false, setOf(Style.BOLD)), Triple(true, false, emptySet()),
    )) {
        val want = line.copy(spans = line.spans.map { it.copy(styles = it.styles intersect styles) }).tidy()
        val text = prefix + body(want.spans, escape, alone, start)
        if (readLine(text) == want) return text
    }
    return prefix + body(listOf(Span(line.text)), escape = true, alone = false, start = start)
}

private fun body(spans: List<Span>, escape: Boolean, alone: Boolean, start: Boolean): String {
    val out = StringBuilder()
    var on = emptySet<Style>()
    var link = ""
    var inside = emptySet<Style>() // the signs that have begun since the link began
    for (s in spans + Span("")) {
        var ending = back.filter { it in on && it !in s.styles }
        val begins = Style.entries.filter { it in s.styles && it !in on }
        val single = alone && (s.link == s.text || s.link == "https://${s.text}")
        if (link.isNotEmpty() && s.link != link) {
            ending.filter { it in inside }.forEach { out.append(it.sign) }
            out.append("](").append(link).append(')')
            ending = ending.filter { it !in inside }
            inside = emptySet()
        }
        ending.forEach { out.append(it.sign) }
        begins.forEach { out.append(it.sign) }
        if (s.link.isNotEmpty() && s.link != link && !single) out.append('[') else inside = inside + begins
        if (escape && (s.link.isEmpty() || !single)) out.escaped(s.text, s.link.isNotEmpty()) else out.append(s.text)
        on = s.styles
        link = if (single) "" else s.link
    }
    if (start && escape) {
        val k = out.indexOfFirst { it != ' ' && it != '\t' }
        if (k >= 0 && out[k] != JOINER && readLine(out.toString()).kind != LineKind.TEXT) out.insert(k, JOINER)
    }
    return out.toString()
}

private fun StringBuilder.escaped(text: String, inLink: Boolean) {
    text.forEachIndexed { i, c ->
        if (c in "*_[]" || !inLink && (c == 'h' || c == 'w') && !word(text.getOrNull(i - 1)) && listOf("http://", "https://", "www.").any { text.startsWith(it, i) }) append(JOINER)
        append(c)
    }
}

// From a page

private val blocks = setOf("p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "tr", "table", "blockquote", "pre", "body", "html", "section", "article")
private val void = setOf("br", "img", "hr", "meta", "link", "input", "col", "wbr", "base")
private val names = mapOf(
    "nbsp" to " ", "lt" to "<", "gt" to ">", "quot" to "\"", "apos" to "'", "amp" to "&", "ndash" to "–", "mdash" to "—", "hellip" to "…", "laquo" to "«", "raquo" to "»", "ldquo" to "“",
    "rdquo" to "”", "lsquo" to "‘", "rsquo" to "’", "bull" to "•", "middot" to "·", "copy" to "©", "reg" to "®", "trade" to "™", "euro" to "€", "shy" to "", "zwnj" to "", "zwj" to "",
)

/** Text, or a tag with its [name], its [attributes] and whether it closes something */
private class Part(val text: String, val name: String = "", val attributes: String = "", val closing: Boolean = false)

private fun parts(page: String): List<Part> {
    val out = ArrayList<Part>()
    val text = StringBuilder()
    var i = 0
    while (i < page.length) {
        if (page[i] != '<') {
            text.append(page[i++])
            continue
        }
        val end = if (page.startsWith("<!--", i)) page.indexOf("-->", i + 4) else -1
        val tag = if (end < 0) tag(page, i) else null
        if (end >= 0) {
            repeat(end + 3 - i) { text.append(' ') } // spaces are joined later
            i = end + 3
        } else if (tag != null) {
            out += Part(text.toString())
            text.clear()
            out += tag.second
            i = tag.first
        } else text.append(page[i++])
    }
    return out + Part(text.toString())
}

/** The end of a tag that starts here, or null if this is no tag */
private fun tag(page: String, at: Int): Pair<Int, Part>? {
    fun letter(c: Char) = c in 'a'..'z' || c in 'A'..'Z'
    val closing = page.startsWith("/", at + 1)
    val from = at + if (closing) 2 else 1
    if (from >= page.length || !letter(page[from])) return null
    var start = from
    while (start < page.length && (letter(page[start]) || page[start] in '0'..'9')) start++
    var quote: Char? = null
    for (k in start until page.length) {
        val c = page[k]
        if (quote != null) { if (c == quote) quote = null }
        else if (c == '"' || c == '\'') quote = c
        else if (c == '<') return null
        else if (c == '>') return k + 1 to Part("", page.substring(from, start).lowercase(), page.substring(start, k), closing)
    }
    return null
}

private data class Inside(val name: String = "", val styles: Set<Style> = emptySet(), val link: String = "", val kind: LineKind = LineKind.TEXT, /** Spaces and ends of lines stay */ val exact: Boolean)

/** The lines of a formatted note of another app */
fun noteOfPage(page: String): List<NoteLine> {
    val parts = parts(page)
    // If a page has no ends of lines of its own, those of its text are all it has.
    val stack = arrayListOf(Inside(exact = parts.none { it.name == "br" || it.name in blocks && it.name != "body" && it.name != "html" }))
    val lists = ArrayList<IntArray>() // whether it has numbers, and the next one
    val out = ArrayList<NoteLine>()
    var now = NoteLine()
    var waiting = false // a new item of a list has no text yet

    fun flush(always: Boolean = false) {
        val spans = now.spans.toMutableList()
        while (spans.isNotEmpty()) {
            val cut = spans.last().text.trimEnd(' ')
            if (cut.isEmpty()) spans.removeAt(spans.lastIndex)
            else {
                spans[spans.lastIndex] = spans.last().copy(text = cut)
                break
            }
        }
        now = now.copy(spans = spans)
        if (spans.isNotEmpty() || always) {
            out += now
            waiting = false
            now = NoteLine()
        }
        if (!waiting) now = now.copy(kind = stack.last().kind)
    }

    fun put(text: String) {
        val inside = stack.last()
        now = now.copy(spans = now.spans.toMutableList().apply { put(Span(decoded(text), inside.styles, inside.link)) })
    }

    fun say(text: String) {
        if (stack.last().exact) {
            text.replace("\r\n", "\n").split("\n").forEachIndexed { n, line ->
                if (n > 0) flush(true)
                put(line)
            }
            return
        }
        val joined = text.replace(Regex("[ \t\r\n]+"), " ")
        put(if (joined.startsWith(" ") && now.spans.lastOrNull()?.text?.endsWith(" ") != false) joined.substring(1) else joined)
    }

    var skip: String? = null
    for (p in parts) {
        if (skip != null) {
            if (p.closing && p.name == skip) skip = null
            continue
        }
        if (p.name.isEmpty()) {
            say(p.text)
        } else if (!p.closing && p.name in setOf("head", "style", "script", "title")) {
            skip = p.name
        } else if (p.name == "br") {
            flush(true)
        } else if (p.closing) {
            if (p.name in blocks) flush()
            if (p.name == "ul" || p.name == "ol") lists.removeLastOrNull2()
            if (p.name == "li") waiting = false
            val depth = stack.indexOfLast { it.name == p.name }
            if (depth > 0) while (stack.size > depth) stack.removeAt(stack.lastIndex)
            if (!waiting && now.spans.isEmpty()) now = NoteLine(stack.last().kind)
        } else if (p.name !in void) {
            var new = stack.last()
            if (p.name in blocks) flush()
            when (p.name) {
                "ul" -> lists += intArrayOf(0, 1)
                "ol" -> lists += intArrayOf(1, attribute(p.attributes, "start").takeIf { it.length < 5 && it.all { c -> c in '0'..'9' } }?.toIntOrNull() ?: 1)
                "b", "strong" -> new = new.copy(styles = new.styles + Style.BOLD)
                "i", "em" -> new = new.copy(styles = new.styles + Style.ITALIC)
                "u", "ins" -> new = new.copy(styles = new.styles + Style.UNDERLINE)
                "a" -> new = new.copy(link = safeAddress(decoded(attribute(p.attributes, "href"))))
                "h1" -> new = new.copy(kind = LineKind.HEADING, exact = false)
                "h2", "h3", "h4", "h5", "h6" -> new = new.copy(kind = LineKind.SUBHEADING, exact = false)
                "pre" -> new = new.copy(kind = LineKind.TEXT, exact = true)
            }
            for (rule in decoded(attribute(p.attributes, "style")).lowercase().filterNot { it.isWhitespace() }.split(";")) {
                val value = rule.substringAfter(":", "").takeWhile { it in 'a'..'z' || it in '0'..'9' }
                if (value.isEmpty()) continue
                fun set(style: Style, on: Boolean) { new = new.copy(styles = if (on) new.styles + style else new.styles - style) }
                when (rule.substringBefore(":")) {
                    "font-weight" -> if (new.kind == LineKind.TEXT) set(Style.BOLD, value in setOf("bold", "bolder", "600", "700", "800", "900"))
                    "font-style" -> set(Style.ITALIC, value == "italic" || value == "oblique")
                    "text-decoration", "text-decoration-line" -> if ("underline" in value && new.link.isEmpty()) set(Style.UNDERLINE, true)
                }
            }
            stack += new.copy(name = p.name)
            if (p.name == "li") {
                val list = lists.lastOrNull()
                now = NoteLine(LineKind.BULLET, level = maxOf(lists.size - 1, 0))
                if (list != null && list[0] == 1) now = now.copy(kind = LineKind.NUMBER, number = list[1]++)
                waiting = true
            } else if (!waiting && now.spans.isEmpty()) now = NoteLine(new.kind)
        }
    }
    flush()
    return out.map { it.tidy().withLinks() }.dropLastWhile { it.spans.isEmpty() }.dropWhile { it.spans.isEmpty() }
}

/** [removeLast] and its relatives do not exist on older versions of Android. */
private fun <T> ArrayList<T>.removeLastOrNull2() { if (isNotEmpty()) removeAt(lastIndex) }

private fun attribute(attributes: String, name: String): String {
    val m = Regex("(?:^|\\s)$name\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))", RegexOption.IGNORE_CASE).find(attributes) ?: return ""
    return m.groupValues.drop(1).find { it.isNotEmpty() }.orEmpty()
}

private fun decoded(text: String): String = Regex("&(#[xX]?[0-9a-fA-F]{1,7}|[a-z]{2,6});").replace(text) { m ->
    val name = m.groupValues[1]
    if (name[0] != '#') return@replace names[name] ?: m.value
    val code = (if (name[1] in "xX") name.substring(2).toIntOrNull(16) else name.substring(1).toIntOrNull()) ?: return@replace m.value
    if (code in 32..0xD7FF || code in 0xE000..0x10FFFF) String(Character.toChars(code)) else ""
}.replace('\u00a0', ' ')
