import XCTest
@testable import RunLeoCore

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

/// A database that has already received the default list.
func seeded() -> Database {
    var db = Database()
    db.signedIn(server: "https://s", username: "lev")
    let list: Row = ["id": "home", "name": "Задачи", "is_default": true, "position": 0, "updated_at": 1, "deleted": false]
    db.merge(Reply(cursor: "1.1.x", changes: ["lists": .array([.object(list)])]), sent: [:])
    return db
}

/// Rules that the server and all apps share: tests/rules.json.
final class SharedRulesTests: XCTestCase {
    private static func shared(_ name: String) -> JSONValue {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        return try! JSONValue.parse(Data(contentsOf: root.appendingPathComponent("tests/\(name)")))
    }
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

    func testMerge() {
        for c in rules["merge"]!.array!.map({ $0.object! }) {
            let a = c["a"]!.object!, b = c["b"]!.object!
            for (local, remote) in [(a, b), (b, a)] {
                let merged = Row.merge(local: local, remote: remote) ?? remote
                var expected = c["result"]!.object!
                // The text of a deleted row that comes from the server is empty and stays empty.
                if expected.isDeleted, merged["title"] == "" { expected["title"] = "" }
                XCTAssertEqual(merged, expected, c["name"]!.string!)
            }
        }
    }

    func testUnsent() {
        for c in rules["unsent"]!.array!.map({ $0.object! }) {
            XCTAssertEqual(Row.merge(local: c["local"]!.object!, remote: c["remote"]!.object!), c["result"]!.object, c["name"]!.string!)
        }
    }

    func testDigest() {
        var d = rules["digest"]!.object!
        let sum = d.removeValue(forKey: "sum")?.string
        var db = Database()
        db.merge(Reply(cursor: "1.1.x", changes: d), sent: [:])
        XCTAssertEqual(db.digest(), sum)
    }

    /// What a device did in the simulations of server/tests/test_model.py, step by step.
    func testHistories() {
        for history in Self.shared("histories.json").array!.map({ $0.object! }) {
            var db = Database(), sent: [Int64: [DataTable: [Row]]] = [:], reading = false
            db.signedIn(server: "s", username: "u")
            for (i, step) in history["steps"]!.array!.map({ $0.object! }).enumerated() {
                let place = "history \(history["seed"]!), step \(i)", time = step["at"]!.int!, fields = step["fields"]?.object ?? [:]
                db.time = { time }
                if let id = step["add"]?.string { db.add(.tasks, id: id, fields) }
                if let id = step["edit"]?.string { db.edit(.tasks, id, fields) }
                if let id = step["note"]?.string { db.setNote(id, step["text"]!.string!, from: step["start"]!.string!) }
                if let request = step["send"]?.object {
                    XCTAssertEqual(request["cursor"]!.string, db.cursor, place)
                    if db.cursor.isEmpty { reading = true }
                    let mine = reading ? [:] : db.outgoing()
                    sent[Int64(i)] = mine
                    for t in [DataTable.lists, .tasks] {
                        func ordered(_ rows: [Row]) -> [Row] { rows.sorted { $0["id"]!.string! < $1["id"]!.string! } }
                        let expected = (request["changes"]!.object![t.rawValue]?.array ?? []).map { $0.object! }
                        XCTAssertEqual(ordered(mine[t] ?? []), ordered(expected), place)
                    }
                }
                if let number = step["take"]?.int, let r = step["reply"]?.object {
                    let reply = Reply(cursor: r["cursor"]!.string!, more: r["more"]!.bool!, reset: r["reset"]!.bool!, changes: r["changes"]!.object!, now: r["now"]!.int!)
                    db.merge(reply, sent: sent[number]!)
                    db.setClock(server: reply.now)
                    reading = reply.more && (reading || reply.reset)
                    for (id, expected) in step["rows"]!.object! { XCTAssertEqual(db.rows[.tasks]?[id], expected.object, "\(place), task \(id)") }
                    XCTAssertEqual(db.pending, Int(step["pending"]!.int!), place)
                }
            }
        }
    }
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

    private func answer(_ db: inout Database, _ tasks: [Row], sent: [DataTable: [Row]] = [:], reset: Bool = false) {
        db.merge(Reply(cursor: "9.9.x", reset: reset, changes: ["tasks": .array(tasks.map { .object($0) })]), sent: sent)
    }

    /// The server accepts everything as it is.
    private func accept(_ db: inout Database) {
        let sent = db.outgoing()
        db.merge(Reply(cursor: "9.9.x", changes: sent.reduce(into: Row()) { $0[$1.key.rawValue] = .array($1.value.map { .object($0) }) }), sent: sent)
    }

    func testEditDuringARequest() {
        var db = seeded()
        let id = db.addTask("Старое")!
        var sent = db.outgoing()
        answer(&db, sent[.tasks]!.map { $0.merging(["extra": 5]) { $1 } }, sent: sent)
        XCTAssertEqual(db.pending, 0)
        db.edit(.tasks, id, ["title": "Первое"])
        sent = db.outgoing()
        db.edit(.tasks, id, ["title": "Новое"])  // while the request is on its way
        answer(&db, sent[.tasks]!, sent: sent)
        XCTAssertEqual(db.task(id)?.title, "Новое")
        XCTAssertEqual(db.pending, 1)
        XCTAssertEqual(db.outgoing()[.tasks]?[0]["extra"], 5)  // unknown fields are kept
        accept(&db)
        db.edit(.tasks, id, ["title": "Новое"])
        XCTAssertEqual(db.pending, 0)  // nothing has changed
        answer(&db, [], reset: true)
        XCTAssertEqual(db.pending, 2)  // a restored server gets everything again
        db.signedIn(server: "https://s", username: "anna")
        XCTAssertTrue(db.tasks.isEmpty && db.cursor.isEmpty && db.pending == 0)
    }

    func testDifferentFieldsOnTwoDevices() {
        var db = seeded()
        let id = db.addTask("Билеты")!
        accept(&db)
        var other = db
        db.edit(.tasks, id, ["is_important": true])
        other.setDue(id, today)
        // The edit of the other device arrives first and is later than ours.
        answer(&db, other.outgoing()[.tasks]!)
        XCTAssertTrue(db.task(id)!.isImportant)
        XCTAssertEqual(db.task(id)!.due, today)
        XCTAssertEqual(db.pending, 1)
    }

    func testNotesAreJoinedByTheServer() {
        var db = seeded()
        let id = db.addTask("Т")!
        accept(&db)
        db.setNote(id, "a", from: "")
        db.setNote(id, "a\nb", from: "a")
        XCTAssertEqual(db.outgoing()[.tasks]?[0]["base"]?.object?["note"], "")
        let sent = db.outgoing()
        db.setNote(id, "a\nb\nc", from: "a\nb")
        answer(&db, sent[.tasks]!.map { $0.filter { $0.key != "base" } }, sent: sent)
        XCTAssertEqual(db.outgoing()[.tasks]?[0]["base"]?.object?["note"], "a\nb")
        XCTAssertEqual(db.task(id)?.note, "a\nb\nc")
        accept(&db)
        XCTAssertEqual(db.pending, 0)
    }

    func testUndoOfADeletionIsAnEdit() {
        var db = seeded()
        let id = db.addTask("Билеты")!
        db.addTask("Другая")
        accept(&db)
        db.reorder(.tasks, db.tasks, from: 1, to: 0)  // the last change before the deletion is only a move
        let before = db.task(id)!
        db.delete(.tasks, id)
        let deletion = db.outgoing()[.tasks]!.first { $0["id"]?.string == id }!
        accept(&db)
        db.restore(before)
        let back = db.outgoing()[.tasks]![0]
        XCTAssertNil(back["stamps"])  // all its fields are new, none of them is older than the deletion
        XCTAssertEqual(Row.merge(local: back, remote: deletion)?["deleted"], false)
    }

    func testRefusedRowsDoNotBlockTheOthers() {
        var db = seeded()
        let bad = db.addTask("bad")!
        db.merge(Reply(cursor: "2.2.x", rejected: [bad]), sent: db.outgoing())
        XCTAssertTrue(db.outgoing().isEmpty)
        db.addTask("good")
        XCTAssertEqual(db.outgoing()[.tasks]?.map { $0["title"]?.string }, ["good"])
        db.edit(.tasks, bad, ["title": "better"])
        XCTAssertEqual(db.outgoing()[.tasks]?.count, 2)
    }

    func testAListIsDeletedAfterItsTasks() {
        var db = seeded()
        let list = db.addList("Л")
        for n in 0..<5 { db.addTask("\(n)", list: list) }
        accept(&db)
        db.deleteList(list)
        XCTAssertNil(db.outgoing(limit: 5)[.lists])
        XCTAssertEqual(db.outgoing(limit: 6)[.lists]?.count, 1)
    }

    func testDeviceClock() {
        var db = seeded()
        db.time = { 1_000_000 }
        db.setClock(server: 9_000_000)
        let id = db.addTask("Т")!
        XCTAssertEqual(db.task(id)?.row.updated, 9_000_000)
        db.setClock(server: 1_000_500)
        XCTAssertEqual(db.clock, 0)
    }

    func testFileOfTheFirstVersion() throws {
        let text = #"{"rows":{"lists":[{"id":"d","is_default":true,"updated_at":1}],"tasks":[{"id":"t","list_id":"d","title":"Old","updated_at":5}]},"dirty":{"tasks":["t"]},"rev":7,"server":"https://s","username":"lev","session":"x","settings":{"lang":"ru"}}"#
        let db = try Database(data: Data(text.utf8))
        XCTAssertTrue(db.hasAccount && db.cursor.isEmpty && db.pending == 1)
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
        try Data("{".utf8).write(to: dir.appendingPathComponent("runleo.json"))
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
