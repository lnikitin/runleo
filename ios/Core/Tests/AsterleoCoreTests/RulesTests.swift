import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import AsterleoCore

final class RulesTests: XCTestCase {
    func testDays() {
        XCTAssertEqual(Day(1970, 1, 1).number, 0)
        XCTAssertEqual(Day(2026, 12, 25).weekday, 5)
        XCTAssertEqual(Day(1969, 12, 28).weekday, 7)
        XCTAssertEqual(Day(2026, 14, 0).iso, "2027-01-31")
        XCTAssertEqual(Day(iso: "2028-02-29T10:00")?.iso, "2028-02-29")
        XCTAssertNil(Day(iso: "tomorrow"))
        XCTAssertEqual(Day(2026, 12, 27).nextMonday.iso, "2026-12-28")
        XCTAssertEqual(Day(2026, 12, 28).nextMonday.iso, "2027-01-04")
        for n in stride(from: -200_000, to: 200_000, by: 37) {
            let p = Day(number: n).parts
            XCTAssertEqual(Day(p.year, p.month, p.day).number, n)
        }
        let zone = TimeZone(identifier: "Europe/Berlin")!
        // The clock goes back on 25 October 2026.
        let nine = Day(2026, 10, 24).date(9, 0, in: zone)
        XCTAssertEqual(nine.adding(days: 1, in: zone), Day(2026, 10, 25).date(9, 0, in: zone))
        XCTAssertEqual(Day(Date(milliseconds: 1_798_131_600_000), in: TimeZone(identifier: "Asia/Manila")!).iso, "2026-12-25")
    }

    func testIdentifiersMatchTheOtherApps() {
        XCTAssertEqual(Identifiers.named("abc/2026-12-25"), "d076ef4e-375b-5577-99c7-945e7fe00ab3")
        XCTAssertEqual(Identifiers.named(String(repeating: "д", count: 80) + "/myday"), "d065ac87-e326-540a-afa2-0baf554dd9c3")
        XCTAssertEqual(Identifiers.random().count, 36)
        XCTAssertEqual(UUID(uuidString: Identifiers.random())?.uuidString.isEmpty, false)
    }

    func testRecurrence() {
        func next(_ r: Recurrence, _ due: Day, _ today: Day? = nil) -> String { r.next(after: due, today: today ?? due).iso }
        XCTAssertEqual(next(.init(.daily, every: 3), Day(2026, 12, 30)), "2027-01-02")
        XCTAssertEqual(next(.weekdays, Day(2026, 12, 25)), "2026-12-28")
        XCTAssertEqual(next(.init(.weekly, every: 2, on: [1, 3]), Day(2026, 12, 23)), "2027-01-04")
        XCTAssertEqual(next(.init(.weekly), Day(2026, 12, 1), Day(2026, 12, 25)), "2026-12-29")  // skips missed ones
        let end = Recurrence(.monthly).anchored(to: Day(2026, 1, 31))
        XCTAssertEqual(next(end, Day(2026, 1, 31)), "2026-02-28")
        XCTAssertEqual(next(end, Day(2026, 2, 28)), "2026-03-31")
        XCTAssertEqual(next(Recurrence(.yearly).anchored(to: Day(2028, 2, 29)), Day(2028, 2, 29)), "2029-02-28")
        for r in [Recurrence.weekdays, end, .init(.daily, every: 5)] { XCTAssertEqual(Recurrence(r.encoded), r) }
        XCTAssertEqual(Recurrence(#"{"freq":"weekly","interval":0,"days":[5,1]}"#), .init(.weekly, on: [1, 5]))
        XCTAssertNil(Recurrence("{"))
        XCTAssertNil(Recurrence(nil))
    }

    func testJSONKeepsTypes() throws {
        let text = #"{"a":1,"b":true,"c":1.5,"d":null,"e":"ё","f":[0,false],"g":{"h":1766620800000}}"#
        let v = try JSONValue.parse(Data(text.utf8))
        XCTAssertEqual(v.object?["a"], 1)
        XCTAssertEqual(v.object?["a"], .double(1))
        XCTAssertEqual(Set([JSONValue.int(1), .double(1), 2]).count, 2)
        XCTAssertNotEqual(v.object?["b"], 1)
        XCTAssertEqual(v.object?["b"], true)
        XCTAssertEqual(v.object?["c"], .double(1.5))
        XCTAssertEqual(v.object?["f"], .array([0, false]))
        XCTAssertEqual(v.object?["g"]?.object?["h"]?.int, 1_766_620_800_000)
        XCTAssertEqual(try JSONValue.parse(v.data()), v)
    }
}

/// The rows of the account, which most tests are about
extension Database {
    var rows: [DataTable: [String: Row]] { main.rows }
    var cursor: String { main.cursor }
    var revision: Int64 { main.revision }
    func digest(_ keys: Keys) -> String { main.digest(keys) }
    mutating func merge(_ reply: Reply, sent: Changes, keys: Keys = Keys(secret: Data(count: 16))) { merge(nil, reply, sent: sent, keys: keys) }
}

func shared(_ name: String) -> JSONValue {
    let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    return try! JSONValue.parse(Data(contentsOf: root.appendingPathComponent("tests/\(name)")))
}

/// A database that has already received the default list.
func seeded() -> Database {
    var db = Database()
    db.signedIn(server: "https://s", username: "lev")
    let list: Row = ["id": "home", "name": "Задачи", "is_default": true, "position": 0, "updated_at": 1, "deleted": false, "rev": 1]
    db.merge(Reply(cursor: "1.1.x", items: [(.lists, list)]), sent: [:])
    return db
}

/// Rules that the server and all apps share: tests/rules.json.
final class SharedRulesTests: XCTestCase {
    private let rules = shared("rules.json").object!

    func testIdentifiers() {
        for (name, id) in rules["identifiers"]!.object! { XCTAssertEqual(Identifiers.named(name), id.string) }
    }

    func testRecurrence() throws {
        for c in rules["recurrence"]!.array!.map({ $0.object! }) {
            let rule = Recurrence(String(decoding: try c["rule"]!.data(), as: UTF8.self))!, due = Day(iso: c["due"]!.string!)!
            XCTAssertEqual(rule.next(after: due, today: c["today"]?.string.flatMap(Day.init(iso:)) ?? due).iso, c["next"]!.string, "\(c)")
        }
    }

    private func cases(_ key: String) -> [Row] { rules[key]!.array!.map { $0.object! } }
    private func cases(_ part: String, _ key: String) -> [Row] { rules[part]!.object![key]!.array!.map { $0.object! } }

    private func line(_ v: JSONValue) -> NoteLine {
        let kinds: [String: LineKind] = ["text": .text, "h1": .heading, "h2": .subheading, "bullet": .bullet, "number": .number], v = v.object!
        let spans = v["spans"]!.array!.map(\.object!).map { s in
            NoteSpan(s["text"]!.string!, NoteStyle(["b": .bold, "i": .italic, "u": .underline].filter { s["style"]!.string!.contains($0.key) }.map(\.value)), link: s["link"]!.string!)
        }
        return NoteLine(kinds[v["kind"]!.string!]!, spans, level: Int(v["level"]!.int!), number: Int(v["number"]!.int!))
    }

    func testRecoveryCode() {
        for c in cases("codes") {
            let keys = Keys(code: c["code"]!.string!)!
            XCTAssertEqual(keys.secret.hex, c["secret"]!.string)
            XCTAssertEqual(keys.recoveryCode, c["code"]!.string)
            let typed = keys.qrText.lowercased().replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")
            XCTAssertEqual(Keys(code: " \(typed)\n"), keys)
        }
        for wrong in rules["wrong_codes"]!.array! { XCTAssertNil(Keys(code: wrong.string!)) }
    }

    func testEncryption() throws {
        let c = rules["encryption"]!.object!
        let keys = Keys(secret: Keys(code: cases("codes")[0]["code"]!.string!)!.secret)
        XCTAssertEqual(keys.secret.hex, c["secret"]!.string)
        XCTAssertEqual(keys.check, c["check"]!.string)
        for r in c["rows"]!.array!.map({ $0.object! }) {
            let table = DataTable(rawValue: r["table"]!.string!)!, row = r["row"]!.object!
            XCTAssertEqual(keys.name(table, row["id"]!.string!), r["name"]!.string)
            let opened = keys.open(r["name"]!.string!, r["data"]!.string!)
            XCTAssertEqual(opened?.0, table)
            XCTAssertEqual(opened?.1, row)
        }
        for f in c["foreign"]!.array!.map({ $0.array! }) { XCTAssertNil(keys.open(f[0].string!, f[1].string!)) }
        let row: Row = ["id": "t", "title": "Паспорт", "updated_at": 1, "rev": 7, "base": .object(["note": "private"])], name = keys.name(.tasks, "t")
        let sealed = try keys.seal(.tasks, row)
        XCTAssertEqual(keys.open(name, sealed)?.1, ["id": "t", "title": "Паспорт", "updated_at": 1])
        XCTAssertNotEqual(sealed, try keys.seal(.tasks, row))
        XCTAssertEqual(sealed.count, try keys.seal(.tasks, row.merging(["title": "Билеты и паспорт"]) { $1 }).count)
        XCTAssertNil(Keys.new().open(name, sealed))
    }

    func testProtection() async throws {
        for c in rules["protected"]!.array!.map({ $0.array! }) { XCTAssertEqual(API.isProtected(c[0].string!), c[1].bool, c[0].string!) }
        do {
            _ = try await API(server: "http://todo.example.com").login(username: "lev", password: "x", device: "")
            XCTFail("sent")
        } catch { XCTAssertEqual(error as? APIError, .notProtected) }
    }

    func testAnOldVersionDoesNotComeBack() {
        let c = rules["rollback"]!.object!
        var db = seeded()
        let before = db.pending
        func give(_ name: String, _ rev: Int64) {
            db.merge(Reply(cursor: "\(rev).\(rev).x", items: [(.tasks, c[name]!.object!.merging(["rev": .int(rev)]) { $1 })]), sent: [:])
        }
        give("known", 5)
        XCTAssertEqual(db.pending, before)
        give("older", 6)
        XCTAssertEqual(db.rows[.tasks]?["r1"]?.wire, c["known"]!.object)
        XCTAssertEqual(db.rows[.tasks]?["r1"]?.rev, 6)
        XCTAssertEqual(db.pending, before + 1)
        db.setClock(server: 9_000_000_000_000_000, asked: 0)
        XCTAssertLessThan(abs(db.time() + db.clock - 4_102_444_800_000), 10_000)
    }

    func testMerge() {
        for c in cases("merge") {
            let merged = Row.merge(local: c["local"]!.object!, remote: c["remote"]!.object!, linear: c["linear"]?.bool == true, copied: c["copied"]?.bool == true)
            XCTAssertEqual(merged, c["result"]!.object!, c["name"]!.string!)
        }
    }

    func testActivity() {
        for c in cases("activity", "happened") {
            let old = c["old"]?.object.flatMap { $0.isDeleted ? nil : Before(done: $0["is_completed"]?.bool == true, assignee: $0["assigned_to"]?.string) }
            let found = c["new"]!.object!.happened(after: old, me: "me", since: c["since"]!.int!).map { [$0.deed.rawValue, $0.who] }
            XCTAssertEqual(found, c["result"]?.array?.compactMap(\.string), "\(c)")
        }
        for c in cases("activity", "worth") { XCTAssertEqual(c["row"]!.object!.isWorthTelling(me: "me", told: c["told"]!.int!), c["result"]?.bool, "\(c)") }
    }

    func testNotes() {
        for c in cases("notes") { XCTAssertEqual(mergeText(base: c["base"]!.string!, ours: c["ours"]!.string!, theirs: c["theirs"]!.string!), c["result"]!.string) }
        let people = ["Анна Петрова", "Lev", "Петя", "anna"].map { Person(id: $0, name: $0) }
        for c in cases("marks", "read") {
            let lines = c["lines"]!.array!.map(line)
            XCTAssertEqual(readNote(c["note"]!.string!), lines, "\(c)")
            XCTAssertEqual([plainNote(c["note"]!.string!), writeNote(lines)], [c["plain"]!.string!, c["again"]!.string!], "\(c)")
        }
        for c in cases("marks", "write") { XCTAssertEqual(writeNote(c["lines"]!.array!.map(line)), c["note"]!.string, "\(c)") }
        for c in cases("marks", "edited") { XCTAssertEqual(editedNote(c["note"]!.string!, c["lines"]!.array!.map(line)), c["result"]!.string, "\(c)") }
        for c in cases("marks", "received") {
            let given = c["given"]!.array!.map { $0.string! }, found = received(title: given[0], text: given[1], address: given[2])
            XCTAssertEqual([found.title, found.note], c["result"]!.array!.map { $0.string! }, "\(c)")
        }
        for c in cases("marks", "pages") { XCTAssertEqual(writeNote(noteOfPage(c["page"]!.string!)), c["note"]!.string, "\(c)") }
        for c in cases("mentions") {
            let found = mention(c["text"]!.string!, people).map { JSONValue.array([.string($0.rest), .array($0.found.map { .string($0.name) })]) }
            XCTAssertEqual(found ?? .null, c["result"], "\(c)")
        }
        for c in cases("tones") {
            XCTAssertEqual(tones(c["members"]!.array!.map { $0.string! }).map { JSONValue($0) }, c["result"]!.array!, "\(c)")
        }
        for c in cases("joined") { XCTAssertEqual(joinText(c["a"]!.string!, c["b"]!.string!), c["result"]!.string) }
        for c in cases("versions") { XCTAssertEqual((["note": c["note"]!, "updated_at": c["at"]!] as Row).version, c["mark"]!.string) }
        XCTAssertEqual(mergeText(base: "a\r\nb", ours: "a\r\nb\nc", theirs: "a\nb"), "a\nb\nc")
    }

    /// How files are sealed and named, and which fields of a row are files
    func testFiles() throws {
        func bytes(_ hex: JSONValue?) -> Data {
            let digits = hex!.string!.compactMap(\.hexDigitValue)
            return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
        }
        let c = rules["files"]!.object!, whole = Data((0..<Int64(1 << 20) + 5).map { UInt8($0 * $0 % 251) })
        for x in c["parts"]!.array!.map({ $0.object! }) {
            let size = x["size"]!.int!, n = Int(x["part"]!.int!), f = Attachment(id: c["id"]!.string!, name: "", size: size, key: bytes(c["key"]), at: 0)
            let text = whole[min(n << 20, Int(size))..<min((n + 1) << 20, Int(size))], sealed = try f.seal(n, text, nonce: bytes(c["nonce"]))
            XCTAssertEqual([x["length"]!.int, x["sealed"]!.int], [f.length, Int64(sealed.count)])
            XCTAssertEqual(SHA256.hash(data: sealed).hex, x["sha256"]!.string)
            XCTAssertEqual(f.open(n, sealed), Data(text))
            let longer = Attachment(id: f.id, name: "", size: size + (1 << 15), key: f.key, at: 0)
            for wrong in [f.open(n + 1, sealed), f.open(n, sealed.dropFirst()), longer.open(n, sealed), f.open(0, Data())] { XCTAssertNil(wrong) }
        }
        for x in c["imported"]!.array!.map({ $0.object! }) {
            let own = Keys(secret: bytes(x["secret"])).file(x["source"]!.string!)
            XCTAssertEqual([own.id, own.key.urlSafe], [x["id"]!.string, x["key"]!.string])
        }
        let row = c["row"]!.object!, deleted = row.adding(["deleted": true])
        XCTAssertEqual(row.files.map { JSONValue.object($0.row.adding(["id": .string($0.id)])) }, c["files"]!.array!)
        XCTAssertEqual([row.neededFiles, deleted.neededFiles], [c["needed"]!.array!.compactMap(\.string), []])
        XCTAssertEqual([.object(deleted.wire), .object(row.wire)], c["wire"]!.array!)
        for x in c["names"]!.array!.map({ $0.array! }) { XCTAssertEqual(fileName(x[0].string!), x[1].string) }
        for x in c["sizes"]!.array!.map({ $0.array! }) {
            let (text, isMB) = sizeText(x[0].int!)
            XCTAssertEqual([text, isMB ? "MB" : "KB"], [x[1].string, x[2].string])
        }
    }

    func testRoomForFiles() throws {
        var db = seeded()
        let id = db.addTask("Налоги")!, mb: Int64 = 1 << 20
        func room(_ used: Int64) -> Room { Room(["used": .int(used), "limit": .int(250 * mb), "file": .int(50 * mb), "task": .int(50 * mb)]) }
        XCTAssertFalse(db.allowsFiles)
        db.setRoom(room(100))
        XCTAssertTrue(db.allowsFiles)
        XCTAssertEqual([db.checkFile(id, size: 50 * mb), db.checkFile(id, size: 50 * mb + 1)], [nil, .large])
        db.addUpload(id, Attachment(id: String(repeating: "0", count: 32), name: "1.pdf", size: 30 * mb, key: Data(count: 32), at: 0))
        XCTAssertEqual([db.checkFile(id, size: 20 * mb), db.checkFile(id, size: 21 * mb)], [nil, .task])
        db.setRoom(room(215 * mb))
        XCTAssertEqual([db.checkFile("another", size: 5 * mb), db.checkFile("another", size: 6 * mb)], [nil, .full])
        // The data file keeps what is waiting, and another account does not get it.
        var again = try Database(data: db.data())
        XCTAssertEqual(again.uploads, db.uploads)
        XCTAssertEqual(again.room, db.room)
        again.removeFile(db.uploads[0].file.id, from: id)
        XCTAssertEqual([again.uploads(of: id).count, again.uploads.count], [0, 1])  // the server has to hear of it
        again.signOut()
        XCTAssertTrue(again.uploads.isEmpty && again.room == nil)
    }

    func testDigest() {
        let c = rules["digest"]!.object!, keys = Keys.new()
        var db = Database()
        let items = c["items"]!.array!.map { $0.object! }
        db.merge(Reply(cursor: "1.1.x", damaged: Dictionary(uniqueKeysWithValues: items.map { ($0["id"]!.string!, $0["rev"]!.int!) })), sent: [:], keys: keys)
        XCTAssertEqual(db.digest(keys), c["sum"]!.string)
    }

    func testImportFromToDo() {
        let c = rules["todo"]!.object!
        let data = MicrosoftToDo.convert(c["lists"]!.array!.map { $0.object! }, home: c["home"]!.string!, local: TimeZone(identifier: c["zone"]!.string!)!)
        for (table, rows) in c["rows"]!.object! {
            let made = data.rows[DataTable(rawValue: table)!] ?? []
            XCTAssertEqual(made.count, rows.array!.count)
            for (a, b) in zip(made, rows.array!) { XCTAssertEqual(a, b.object!) }
        }
        XCTAssertEqual(data.recurrence, c["look"]!.object!["recurrence"]!.array!.map { $0.string! })
        XCTAssertEqual(data.attachments, c["look"]!.object!["attachments"]!.array!.map { $0.string! })
        for x in c["again"]!.array!.map({ $0.object! }) {
            XCTAssertEqual(x["old"]!.object!.imported(.tasks, x["new"]!.object!), x["fields"]!.object!, x["name"]!.string!)
        }
        var db = Database()
        db.settle()
        XCTAssertEqual(db.bring(data), Brought(added: 18))
        XCTAssertEqual(db.bring(data), Brought(same: 18))
        let first = db.tasks[0]
        db.delete(.tasks, first.id)
        XCTAssertEqual(db.bring(data), Brought(same: 17, deleted: 1))
        XCTAssertNil(db.task(first.id))
        XCTAssertEqual(db.bring(data, restore: true), Brought(added: 1, same: 17))
        XCTAssertEqual(db.task(first.id)?.title, first.title)
    }

    /// What a device did in the simulations of server/tests/test_model.py, step by step.
    func testHistories() {
        func table(_ v: JSONValue) -> DataTable { DataTable(rawValue: v.string!)! }
        for history in shared("histories.json").array!.map({ $0.object! }) {
            var db = Database(), sent: [Int64: [DataTable: [Row]]] = [:]
            db.signedIn(server: "s", username: "u")
            for (i, step) in history["steps"]!.array!.map({ $0.object! }).enumerated() {
                let place = "history \(history["seed"]!), step \(i)", time = step["at"]!.int!, fields = step["fields"]?.object ?? [:]
                db.time = { time }
                if let x = step["add"]?.array { db.add(table(x[0]), id: x[1].string!, fields) }
                if let x = step["edit"]?.array { db.edit(table(x[0]), x[1].string!, fields) }
                if let id = step["note"]?.string { db.setNote(id, step["text"]!.string!, from: step["start"]!.string!) }
                if let request = step["send"]?.object {
                    XCTAssertEqual(request["cursor"]!.string, db.cursor, place)
                    let mine = db.outgoing()
                    sent[Int64(i)] = mine
                    var expected: [RowID: Row] = [:], actual: [RowID: Row] = [:]
                    for x in request["items"]!.array!.map({ $0.array! }) {
                        expected[RowID(table: table(x[0]), id: x[2].object!["id"]!.string!)] = x[2].object!.merging(["rev": x[1]]) { $1 }
                    }
                    for (t, rows) in mine { for r in rows { actual[RowID(table: t, id: r["id"]!.string!)] = r.wire.merging(["rev": .int(max(r.rev, 0))]) { $1 } } }
                    XCTAssertEqual(actual, expected, place)
                }
                if let number = step["take"]?.int, let r = step["reply"]?.object {
                    var reply = Reply(cursor: r["cursor"]!.string!, more: r["more"]!.bool!, reset: r["reset"]!.bool!, now: r["now"]!.int!, copy: r["copy"]!.int!)
                    for x in r["accepted"]!.array!.map({ $0.array! }) { reply.accepted[RowID(table: table(x[0]), id: x[1].string!)] = x[2].int! }
                    for x in r["items"]!.array!.map({ $0.array! }) { reply.items.append((table(x[0]), x[2].object!.merging(["rev": x[1]]) { $1 })) }
                    db.merge(reply, sent: sent[number]!)
                    db.setClock(server: reply.now, asked: history["steps"]!.array![Int(number)].object!["at"]!.int!)
                }
                if step["settle"] != nil { db.settle() }
                for (t, rows) in step["rows"]?.object ?? [:] {
                    for (id, expected) in rows.object! { XCTAssertEqual(db.rows[DataTable(rawValue: t)!]?[id], expected.object, "\(place), \(t) \(id)") }
                }
                if let pending = step["pending"]?.int { XCTAssertEqual(db.pending, Int(pending), place) }
            }
        }
    }
}

/// The server has taken everything in.
func accept(_ db: inout Database, _ sent: [DataTable: [Row]]? = nil) {
    let sent = sent ?? db.outgoing()
    var rev = db.revision, accepted: [RowID: Int64] = [:]
    for (t, rows) in sent {
        for r in rows {
            rev += 1
            accepted[RowID(table: t, id: r["id"]!.string!)] = rev
        }
    }
    db.merge(Reply(cursor: "\(rev).\(rev).x", accepted: accepted), sent: sent)
}

final class DatabaseTests: XCTestCase {
    let today = Day(2026, 12, 25)

    func testRepeatingTask() {
        var db = seeded()
        let zone = TimeZone.current
        let id = db.addTask("Аренда", due: Day(2026, 1, 31), reminder: Day(2026, 1, 31).date(9, 0, in: zone), recurrence: .init(.monthly))!
        db.addStep("Перевести", to: id)
        let now = Day(2026, 1, 31).date(12)
        var other = db
        db.setDone(id, true, now: now)
        other.setDone(id, true, now: now.addingTimeInterval(60))
        let next = db.open(in: .planned)[0]
        XCTAssertEqual(next.due?.iso, "2026-02-28")
        XCTAssertEqual(next.reminder, Day(2026, 2, 28).date(9, 0, in: zone))
        XCTAssertEqual(next.recurrence?.day, 31)
        XCTAssertEqual(db.steps(of: next.id).map(\.isDone), [false])
        XCTAssertNil(db.task(id)?.recurrence)
        XCTAssertEqual(other.open(in: .planned)[0].id, next.id)
        db.setDone(id, false)
        db.setDone(id, true, now: now)
        XCTAssertEqual(db.tasks.count, 2)
    }

    func testDueDateAndRepeat() {
        var db = seeded()
        let id = db.addTask("Т", recurrence: .init(.monthly), today: Day(2026, 12, 31))!
        XCTAssertEqual(db.task(id)?.due?.iso, "2026-12-31")
        db.setDue(id, Day(2027, 1, 15))
        XCTAssertEqual(db.task(id)?.recurrence?.day, 15)
        db.setDue(id, nil)
        XCTAssertNil(db.task(id)?.recurrence)
        db.setRecurrence(id, .init(.daily), today: today)
        XCTAssertEqual(db.task(id)?.due, today)
    }

    func testAssignedTasks() {
        var db = seeded()
        let list = shareAList(&db)
        let a = db.addTask("Билеты", list: list, assignee: "m2")!, b = db.addTask("Отель", list: list)!
        func who(_ id: String) -> String? { db.assignee(db.task(id)!)?.name }
        func mine() -> [String] { db.open(in: .assigned, today: today).map(\.id) }
        XCTAssertEqual([who(a), who(b)], ["Анна Петрова", nil])
        XCTAssertEqual(mine(), [])
        db.assign(b, to: "m1")
        XCTAssertEqual(mine(), [b])
        db.setDone(b, true)
        XCTAssertEqual([db.completer(db.task(b)!)?.name, db.completer(db.task(a)!)?.name], ["Лев", nil])
        XCTAssertEqual(mine(), [])
        // Somebody who has gone, and a list with other members
        db.assign(a, to: "m9")
        XCTAssertNil(who(a))
        db.assign(a, to: "m1")
        db.edit(.tasks, a, ["list_id": .string(db.defaultList!.id)])
        XCTAssertNil(who(a))
        XCTAssertEqual(mine(), [])
    }

    /// The settings are the same on all devices, and they do what those of Microsoft To Do do.
    func testChoices() {
        var db = seeded()
        func ids(_ view: ViewRef? = nil, _ day: Day? = nil) -> [String] { db.open(in: view ?? .list(db.defaultList!.id), today: day ?? today).map(\.id) }
        let a = db.addTask("А")!, b = db.addTask("Б")!
        XCTAssertEqual(ids(), [b, a])  // new ones first
        db.setImportant(a, true)
        XCTAssertEqual(ids(), [a, b])  // an important one goes to the top
        db.choose(.newBelow, true)
        db.choose(.importantFirst, false)
        let c = db.addTask("В")!
        db.setImportant(c, true)
        XCTAssertEqual(ids(), [a, b, c])
        XCTAssertEqual(Choice.allCases.map(db.chosen), [true, false, true, false, false])

        // Due today: in My Day by itself, unless it is sent away
        db.setDue(b, today)
        XCTAssertEqual([ids(.myDay), db.suggestions(today: today).due.map(\.id)], [[], [b]])
        db.choose(.dueInMyDay, true)
        XCTAssertEqual([ids(.myDay), db.suggestions(today: today).due.map(\.id), ids(.myDay, today + 1)], [[b], [], []])
        db.setMyDay(b, false, today: today)
        XCTAssertEqual(ids(.myDay), [])
        XCTAssertNil(db.task(b)!.myDay)
        db.setDue(b, today + 1)
        XCTAssertEqual(ids(.myDay, today + 1), [b])
        db.setMyDay(b, true, today: today + 1)
        db.choose(.dueInMyDay, false)
        XCTAssertEqual(ids(.myDay, today + 1), [b])

        let all: [ViewRef] = [.myDay, .important, .planned, .completed]
        db.hide(.important, true)
        XCTAssertEqual(all.map { db.shows($0, today: today) }, [true, false, true, true])
        db.choose(.hideEmpty, true)
        XCTAssertEqual(all.map { db.shows($0, today: today) }, [true, false, true, false])
        db.hide(.important, false)
        db.setTheme(of: .important, "ocean")
        XCTAssertTrue(db.shows(.important, today: today) && !db.hides(.important))

        db.setCategories(a, ["Дом", " дача ", "Дом", " "])
        db.setCategories(b, ["Работа"])
        XCTAssertEqual([db.task(a)!.categories, db.categories], [["Дом", "дача"], ["дача", "Дом", "Работа"]])
        XCTAssertEqual(db.search("РАБО").inside.map(\.task.id), [b])
        XCTAssertEqual(["Дом", "Работа", "Red category"].map(categoryTone), [0, 6, 4])
    }

    func testViews() {
        var db = seeded()
        let work = db.addList("Работа")
        let a = db.addTask("Б", important: true, myDay: true, today: today)!
        let b = db.addTask("А", list: work, due: today - 1)!
        let c = db.addTask("В", list: work, myDay: true, today: today - 1)!
        XCTAssertEqual(db.open(in: .myDay, today: today).map(\.id), [a])
        XCTAssertEqual(db.open(in: .important).map(\.id), [a])
        XCTAssertEqual(db.open(in: .planned).map(\.id), [b])
        XCTAssertEqual(db.open(in: .all).map(\.id), [a, c, b])  // by list, new ones first
        let s = db.suggestions(today: today)
        XCTAssertEqual([s.due.map(\.id), s.earlier.map(\.id), s.recent.map(\.id)], [[b], [c], []])
        db.edit(.lists, work, ["sort_by": "title"])
        XCTAssertEqual(db.open(in: .list(work)).map(\.title), ["А", "В"])
        db.setDone(b, true)
        XCTAssertEqual(db.done(in: .list(work)).map(\.id), [b])
        db.addStep("купить билеты", to: c)
        db.edit(.tasks, a, ["note": "первая\nномер Билета 5"])
        XCTAssertEqual(Set(db.search(" билет ").inside.map(\.text)), ["купить билеты", "номер Билета 5"])
        db.deleteList(work)
        XCTAssertEqual(db.tasks.map(\.id), [a])
    }

    func testReorder() {
        var db = seeded()
        let ids = (0..<4).map { db.addTask("\($0)")! }.reversed() as [String]
        XCTAssertEqual(db.tasks.map(\.id), ids)
        db.reorder(.tasks, db.tasks, from: 0, to: 2)
        XCTAssertEqual(db.tasks.map(\.id), [ids[1], ids[2], ids[0], ids[3]])
        for _ in 0..<60 { db.reorder(.tasks, db.tasks, from: 3, to: 1) }  // the gaps run out
        XCTAssertEqual(Set(db.tasks.map(\.position)).count, 4)
        db.reorder(.tasks, db.tasks, from: 1, to: 0)
        db.reorder(.tasks, db.tasks, from: 0, to: 3)
        XCTAssertEqual(Set(db.tasks.map(\.id)), Set(ids))
    }

    func testEditDuringARequest() {
        var db = seeded()
        let id = db.addTask("Старое")!
        accept(&db)
        XCTAssertEqual(db.pending, 0)
        db.edit(.tasks, id, ["title": "Первое", "extra": 5])
        let sent = db.outgoing()
        db.edit(.tasks, id, ["title": "Новое"])  // while the request is on its way
        db.setNote(id, "текст", from: "")
        accept(&db, sent)
        XCTAssertEqual(db.task(id)?.title, "Новое")
        let row = db.outgoing()[.tasks]![0]
        XCTAssertEqual(row["extra"], 5)  // unknown fields are kept
        XCTAssertEqual(row.rev, db.revision)
        XCTAssertEqual(row["base"]?.object?["note"], "")
        accept(&db)
        XCTAssertTrue(db.outgoing().isEmpty && db.rows[.tasks]![id]!["base"] == nil)
        db.edit(.tasks, id, ["title": "Новое"])
        db.setNote(id, "текст", from: "")
        XCTAssertEqual(db.pending, 0)  // nothing has changed
    }

    func testNoteChangedWhileTheUserWasTyping() {
        var db = seeded()
        let id = db.addTask("Т")!
        db.setNote(id, "молоко", from: "")
        db.setNote(id, "молоко\nхлеб", from: "молоко")
        db.setNote(id, "чай\nмолоко", from: "молоко")  // from another window that has not seen the bread
        XCTAssertEqual(db.task(id)?.note, "чай\nмолоко\nхлеб")
    }

    func testDifferentFieldsOnTwoDevices() {
        var db = seeded()
        let id = db.addTask("Билеты")!
        accept(&db)
        var other = db
        db.edit(.tasks, id, ["is_important": true])
        other.setDue(id, today)
        // The edit of the other device arrives first and is later than ours.
        db.merge(Reply(cursor: "9.9.x", items: [(.tasks, other.outgoing()[.tasks]![0].wire.merging(["rev": 9]) { $1 })]), sent: [:])
        XCTAssertTrue(db.task(id)!.isImportant)
        XCTAssertEqual(db.task(id)!.due, today)
        XCTAssertEqual(db.outgoing()[.tasks]?.map(\.rev), [9])
    }

    func testUndoOfADeletionIsAnEdit() {
        var db = seeded()
        let id = db.addTask("Билеты")!
        db.addTask("Другая")
        accept(&db)
        db.reorder(.tasks, db.tasks, from: 1, to: 0)  // the last change before the deletion is only a move
        let before = db.task(id)!
        db.delete(.tasks, id)
        let deletion = db.outgoing()[.tasks]![0].wire
        XCTAssertNil(deletion["title"])  // deleted means deleted
        accept(&db)
        XCTAssertNil(db.rows[.tasks]![id]!["title"])
        db.restore(before)
        let back = db.outgoing()[.tasks]![0]
        XCTAssertEqual(back["title"], "Билеты")
        XCTAssertEqual(Row.merge(local: back, remote: deletion, linear: true, copied: false)["deleted"], false)
    }

    func testRefusedRowsDoNotBlockTheOthers() {
        var db = seeded()
        let bad = db.addTask("bad")!
        db.merge(Reply(cursor: "2.2.x", rejected: [RowID(table: .tasks, id: bad)]), sent: db.outgoing())
        XCTAssertTrue(db.outgoing().isEmpty && !db.isWaiting() && db.pending == 1)
        db.addTask("good")
        XCTAssertEqual(db.outgoing()[.tasks]?.map { $0["title"]?.string }, ["good"])
        db.edit(.tasks, bad, ["title": "better"])
        XCTAssertEqual(db.outgoing()[.tasks]?.count, 2)
    }

    func testDamagedAndForgottenRows() throws {
        var db = seeded()
        let keys = Keys.new(), id = db.addTask("Т")!, old = db.addTask("Старая")!
        accept(&db)
        let sum = db.digest(keys)
        // The row on the server cannot be read, but it is here: it goes there again.
        db.merge(Reply(cursor: "7.7.x", damaged: [keys.name(.tasks, id): 7, "unknown": 6]), sent: [:], keys: keys)
        XCTAssertEqual(db.outgoing()[.tasks]?.map(\.rev), [7])
        XCTAssertNotEqual(db.digest(keys), sum)
        accept(&db)
        // Old deletions are only remembered by their names.
        db.delete(.tasks, old)
        accept(&db)
        let before = db.digest(keys)
        db.time = { Date().milliseconds + 61 * 24 * 3_600_000 }
        db.main.forgetDeletions(keys, now: db.time())
        XCTAssertNil(db.rows[.tasks]![old])
        XCTAssertEqual(db.digest(keys), before)
        XCTAssertEqual(try Database(data: db.data()).digest(keys), before)
    }

    func testSettling() {
        var db = Database()
        db.signedIn(server: "s", username: "u")
        XCTAssertNil(db.addTask("Т"))
        db.settle()
        XCTAssertTrue(db.defaultList?.isDefault == true && db.pending == 1)
        db.settle()
        XCTAssertEqual(db.pending, 1)
        let list = db.addList("Л")
        db.addTask("Т", list: list)
        db.delete(.lists, list)  // another device has deleted it with the tasks that it knew
        db.settle()
        XCTAssertEqual(db.tasks[0].listID, db.defaultList!.id)
    }

    func testAListIsDeletedAfterItsTasks() {
        var db = seeded()
        let list = db.addList("Л")
        for n in 0..<5 { db.addTask("\(n)", list: list) }
        accept(&db)
        db.deleteList(list)
        XCTAssertNil(db.main.outgoing(limit: 5, held: { _, _ in false })[.lists])
        XCTAssertEqual(db.main.outgoing(limit: 6, held: { _, _ in false })[.lists]?.count, 1)
    }

    func testDeviceClock() {
        var db = seeded()
        db.time = { 1_000_000 }
        db.setClock(server: 9_000_000, asked: 1_000_000)
        let id = db.addTask("Т")!
        XCTAssertEqual(db.task(id)?.row.updated, 9_000_000)
        db.setClock(server: 1_000_500, asked: 1_000_000)
        XCTAssertEqual(db.clock, 500)
        // The answer was ten seconds on its way.
        db.time = { 1_010_000 }
        db.setClock(server: 1_000_700, asked: 1_000_000)
        XCTAssertEqual(db.clock, 500)
    }

    func testFileOfTheFirstVersion() throws {
        let text = #"{"rows":{"lists":[{"id":"d","is_default":true,"updated_at":1}],"tasks":[{"id":"t","list_id":"d","title":"Old","updated_at":5}]},"dirty":{"tasks":["t"]},"rev":7,"server":"https://s","username":"lev","session":"x","settings":{"lang":"ru"}}"#
        let db = try Database(data: Data(text.utf8))
        XCTAssertTrue(db.hasAccount && db.cursor.isEmpty && db.pending == 2)  // everything is compared with the server
        XCTAssertEqual(try Database(data: db.data()).task("t")?.title, "Old")
    }

    func testStorageIsSharedBetweenProcesses() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = Storage(directory: dir), widget = Storage(directory: dir)
        app.edit { $0 = seeded(); $0.touched = true }
        let id = app.edit { $0.addTask("Из приложения")! }
        widget.edit { $0.setDone(id, true) }
        app.edit { $0.edit(.tasks, id, ["title": "Правка"]) }
        XCTAssertTrue(widget.read().task(id)!.isDone)
        XCTAssertEqual(widget.read().task(id)!.title, "Правка")
        let group = DispatchGroup()
        for n in 0..<40 {
            DispatchQueue.global().async(group: group) { _ = (n % 2 == 0 ? app : widget).edit { $0.addTask("\(n)") } }
        }
        group.wait()
        XCTAssertEqual(app.read().tasks.count, 41)
        // A damaged file: the previous copy is used.
        try Data("{".utf8).write(to: dir.appendingPathComponent("asterleo.json"))
        XCTAssertGreaterThanOrEqual(Storage(directory: dir).read().tasks.count, 40)
    }

    func testReminders() {
        var db = seeded()
        let now = today.date(12)
        for n in 0..<70 { db.addTask("\(n)", reminder: now.addingTimeInterval(Double(70 - n) * 60)) }
        db.addTask("прошло", reminder: now.addingTimeInterval(-60))
        let r = db.reminders(after: now)
        XCTAssertEqual(r.count, 60)
        XCTAssertEqual(r[0].title, "69")
    }

    func testThemes() {
        var db = seeded()
        db.setTheme(of: .myDay, "ocean")
        db.setTheme(of: .list("home"), "forest")
        XCTAssertEqual(db.theme(of: .myDay), "ocean")
        XCTAssertEqual(db.theme(of: .list("home")), "forest")
        XCTAssertNil(db.theme(of: .planned))
        XCTAssertEqual(db.outgoing()[.views]?[0]["id"]?.string, Identifiers.named("home/myday"))
    }

    func testAddresses() {
        XCTAssertEqual(API.normalize(" todo.example.com// "), "https://todo.example.com")
        XCTAssertEqual(API.normalize("http://192.168.1.10:8080"), "http://192.168.1.10:8080")
    }
}

/// A list of the user, who is "m1" there, and of two others called Anna
func shareAList(_ db: inout Database) -> String {
    let list = "0000000a-0000-4000-8000-00000000000a"
    db.enter(list, Data(repeating: 7, count: 16), ["epoch": 1, "member": "m1", "owner": true])
    db.shared[list]!.store.put(.lists, ["id": .string(list), "updated_at": 1, "name": "Поездка"])
    for (id, name) in [("m1", "Лев"), ("m2", "Анна Петрова"), ("m3", "Анна")] {
        db.shared[list]!.store.put(.people, ["id": .string(id), "updated_at": 1, "name": .string(name)])
    }
    return list
}
