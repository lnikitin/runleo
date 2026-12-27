import XCTest
@testable import AsterleoCore

/// The same as NoteDraftTest.kt
final class NoteDraftTests: XCTestCase {
    private func draft(_ note: String, _ from: Int? = nil, _ to: Int? = nil) -> NoteDraft {
        var d = NoteDraft(note)
        if let from { (d.from, d.to) = (from, to ?? from) }
        return d
    }

    private func write(_ d: inout NoteDraft, _ text: String, typing: NoteStyle? = nil) {
        for c in text {
            let s = d.text as NSString
            d.type(s.replacingCharacters(in: NSRange(location: d.from, length: d.to - d.from), with: String(c)), from: d.from + String(c).utf16.count, to: d.from + String(c).utf16.count, typing: typing)
        }
    }

    private func back(_ d: inout NoteDraft) {
        let range = d.from < d.to ? NSRange(location: d.from, length: d.to - d.from) : (d.text as NSString).rangeOfComposedCharacterSequence(at: d.from - 1)
        d.type((d.text as NSString).replacingCharacters(in: range, with: ""), from: range.location, to: range.location)
    }

    private func after(_ d: NoteDraft, _ change: (inout NoteDraft) -> Void) -> NoteDraft {
        var d = d
        change(&d)
        return d
    }

    func testTyping() {
        var d = draft("")
        write(&d, "План на ")
        write(&d, "неделю", typing: .bold)
        write(&d, ", см. www.a.b", typing: [])
        write(&d, "\n- хлеб\n2 * 3\n")
        XCTAssertEqual(d.note(""), "План на **неделю**, см. www.a.b\n- хлеб\n- 2 * 3\n- ")
        XCTAssertEqual(after(d) { write(&$0, "\nконец") }.text, "План на неделю, см. www.a.b\n• хлеб\n• 2 * 3\nконец")
        XCTAssertEqual(after(draft("")) { write(&$0, "1. раз\nдва\n"); back(&$0) }.text, "1. раз\n2. два\n")
        XCTAssertEqual(after(draft("- a\n- b", 6)) { back(&$0) }.text, "• a\nb")
    }

    func testButtons() {
        let d = draft("один два три\nещё", 5, 8)
        XCTAssertEqual(after(d) { $0.toggle(.bold) }.note("один два три\nещё"), "один **два** три\nещё")
        XCTAssertEqual(after(d) { $0.toggle(.bold); $0.toggle(.bold) }.note(""), "один два три\nещё")
        XCTAssertEqual(after(d) { $0.link("https://a.b") }.note(""), "один [два](https://a.b) три\nещё")
        XCTAssertEqual(after(d) { $0.become(.heading) }.note(""), "# один два три\nещё")
        XCTAssertEqual(after(d) { $0.become(.subheading); $0.become(.text) }.note(""), "один два три\nещё")
        let all = draft("один два три\nещё", 0, 16)
        XCTAssertEqual(after(all) { $0.toggleList(.number) }.note(""), "1. один два три\n2. ещё")
        XCTAssertEqual(after(all) { $0.toggleList(.number); $0.toggleList(.bullet) }.note(""), "- один два три\n- ещё")
        XCTAssertEqual(after(all) { $0.toggleList(.bullet); $0.toggleList(.bullet) }.note(""), "один два три\nещё")
        XCTAssertEqual(after(all) { $0.toggleList(.bullet); $0.become(.subheading) }.note(""), "## один два три\n## ещё")
        XCTAssertEqual(after(draft("# a")) { write(&$0, "\nb") }.note(""), "# a\nb")
        XCTAssertEqual(after(draft("[a](https://b.c)")) { write(&$0, "d") }.note(""), "[a](https://b.c)d")
        // An address is a link by itself, also after it has been changed.
        XCTAssertEqual(after(draft("https://a.b/c", 12)) { write(&$0, "x") }.note(""), "https://a.b/xc")
        XCTAssertEqual(draft("https://a.b").link, "https://a.b")
        XCTAssertEqual(after(draft("[ab](https://a.b) e", 1)) { $0.link("https://c.d") }.note(""), "[ab](https://c.d) e")
        XCTAssertEqual(after(draft("a ")) { $0.link("https://c.d") }.note(""), "a https://c.d")
        XCTAssertEqual(after(draft("[ab](https://a.b) e", 1)) { $0.link("") }.note(""), "ab e")
    }

    /// Whatever happens, the text is what the field has, and the note says the same.
    func testAnything() {
        var r = Numbers(state: 5)
        let bits = ["a", "б ", "\n", "* ", "- ", "1. ", "• ", "**", "🙂", "https://a.b", "# ", " ", "x"]
        func some() -> String { (0..<Int.random(in: 0..<8, using: &r)).map { _ in bits.randomElement(using: &r)! }.joined() }
        for _ in 0..<2000 {
            let start = some()
            var d = NoteDraft(start)
            XCTAssertEqual(d.note(start), start)
            for _ in 0..<Int.random(in: 1..<12, using: &r) {
                let units = Array(d.text.utf16), whole = { (i: Int) in i < units.count && UTF16.isTrailSurrogate(units[i]) ? i - 1 : i }
                let a = whole(Int.random(in: 0...d.count, using: &r)), b = max(a, whole(Int.random(in: a...d.count, using: &r)))
                (d.from, d.to) = (a, b)
                switch Int.random(in: 0..<10, using: &r) {
                case 0: d.toggle([.bold, .italic, .underline].randomElement(using: &r)!)
                case 1: d.become([.text, .heading, .subheading].randomElement(using: &r)!)
                case 2: d.toggleList([.bullet, .number].randomElement(using: &r)!)
                case 3: d.link("https://x.y")
                case 4: if b > 0 { back(&d) }
                case 5: d.follow(some())
                default:
                    let bit = bits.randomElement(using: &r)!, n = a + bit.utf16.count
                    d.type((d.text as NSString).replacingCharacters(in: NSRange(location: a, length: b - a), with: bit), from: n, to: n)
                }
                XCTAssertEqual(d.stretches.last?.range.upperBound ?? 0, d.count)
                XCTAssertTrue(0 <= d.from && d.from <= d.to && d.to <= d.count)
            }
            let note = d.note(start)
            XCTAssertEqual(plainNote(note), d.text)
            XCTAssertEqual(NoteDraft(note).note(note), note)
        }
    }

    func testAddressesEndWithTheLine() {
        XCTAssertEqual(addresses("см. https://example.com/seats_1\nместо www.uzr.uz\nи"), [4..<31, 38..<48])
    }

    private struct Numbers: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }
}
