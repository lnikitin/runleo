import Foundation

// Notes with formatting. A note stays plain text in which a few signs stand for the formatting; server/tools/marks.py explains
// them, and tests/rules.json checks that all cores agree.

private typealias Scalars = [Unicode.Scalar]

private let joiner: Unicode.Scalar = "\u{2060}"
private let deepest = 5, longestName = 500, longestAddress = 2000
private let schemes = ["https://", "http://", "mailto:", "tel:"]

public enum LineKind: Sendable { case text, heading, subheading, bullet, number }

public struct NoteStyle: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let bold = NoteStyle(rawValue: 1), italic = NoteStyle(rawValue: 2), underline = NoteStyle(rawValue: 4)

    fileprivate static let signs: [(style: NoteStyle, sign: String)] = [(.bold, "**"), (.italic, "*"), (.underline, "__")]
    /// The signs of this style. They are closed in the reverse order.
    fileprivate func signs(closing: Bool = false) -> String {
        (closing ? Self.signs.reversed() : Self.signs).filter { contains($0.style) }.map(\.sign).joined()
    }
}

/// Text that looks the same. `link` is an address or empty.
public struct NoteSpan: Hashable, Sendable {
    public var text: String, style: NoteStyle, link: String
    public init(_ text: String, _ style: NoteStyle = [], link: String = "") { (self.text, self.style, self.link) = (text, style, link) }
}

public struct NoteLine: Hashable, Sendable {
    public var kind: LineKind, spans: [NoteSpan], level: Int, number: Int
    public init(_ kind: LineKind = .text, _ spans: [NoteSpan] = [], level: Int = 0, number: Int = 0) {
        (self.kind, self.spans, self.level, self.number) = (kind, spans, level, number)
    }

    public var text: String { spans.map(\.text).joined() }
    /// What stands before the text: a bullet or a number, with spaces for the level
    public var prefix: String {
        String(repeating: "  ", count: level) + (kind == .bullet ? "• " : kind == .number ? "\(number). " : "")
    }
}

private func space(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\r" || c == "\u{a0}" || c == "\u{3000}" }
private func word(_ c: Unicode.Scalar?) -> Bool {
    guard let c, c.value < 0x10000 else { return false }
    return c.properties.isAlphabetic || c.properties.numericType != nil
}
private func string(_ s: some Sequence<Unicode.Scalar>) -> String {
    var out = String.UnicodeScalarView()
    out.append(contentsOf: s)
    return String(out)
}
/// Lines end with \n alone: Swift takes \r\n for one character.
private func lines(_ text: String) -> [String] { text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) } }

extension Array {
    fileprivate func at(_ i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: Reading

public func readNote(_ note: String) -> [NoteLine] { lines(note).map(readLine) }

/// What the user sees of a note, for searching, notifications and previews
public func plainNote(_ note: String) -> String { readNote(note).map { $0.prefix + $0.text }.joined(separator: "\n") }

private func readLine(_ text: String) -> NoteLine {
    let s = Scalars(text.unicodeScalars)
    let start = s.prefix { $0 == " " || $0 == "\t" }.count
    let level = min(s[..<start].reduce(0) { $0 + ($1 == " " ? 1 : 2) } / 2, deepest)
    let rest = Array(s[start...])
    if rest.count > 1, rest[0] == "-" || rest[0] == "*" || rest[0] == "•", rest[1] == " " { return NoteLine(.bullet, spans(Array(rest[2...])), level: level) }
    let digits = rest.prefix(5).prefix { ("0"..."9").contains($0) }.count
    if (1...4).contains(digits), rest[0] != "0", rest.at(digits) == ".", rest.at(digits + 1) == " " {
        return NoteLine(.number, spans(Array(rest[(digits + 2)...])), level: level, number: Int(string(rest[..<digits])) ?? 1)
    }
    let signs = rest.prefix(7).prefix { $0 == "#" }.count
    if start == 0, (1...6).contains(signs), rest.at(signs) == " " { return NoteLine(signs == 1 ? .heading : .subheading, spans(Array(rest[(signs + 1)...]))) }
    return NoteLine(.text, spans(s))
}

private struct Piece {
    var text: String, link: String, sign: NoteStyle = [], opens = false, closes = false
}

private func spans(_ s: Scalars) -> [NoteSpan] {
    var pieces: [Piece] = [], i = 0, end = -1, after = 0, address = ""
    while i < s.count {
        if i == end {
            (i, end, address) = (after, -1, "")
            continue
        }
        let c = s[i], before = s.at(i - 1)
        if c == joiner {
            pieces.append(Piece(text: string(s[(i + 1)...].prefix(1)), link: address))
            i += 2
        } else if c == "*" || c == "_" {
            let n = s[i...].prefix { $0 == c }.count, behind = s.at(i + n)
            let signs: [NoteStyle] = switch (c, n) {
            case ("*", 1): [.italic]
            case ("*", 2): [.bold]
            case ("*", 3): [.bold, .italic]
            case ("_", 2): [.underline]
            default: []
            }
            if signs.isEmpty { pieces.append(Piece(text: string(s[i..<(i + n)]), link: address)) }
            for sign in signs {
                pieces.append(Piece(text: sign.signs(), link: address, sign: sign, opens: behind.map { !space($0) } == true && (sign == .bold || !word(before)),
                                    closes: before.map { !space($0) } == true && (sign == .bold || !word(behind))))
            }
            i += n
        } else if c == "[", end < 0, let found = link(s, i) {
            (end, after, address) = found
            i += 1
        } else if end < 0, c == "h" || c == "w", !word(before), let n = bare(s, i) {
            let text = string(s[i..<(i + n)])
            pieces.append(Piece(text: text, link: c == "w" ? "https://" + text : text))
            i += n
        } else {
            let from = i
            i += 1
            while i < s.count, i != end, s[i] != joiner, s[i] != "*", s[i] != "_", s[i] != "[", s[i] != "h", s[i] != "w" { i += 1 }
            pieces.append(Piece(text: string(s[from..<i]), link: address))
        }
    }
    // The last sign of each kind that can close
    func last(_ sign: NoteStyle) -> Int { pieces.lastIndex { $0.sign == sign && $0.closes } ?? -1 }
    let ends: [NoteStyle: Int] = [.bold: last(.bold), .italic: last(.italic), .underline: last(.underline)]
    var on: NoteStyle = [], out: [NoteSpan] = []
    for (k, p) in pieces.enumerated() {
        if !p.sign.isEmpty, on.contains(p.sign) ? p.closes : p.opens && k < ends[p.sign]! {
            on.formSymmetricDifference(p.sign)
            continue
        }
        out.put(NoteSpan(p.text, on, link: p.link))
    }
    return out
}

extension [NoteSpan] {
    fileprivate mutating func put(_ new: NoteSpan) {
        if let last, last.style == new.style, last.link == new.link { self[count - 1].text += new.text } else if !new.text.isEmpty { append(new) }
    }
}

/// `[text](address)` at this place: where the text ends, where everything ends, and the address
private func link(_ s: Scalars, _ i: Int) -> (Int, Int, String)? {
    var k = i + 1
    while k < s.count, k - i <= longestName {
        if s[k] == joiner { k += 1 } else if s[k] == "[" { return nil } else if s[k] == "]", s.at(k + 1) == "(" {
            guard let stop = s[(k + 2)...].prefix(longestAddress + 1).firstIndex(of: ")") else { return nil }
            let address = string(s[(k + 2)..<stop])
            return k > i + 1 && !address.isEmpty && safeAddress(address) == address ? (k, stop + 1, address) : nil
        }
        k += 1
    }
    return nil
}

/// The address as it can stand in a note, or nothing if it is none that an app should open
public func safeAddress(_ address: String) -> String {
    let a = address.trimmingCharacters(in: .whitespacesAndNewlines), lower = a.lowercased()
    guard schemes.contains(where: { lower.hasPrefix($0) && lower.unicodeScalars.count > $0.count }), a.unicodeScalars.count <= longestAddress,
          !a.unicodeScalars.contains(where: { space($0) || $0 == joiner || $0 == "\n" }) else { return "" }
    return a.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
}

/// The length of an address that starts here
private func bare(_ s: Scalars, _ i: Int) -> Int? {
    guard let head = ["https://", "http://", "www."].first(where: { s[i...].starts(with: $0.unicodeScalars) })?.count, word(s.at(i + head)) else { return nil }
    let found = s[i...].prefix(longestAddress).prefix { !space($0) && $0 != joiner && !"\n<>\"[]".unicodeScalars.contains($0) }
    var n = found.count
    func count(_ c: Unicode.Scalar) -> Int { found.prefix(n).count { $0 == c } }
    while n > head, ".,;:!?'*_»”".unicodeScalars.contains(s[i + n - 1]) || s[i + n - 1] == ")" && count("(") < count(")") { n -= 1 }
    return n
}

extension NoteLine {
    /// The same line, where the addresses that stand in the text are links. For what comes from a page or an editor.
    public var withLinks: NoteLine {
        var out: [NoteSpan] = []
        for s in spans {
            let text = Scalars(s.text.unicodeScalars)
            var start = 0, i = 0
            while s.link.isEmpty, i < text.count {
                let n = (text[i] == "h" || text[i] == "w") && !word(text.at(i - 1)) ? bare(text, i) ?? 0 : 0
                if n > 0 {
                    let address = string(text[i..<(i + n)])
                    out.put(NoteSpan(string(text[start..<i]), s.style))
                    out.put(NoteSpan(address, s.style, link: text[i] == "w" ? "https://" + address : address))
                    start = i + n
                }
                i += max(n, 1)
            }
            out.put(NoteSpan(string(text[start...]), s.style, link: s.link))
        }
        return NoteLine(kind, out, level: level, number: number)
    }
}

/// Where addresses stand in a text, in UTF-16 units like all places in a text field
public func addresses(_ text: String) -> [Range<Int>] {
    let s = Scalars(text.unicodeScalars)
    var out: [Range<Int>] = [], i = 0, at = 0
    while i < s.count {
        let n = (s[i] == "h" || s[i] == "w") && !word(s.at(i - 1)) ? bare(s, i) ?? 0 : 0
        let start = at
        for k in i..<i + max(n, 1) { at += UTF16.width(s[k]) }
        if n > 0 { out.append(start..<at) }
        i += max(n, 1)
    }
    return out
}

extension NoteSpan {
    /// The link is nothing but the address in its text.
    var isBare: Bool { !link.isEmpty && (link == text || text.hasPrefix("www.") && link == "https://" + text) }
}

/// A new task from what another app shares: its title, and the rest for the note
public func received(title: String, text: String, address: String = "") -> (title: String, note: String) {
    let all = [title, text, address].map { $0.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
    var rest = lines(all[1])
    var first = all[0].replacingOccurrences(of: "\n", with: " ")
    if first.isEmpty { first = rest.removeFirst().trimmingCharacters(in: .whitespacesAndNewlines) }
    if first.isEmpty { first = all[2] }
    let note = [rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), all[1].contains(all[2]) ? "" : all[2]].filter { !$0.isEmpty && $0 != first }
    // An address alone is the title. In the note it can be opened.
    return (String(first.prefix(1000)), note.isEmpty && !safeAddress(first).isEmpty ? first : note.joined(separator: "\n"))
}

/// The note after it has been edited: these lines, and those that are still the same as they were written before
public func editedNote(_ note: String, _ new: [NoteLine]) -> String {
    let before = Dictionary(lines(note).map { (writeNote([readLine($0)]), $0) }) { $1 }
    return new.map { line in
        let text = writeNote([line])
        return before[text] ?? text
    }.joined(separator: "\n")
}

// MARK: Writing

/// The note that shows these lines. Whatever happens to rare formatting, the text always comes out as it is.
public func writeNote(_ lines: [NoteLine]) -> String { lines.map { written($0.tidy) }.joined(separator: "\n") }

extension NoteLine {
    /// The same line without what no note can say: formatted spaces at the ends of a part, empty parts, strange addresses
    public var tidy: NoteLine {
        var letters: [(c: Unicode.Scalar, style: NoteStyle, link: Int)] = []
        let links = spans.map { $0.link.isEmpty ? "" : safeAddress($0.link) }
        for (n, s) in spans.enumerated() { for c in s.text.unicodeScalars where c != joiner { letters.append((c == "\n" ? " " : c, s.style, n)) } }
        for (sign, _) in NoteStyle.signs {
            var i = 0
            while i < letters.count {
                var k = i
                while k < letters.count, letters[k].style.contains(sign) { k += 1 }
                for run in [Array(i..<k), (i..<k).reversed()] { for n in run { if space(letters[n].c) { letters[n].style.remove(sign) } else { break } } }
                i = max(k, i + 1)
            }
        }
        var out: [NoteSpan] = [], from = 0
        while from < letters.count {
            var k = from + 1
            while k < letters.count, letters[k].style == letters[from].style, links[letters[k].link] == links[letters[from].link] { k += 1 }
            out.put(NoteSpan(string(letters[from..<k].map(\.c)), letters[from].style, link: links[letters[from].link]))
            from = k
        }
        return NoteLine(kind, out, level: kind == .bullet || kind == .number ? min(max(level, 0), deepest) : 0, number: kind == .number ? min(max(number, 1), 9999) : 0)
    }
}

private func written(_ line: NoteLine) -> String {
    let mark = switch line.kind {
    case .text: ""
    case .heading: "# "
    case .subheading: "## "
    case .bullet: "- "
    case .number: "\(line.number). "
    }
    let prefix = String(repeating: "  ", count: line.level) + mark, start = line.kind == .text
    // From the plainest way to the safest one: the first that is read as it was meant is taken.
    let all: NoteStyle = [.bold, .italic, .underline]
    for (escape, alone, styles) in [(false, true, all), (true, true, all), (true, false, all), (true, false, [.bold, .underline]), (true, false, .bold), (true, false, [])] {
        let want = NoteLine(line.kind, line.spans.map { NoteSpan($0.text, $0.style.intersection(styles), link: $0.link) }, level: line.level, number: line.number).tidy
        let text = prefix + body(want.spans, escape: escape, alone: alone, start: start)
        if readLine(text) == want { return text }
    }
    return prefix + body([NoteSpan(line.text)], escape: true, alone: false, start: start)
}

private func body(_ spans: [NoteSpan], escape: Bool, alone: Bool, start: Bool) -> String {
    var out = "", on: NoteStyle = [], link = "", inside: NoteStyle = []  // inside: the signs that have begun since the link began
    for s in spans + [NoteSpan("")] {
        var ending = on.subtracting(s.style)
        let begins = s.style.subtracting(on), single = alone && (s.link == s.text || s.link == "https://" + s.text)
        if !link.isEmpty, s.link != link {
            out += ending.intersection(inside).signs(closing: true) + "](\(link))"
            (ending, inside) = (ending.subtracting(inside), [])
        }
        out += ending.signs(closing: true) + begins.signs()
        if !s.link.isEmpty, s.link != link, !single { out += "[" } else { inside.formUnion(begins) }
        out += escape && (s.link.isEmpty || !single) ? escaped(s.text, inLink: !s.link.isEmpty) : s.text
        (on, link) = (s.style, single ? "" : s.link)
    }
    if start, escape {
        var s = Scalars(out.unicodeScalars)
        let k = s.prefix { $0 == " " || $0 == "\t" }.count
        if k < s.count, s[k] != joiner, readLine(out).kind != .text {
            s.insert(joiner, at: k)
            return string(s)
        }
    }
    return out
}

private func escaped(_ text: String, inLink: Bool) -> String {
    let s = Scalars(text.unicodeScalars)
    var out = String.UnicodeScalarView()
    for (i, c) in s.enumerated() {
        let address = !inLink && (c == "h" || c == "w") && !word(s.at(i - 1)) && ["http://", "https://", "www."].contains { s[i...].starts(with: $0.unicodeScalars) }
        if c == "*" || c == "_" || c == "[" || c == "]" || address { out.append(joiner) }
        out.append(c)
    }
    return String(out)
}

// MARK: From a page

private let blocks: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "tr", "table", "blockquote", "pre", "body", "html", "section", "article"]
private let empty: Set<String> = ["br", "img", "hr", "meta", "link", "input", "col", "wbr", "base"]
private let names = [
    "nbsp": " ", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "amp": "&", "ndash": "–", "mdash": "—", "hellip": "…", "laquo": "«", "raquo": "»", "ldquo": "“",
    "rdquo": "”", "lsquo": "‘", "rsquo": "’", "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "euro": "€", "shy": "", "zwnj": "", "zwj": "",
]

private enum Part {
    case text(Scalars)
    case tag(name: String, attributes: Scalars, closing: Bool)
}

private func letter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }

/// The end of a tag that starts here, or nil if this is no tag
private func tag(_ s: Scalars, _ at: Int) -> (Int, Part)? {
    let closing = s.at(at + 1) == "/", from = at + (closing ? 2 : 1)
    guard let first = s.at(from), letter(first) else { return nil }
    let start = from + s[from...].prefix { letter($0) || ("0"..."9").contains($0) }.count
    var quote: Unicode.Scalar?, k = start
    while k < s.count {
        let c = s[k]
        if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == "<" { return nil } else if c == ">" {
            return (k + 1, .tag(name: string(s[from..<start]).lowercased(), attributes: Array(s[start..<k]), closing: closing))
        }
        k += 1
    }
    return nil
}

private func parts(_ page: String) -> [Part] {
    let s = Scalars(page.unicodeScalars), begin = Scalars("<!--".unicodeScalars), stop = Scalars("-->".unicodeScalars)
    var out: [Part] = [], text: Scalars = [], i = 0
    while i < s.count {
        guard s[i] == "<" else {
            text.append(s[i])
            i += 1
            continue
        }
        if s[i...].starts(with: begin), i + 4 < s.count, let end = ((i + 4)..<s.count).first(where: { s[$0] == "-" && s[$0...].starts(with: stop) }) {
            text += Scalars(repeating: " ", count: end + 3 - i)  // spaces are joined later
            i = end + 3
        } else if let (end, part) = tag(s, i) {
            out += [.text(text), part]
            (text, i) = ([], end)
        } else {
            text.append(s[i])
            i += 1
        }
    }
    return out + [.text(text)]
}

/// The lines of a formatted note of another app
public func noteOfPage(_ page: String) -> [NoteLine] {
    struct Inside { var name = "", style: NoteStyle = [], link = "", kind = LineKind.text, exact: Bool }  // exact: spaces and ends of lines stay
    let parts = parts(page)
    // If a page has no ends of lines of its own, those of its text are all it has.
    let exact = !parts.contains { if case .tag(let name, _, _) = $0 { name == "br" || blocks.contains(name) && name != "body" && name != "html" } else { false } }
    var stack = [Inside(exact: exact)], lists: [(numbers: Bool, next: Int)] = [], out: [NoteLine] = [], now = NoteLine()
    var waiting = false  // a new item of a list has no text yet

    func flush(always: Bool = false) {
        while var last = now.spans.last {
            while last.text.unicodeScalars.last == " " { last.text.unicodeScalars.removeLast() }
            if !last.text.isEmpty {
                now.spans[now.spans.count - 1] = last
                break
            }
            now.spans.removeLast()
        }
        if always || !now.spans.isEmpty {
            out.append(now)
            (now, waiting) = (NoteLine(), false)
        }
        if !waiting { now.kind = stack.last!.kind }
    }

    func put(_ text: some Sequence<Unicode.Scalar>) { now.spans.put(NoteSpan(decoded(string(text)), stack.last!.style, link: stack.last!.link)) }

    func say(_ text: Scalars) {
        if stack.last!.exact {
            for (n, line) in lines(string(text).replacingOccurrences(of: "\r\n", with: "\n")).enumerated() {
                if n > 0 { flush(always: true) }
                put(line.unicodeScalars)
            }
            return
        }
        var joined: Scalars = []
        for c in text {
            let c: Unicode.Scalar = c == "\t" || c == "\r" || c == "\n" ? " " : c
            if c != " " || joined.last != " " { joined.append(c) }
        }
        let skip = joined.first == " " && now.spans.last?.text.unicodeScalars.last.map { $0 == " " } != false
        put(joined.dropFirst(skip ? 1 : 0))
    }

    var skip: String?
    for part in parts {
        guard case .tag(let name, let attributes, let closing) = part else {
            if case .text(let text) = part, skip == nil { say(text) }
            continue
        }
        if let what = skip {
            if closing, name == what { skip = nil }
        } else if !closing, ["head", "style", "script", "title"].contains(name) {
            skip = name
        } else if name == "br" {
            flush(always: true)
        } else if closing {
            if blocks.contains(name) { flush() }
            if name == "ul" || name == "ol" { _ = lists.popLast() }
            if name == "li" { waiting = false }
            if let depth = stack.lastIndex(where: { $0.name == name }) { stack.removeSubrange(depth...) }
            if !waiting, now.spans.isEmpty { now = NoteLine(stack.last!.kind) }
        } else if !empty.contains(name) {
            var new = stack.last!
            if blocks.contains(name) { flush() }
            switch name {
            case "ul": lists.append((false, 1))
            case "ol":
                let first = attribute(attributes, "start")
                lists.append((true, first.count < 5 && first.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } ? Int(first) ?? 1 : 1))
            case "b", "strong": new.style.insert(.bold)
            case "i", "em": new.style.insert(.italic)
            case "u", "ins": new.style.insert(.underline)
            case "a": new.link = safeAddress(decoded(attribute(attributes, "href")))
            case "h1": (new.kind, new.exact) = (.heading, false)
            case "h2", "h3", "h4", "h5", "h6": (new.kind, new.exact) = (.subheading, false)
            case "pre": (new.kind, new.exact) = (.text, true)
            default: break
            }
            let css = decoded(attribute(attributes, "style")).lowercased().filter { !$0.isWhitespace }
            for rule in css.split(separator: ";") {
                guard let colon = rule.firstIndex(of: ":") else { continue }
                let value = String(rule[rule.index(after: colon)...].prefix { ("a"..."z").contains($0) || ("0"..."9").contains($0) })
                func set(_ style: NoteStyle, _ on: Bool) { if on { new.style.insert(style) } else { new.style.remove(style) } }
                switch rule[..<colon] {
                case "font-weight" where new.kind == .text && !value.isEmpty: set(.bold, ["bold", "bolder", "600", "700", "800", "900"].contains(value))
                case "font-style" where !value.isEmpty: set(.italic, value == "italic" || value == "oblique")
                case "text-decoration" where value.contains("underline") && new.link.isEmpty, "text-decoration-line" where value.contains("underline") && new.link.isEmpty: set(.underline, true)
                default: break
                }
            }
            new.name = name
            stack.append(new)
            if name == "li" {
                now = NoteLine(.bullet, level: max(lists.count - 1, 0))
                if let list = lists.last, list.numbers {
                    (now.kind, now.number) = (.number, list.next)
                    lists[lists.count - 1].next += 1
                }
                waiting = true
            } else if !waiting, now.spans.isEmpty {
                now = NoteLine(new.kind)
            }
        }
    }
    flush()
    out = out.map(\.tidy.withLinks)
    while out.last?.spans.isEmpty == true { out.removeLast() }
    return Array(out.drop { $0.spans.isEmpty })
}

private func attribute(_ attributes: Scalars, _ name: String) -> String {
    let wanted = Scalars(name.unicodeScalars), white: (Unicode.Scalar) -> Bool = { $0.properties.isWhitespace }
    var i = 0
    while i + wanted.count < attributes.count {
        let start = i
        i += 1
        guard start == 0 || white(attributes[start - 1]), string(attributes[start...].prefix(wanted.count)).lowercased() == name else { continue }
        var rest = attributes[(start + wanted.count)...].drop(while: white)
        guard rest.first == "=" else { continue }
        rest = rest.dropFirst().drop(while: white)
        guard let first = rest.first else { return "" }
        if first == "\"" || first == "'" { return string(rest.dropFirst().prefix { $0 != first }) }
        return string(rest.prefix { !white($0) && $0 != "\"" && $0 != "'" && $0 != ">" })
    }
    return ""
}

private func decoded(_ text: String) -> String {
    let s = Scalars(text.unicodeScalars)
    var out = String.UnicodeScalarView(), i = 0
    while i < s.count {
        let c: Unicode.Scalar = s[i] == "\u{a0}" ? " " : s[i]
        if c == "&", let end = s[(i + 1)...].prefix(10).firstIndex(of: ";"), let sign = entity(string(s[(i + 1)..<end])) {
            out.append(contentsOf: (sign == "\u{a0}" ? " " : sign).unicodeScalars)
            i = end + 1
        } else {
            out.append(c)
            i += 1
        }
    }
    return String(out)
}

private func entity(_ name: String) -> String? {
    guard name.hasPrefix("#") else { return names[name] }
    let hex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } == true, digits = name.dropFirst(hex ? 2 : 1)
    guard (1...7).contains(digits.count), digits.first != "+", digits.first != "-", let code = UInt32(digits, radix: hex ? 16 : 10) else { return nil }
    return code < 32 ? "" : Unicode.Scalar(code).map { String(Character($0)) } ?? ""
}
