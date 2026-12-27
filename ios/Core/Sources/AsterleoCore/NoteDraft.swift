import Foundation

/// How a character of a `NoteDraft` looks. `kind` is that of its whole line: text or a heading.
public struct Ink: Hashable, Sendable {
    public var style: NoteStyle, link: String, kind: LineKind
    public init(_ style: NoteStyle = [], link: String = "", kind: LineKind = .text) { (self.style, self.link, self.kind) = (style, link, kind) }
}

/// A note while it is edited: the text as the user sees it, with bullets and numbers, and how its characters look. The same as
/// NoteDraft.kt. Places are counted in UTF-16 units, as text fields do.
public struct NoteDraft: Equatable, Sendable {
    /// Characters that look the same
    public struct Stretch: Equatable, Sendable { public var range: Range<Int>, ink: Ink }

    private var units: [UInt16]
    private var inks: [Ink]
    /// The selection
    public var from: Int, to: Int

    public var text: String { String(decoding: units, as: UTF16.self) }
    public var count: Int { units.count }
    public var isEmpty: Bool { units.isEmpty }

    public var stretches: [Stretch] {
        var out: [Stretch] = []
        for (i, ink) in inks.enumerated() {
            if let last = out.last, last.ink == ink { out[out.count - 1].range = last.range.lowerBound..<i + 1 } else { out.append(Stretch(range: i..<i + 1, ink: ink)) }
        }
        return out
    }

    public init(_ note: String) {
        (units, inks, from, to) = ([], [], 0, 0)
        for (i, line) in readNote(note).enumerated() {
            let kind = line.kind == .heading || line.kind == .subheading ? line.kind : .text
            func put(_ s: String, _ ink: Ink) {
                units += Array(s.utf16)
                inks += Array(repeating: ink, count: s.utf16.count)
            }
            if i > 0 { put("\n", Ink()) }
            put(line.prefix, Ink())
            // It is a link as long as it is an address.
            for s in line.spans { put(s.text, Ink(s.style, link: s.isBare ? "" : s.link, kind: kind)) }
        }
        (from, to) = (count, count)
        settle()
    }

    private static let end = UInt16(10), blank = UInt16(32), bullet = UInt16(0x2022)

    private func lineStart(_ i: Int) -> Int { (units[..<i].lastIndex(of: Self.end) ?? -1) + 1 }
    private func lineEnd(_ i: Int) -> Int { units[i...].firstIndex(of: Self.end) ?? count }

    /// The beginnings of the lines that are at least partly chosen
    private var chosen: [Int] {
        var out: [Int] = [], i = lineStart(from)
        repeat {
            out.append(i)
            i = lineEnd(i) + 1
        } while i <= max(from, to - 1)
        return out
    }

    /// The bullet or the number at the beginning of a line: how long it is, its level, and its number or 0 for a bullet
    private func prefix(at start: Int, until end: Int? = nil) -> (length: Int, level: Int, number: Int)? {
        let end = end ?? lineEnd(start)
        var i = start
        while i < end, units[i] == Self.blank { i += 1 }
        let spaces = i - start
        guard spaces % 2 == 0, spaces <= 10, i < end else { return nil }
        if units[i] == Self.bullet { return i + 1 < end && units[i + 1] == Self.blank ? (spaces + 2, spaces / 2, 0) : nil }
        var number = 0
        let first = i
        while i < end, i - first < 4, (48...57).contains(units[i]) { (number, i) = (number * 10 + Int(units[i]) - 48, i + 1) }
        guard i > first, units[first] != 48, i + 1 < end, units[i] == 46, units[i + 1] == Self.blank else { return nil }
        return (i + 2 - start, spaces / 2, number)
    }

    /// The items of lists: their lines, and how long the bullets or the numbers are
    public var items: [(line: Range<Int>, prefix: Int)] {
        var out: [(line: Range<Int>, prefix: Int)] = [], start = 0
        while start < count {
            let end = lineEnd(start)
            if let prefix = prefix(at: start) { out.append((start..<min(end + 1, count), prefix.length)) }
            start = end + 1
        }
        return out
    }

    // MARK: What the user types

    /// The field has `new` in it. What is typed looks like the text before it, or as `typing` says.
    public mutating func type(_ new: String, from: Int, to: Int, typing: NoteStyle? = nil) {
        let old = self, new = Array(new.utf16)
        (self.from, self.to) = (from, to)
        guard new != units else { return }
        // The end of what has changed is where the cursor is.
        let tail = min(new.count - min(max(to, 0), new.count), count)
        var after = 0
        while after < tail, new[new.count - 1 - after] == units[count - 1 - after] { after += 1 }
        var before = 0
        while before < min(new.count, count) - after, new[before] == units[before] { before += 1 }
        let added = Array(new[before..<new.count - after]), gone = count - after - before
        let left = before > 0 && units[before - 1] != Self.end ? inks[before - 1] : nil
        let right = before + gone < count ? inks[before + gone] : nil
        var ink = left ?? right ?? Ink()
        ink.style = typing ?? left?.style ?? []
        ink.link = left != nil && left?.link == right?.link ? left!.link : ""
        units = new
        inks.replaceSubrange(before..<before + gone, with: Array(repeating: ink, count: added.count))
        if added == [Self.end], gone == 0 {
            goOn(before)
        } else if gone == 1, added.isEmpty {
            removePrefix(before, old)
        } else if added == [Self.blank], gone == 0 {
            beginList(before)
        }
        settle()
    }

    /// After the end of an item comes the next one, and after an empty one the list is over.
    private mutating func goOn(_ at: Int) {
        let start = lineStart(at)
        guard let prefix = prefix(at: start, until: at) else { return }
        if prefix.length == at - start { return replace(start..<at + 1, "") }
        replace(at + 1..<at + 1, String(repeating: "  ", count: prefix.level) + (prefix.number == 0 ? "• " : "\(prefix.number + 1). "))
    }

    /// Deleting the space after a bullet deletes the bullet.
    private mutating func removePrefix(_ at: Int, _ old: NoteDraft) {
        let start = lineStart(at)
        if let prefix = old.prefix(at: start), at == start + prefix.length - 1 { replace(start..<at, "") }
    }

    private mutating func beginList(_ at: Int) {
        let line = String(decoding: units[lineStart(at)..<at], as: UTF16.self).trimmingCharacters(in: CharacterSet(charactersIn: " "))
        if line == "-" || line == "*" { replace(at - 1..<at, "•") }
    }

    private mutating func replace(_ range: Range<Int>, _ new: String) {
        let ink = Ink(kind: range.lowerBound < count ? inks[range.lowerBound].kind : .text), new = Array(new.utf16)
        func moved(_ i: Int) -> Int { i >= range.upperBound ? i + new.count - range.count : min(i, range.lowerBound + new.count) }
        units.replaceSubrange(range, with: new)
        inks.replaceSubrange(range, with: Array(repeating: ink, count: new.count))
        (from, to) = (moved(from), moved(to))
    }

    /// The place is in the middle of a character of two units, like an emoji.
    private func isInside(_ i: Int) -> Bool { i > 0 && i < count && UTF16.isTrailSurrogate(units[i]) && UTF16.isLeadSurrogate(units[i - 1]) }

    /// A line is a heading as a whole, and there are neither headings in lists nor formatted bullets.
    private mutating func settle() {
        var start = 0
        while start < count {
            let end = lineEnd(start), prefix = prefix(at: start)?.length ?? 0
            let kind = prefix > 0 || start == end ? .text : inks[start].kind
            for i in start..<min(end + 1, count) {
                if i < start + prefix || i == end { inks[i] = Ink(kind: kind) } else { inks[i].kind = kind }
                if isInside(i) { inks[i] = inks[i - 1] }
            }
            start = end + 1
        }
    }

    // MARK: The buttons

    /// All that is chosen has this style.
    public func has(_ style: NoteStyle) -> Bool { from < to && (from..<to).allSatisfy { units[$0] == Self.end || inks[$0].style.contains(style) } }
    /// How what is typed here will look, if nothing else is said
    public var style: NoteStyle {
        if from < to { return [.bold, .italic, .underline].filter(has).reduce([]) { $0.union($1) } }
        return from > 0 && units[from - 1] != Self.end ? inks[from - 1].style : []
    }
    public var kind: LineKind { from >= count || lineStart(from) == lineEnd(from) ? .text : inks[lineStart(from)].kind }
    public var list: LineKind? { prefix(at: lineStart(from)).map { $0.number == 0 ? .bullet : .number } }

    public mutating func toggle(_ style: NoteStyle) {
        let on = has(style)
        for i in from..<to { if on { inks[i].style.subtract(style) } else { inks[i].style.formUnion(style) } }
        settle()
    }

    /// The link where the cursor is: its place and its address
    private var around: (range: Range<Int>, address: String)? {
        guard let at = [from, from - 1].first(where: { inks.indices.contains($0) && !inks[$0].link.isEmpty }) else {
            return addresses(text).first { $0.lowerBound <= from && from <= $0.upperBound }.map { ($0, String(decoding: units[$0], as: UTF16.self)) }
        }
        let link = inks[at].link
        return ((inks[..<at].lastIndex { $0.link != link } ?? -1) + 1..<(inks[at...].firstIndex { $0.link != link } ?? count), link)
    }
    public var link: String { from == to ? around?.address ?? "" : inks[from].link }

    /// What is chosen, or the link where the cursor is, gets this address. If there is neither, the address itself is written.
    public mutating func link(_ address: String) {
        guard let range = from < to ? from..<to : around?.range else {
            let at = from + address.utf16.count
            return type(String(decoding: units[..<from] + Array(address.utf16) + units[from...], as: UTF16.self), from: at, to: at)
        }
        for i in range { inks[i].link = address }
        settle()
    }

    /// Text, a heading or a smaller one
    public mutating func become(_ kind: LineKind) {
        if kind != .text { toggleList(nil) }
        for start in chosen { for i in start..<min(lineEnd(start) + 1, count) { inks[i].kind = kind } }
        settle()
    }

    /// Makes a list of the chosen lines, or none if they are such a list already.
    public mutating func toggleList(_ kind: LineKind?) {
        let new = kind == list ? nil : kind
        for (n, start) in chosen.enumerated().reversed() {
            let prefix = prefix(at: start), level = String(repeating: "  ", count: prefix?.level ?? 0)
            replace(start..<start + (prefix?.length ?? 0), new == .bullet ? level + "• " : new == .number ? level + "\(n + 1). " : "")
        }
        settle()
    }

    // MARK: The note

    /// The same draft of a note that has become `note` on another device. The cursor stays where it is.
    public mutating func follow(_ note: String) {
        let new = NoteDraft(note)
        let same = zip(units, new.units).prefix { $0 == $1 }.count, tail = zip(units.reversed(), new.units.reversed()).prefix { $0 == $1 }.count
        func moved(_ i: Int) -> Int { i <= same ? i : count - i <= tail ? max(new.count - (count - i), same) : min(same, new.count) }
        let place = (moved(from), max(moved(from), moved(to)))
        self = new
        (from, to) = (isInside(place.0) ? place.0 - 1 : place.0, isInside(place.1) ? place.1 - 1 : place.1)
    }

    public var lines: [NoteLine] {
        var out: [NoteLine] = [], start = 0
        while start <= count {
            let end = lineEnd(start), prefix = prefix(at: start)
            var spans: [NoteSpan] = [], i = start + (prefix?.length ?? 0)
            while i < end {
                let ink = inks[i], next = inks[i..<end].firstIndex { $0 != ink } ?? end
                spans.append(NoteSpan(String(decoding: units[i..<next], as: UTF16.self), ink.style, link: ink.link))
                i = next
            }
            var line = NoteLine(start == end ? .text : inks[start].kind, spans)
            if let prefix { (line.kind, line.level, line.number) = (prefix.number == 0 ? .bullet : .number, prefix.level, prefix.number) }
            out.append(line.withLinks)
            start = end + 1
        }
        return out
    }

    /// The note that this draft of `note` has become. A note that nobody has touched stays exactly as it was.
    public func note(_ note: String) -> String {
        let old = NoteDraft(note)
        return units == old.units && inks == old.inks ? note : editedNote(note, lines)
    }
}
