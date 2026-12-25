/// Lines that are the same in two texts: they start at [a] in one and at [b] in the other.
private struct Run { var a: Int, b: Int, size: Int }

/// The longest common run, then the longest ones before and after it, and so on. The last one is empty, at the end.
private func commonRuns(_ a: [String], _ b: [String]) -> [Run] {
    var places: [String: [Int]] = [:]
    for (j, line) in b.enumerated() { places[line, default: []].append(j) }
    var found: [Run] = [], parts = [(0, a.count, 0, b.count)]
    while let (a1, a2, b1, b2) = parts.popLast() {
        var best = Run(a: a1, b: b1, size: 0)
        var lengths: [Int: Int] = [:]  // of the runs that end with the previous line, by their last line in b
        for i in a1..<a2 {
            var next: [Int: Int] = [:]
            for j in places[a[i]] ?? [] where j >= b1 {
                if j >= b2 { break }
                let n = (lengths[j - 1] ?? 0) + 1
                next[j] = n
                if n > best.size { best = Run(a: i - n + 1, b: j - n + 1, size: n) }
            }
            lengths = next
        }
        guard best.size > 0 else { continue }
        found.append(best)
        parts.append((a1, best.a, b1, best.b))
        parts.append((best.a + best.size, a2, best.b + best.size, b2))
    }
    var out: [Run] = []
    for r in found.sorted(by: { $0.a < $1.a }) {
        if let last = out.last, last.a + last.size == r.a, last.b + last.size == r.b { out[out.count - 1].size += r.size } else { out.append(r) }
    }
    return out + [Run(a: a.count, b: b.count, size: 0)]
}

/// By bytes: for Swift "\r\n" is one character, and the other apps would find other lines.
private func lines(_ text: String) -> [String] {
    text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
}

/// Three-way merge by lines. Where both sides changed the same lines, both versions stay, one after the other.
func mergeText(base: String, ours: String, theirs: String) -> String {
    if ours == theirs || theirs == base { return ours }
    if ours == base { return theirs }
    let b = lines(base), x = lines(ours), y = lines(theirs)
    let left = commonRuns(b, x), right = commonRuns(b, y)
    var out: [String] = [], pb = 0, px = 0, py = 0
    /// Lines up to a common run, and then the run itself.
    func add(_ sb: Int, _ sx: Int, _ sy: Int, _ size: Int) {
        let old = Array(b[pb..<sb]), mine = Array(x[px..<sx]), other = Array(y[py..<sy])
        if other == old || isInside(other, mine) { out += mine } else if mine == old || isInside(mine, other) { out += other } else { out += mine + other }
        out += b[sb..<sb + size]
        (pb, px, py) = (sb + size, sx + size, sy + size)
    }
    var i = 0, j = 0
    while i < left.count, j < right.count {
        let l = left[i], r = right[j]
        let start = max(l.a, r.a), end = min(l.a + l.size, r.a + r.size)
        if start < end { add(start, l.b + start - l.a, r.b + start - r.a, end - start) }
        if l.a + l.size < r.a + r.size { i += 1 } else { j += 1 }
    }
    add(b.count, x.count, y.count, 0)
    return out.joined(separator: "\n")
}

/// Two versions without a known origin: all lines of both.
func joinText(_ a: String, _ b: String) -> String {
    if a.isEmpty || b.isEmpty { return a + b }
    let x = lines(a), y = lines(b)
    var out: [String] = [], i = 0, j = 0
    for r in commonRuns(x, y) {
        out += x[i..<r.a] + y[j..<r.b] + x[r.a..<r.a + r.size]
        (i, j) = (r.a + r.size, r.b + r.size)
    }
    return out.joined(separator: "\n")
}

/// All lines of [part] are in [whole] in the same order: this version has been merged already.
private func isInside(_ part: [String], _ whole: [String]) -> Bool {
    var rest = whole[...]
    for line in part {
        guard let at = rest.firstIndex(of: line) else { return false }
        rest = rest[(at + 1)...]
    }
    return !part.isEmpty
}
