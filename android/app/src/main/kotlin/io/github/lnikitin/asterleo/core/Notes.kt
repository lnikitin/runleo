package io.github.lnikitin.asterleo.core

/** Lines that are the same in two texts: they start at [a] in one and at [b] in the other. */
private class Run(val a: Int, val b: Int, val size: Int)

/** The longest common run, then the longest ones before and after it, and so on. The last one is empty, at the end. */
private fun commonRuns(a: List<String>, b: List<String>): List<Run> {
    val places = HashMap<String, MutableList<Int>>()
    b.forEachIndexed { j, line -> places.getOrPut(line) { ArrayList() }.add(j) }
    val found = ArrayList<Run>()
    val parts = ArrayDeque(listOf(intArrayOf(0, a.size, 0, b.size)))
    while (parts.isNotEmpty()) {
        val (a1, a2, b1, b2) = parts.removeLast()
        var best = Run(a1, b1, 0)
        var lengths = HashMap<Int, Int>() // of the runs that end with the previous line, by their last line in b
        for (i in a1 until a2) {
            val next = HashMap<Int, Int>()
            for (j in places[a[i]].orEmpty()) {
                if (j < b1) continue
                if (j >= b2) break
                val n = (lengths[j - 1] ?: 0) + 1
                next[j] = n
                if (n > best.size) best = Run(i - n + 1, j - n + 1, n)
            }
            lengths = next
        }
        if (best.size == 0) continue
        found.add(best)
        parts.addLast(intArrayOf(a1, best.a, b1, best.b))
        parts.addLast(intArrayOf(best.a + best.size, a2, best.b + best.size, b2))
    }
    found.sortBy { it.a }
    val out = ArrayList<Run>()
    for (r in found) {
        val last = out.lastOrNull()
        if (last != null && last.a + last.size == r.a && last.b + last.size == r.b) out[out.lastIndex] = Run(last.a, last.b, last.size + r.size)
        else out.add(r)
    }
    return out + Run(a.size, b.size, 0)
}

/** Three-way merge by lines. Where both sides changed the same lines, both versions stay, one after the other. */
internal fun mergeText(base: String, ours: String, theirs: String): String {
    if (ours == theirs || theirs == base) return ours
    if (ours == base) return theirs
    val (b, x, y) = listOf(base, ours, theirs).map { it.split("\n") }
    val left = commonRuns(b, x)
    val right = commonRuns(b, y)
    val out = ArrayList<String>()
    var (pb, px, py) = Triple(0, 0, 0)
    /** Lines up to a common run, and then the run itself. */
    fun add(sb: Int, sx: Int, sy: Int, size: Int) {
        val old = b.subList(pb, sb)
        val mine = x.subList(px, sx)
        val other = y.subList(py, sy)
        out += if (other == old || other.isInside(mine)) mine else if (mine == old || mine.isInside(other)) other else mine + other
        out += b.subList(sb, sb + size)
        pb = sb + size
        px = sx + size
        py = sy + size
    }
    var i = 0
    var j = 0
    while (i < left.size && j < right.size) {
        val l = left[i]
        val r = right[j]
        val start = maxOf(l.a, r.a)
        val end = minOf(l.a + l.size, r.a + r.size)
        if (start < end) add(start, l.b + start - l.a, r.b + start - r.a, end - start)
        if (l.a + l.size < r.a + r.size) i++ else j++
    }
    add(b.size, x.size, y.size, 0)
    return out.joinToString("\n")
}

/** Two versions without a known origin: all lines of both. */
internal fun joinText(a: String, b: String): String {
    if (a.isEmpty() || b.isEmpty()) return a + b
    val x = a.split("\n")
    val y = b.split("\n")
    val out = ArrayList<String>()
    var i = 0
    var j = 0
    for (r in commonRuns(x, y)) {
        out += x.subList(i, r.a) + y.subList(j, r.b) + x.subList(r.a, r.a + r.size)
        i = r.a + r.size
        j = r.b + r.size
    }
    return out.joinToString("\n")
}

/** All lines are in [whole] in the same order: this version has been merged already. */
private fun List<String>.isInside(whole: List<String>): Boolean {
    val rest = whole.iterator()
    return isNotEmpty() && all { line -> rest.asSequence().any { it == line } }
}
