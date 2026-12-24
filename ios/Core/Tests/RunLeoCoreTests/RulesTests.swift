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
    db.merge(["lists": .array([.object(list)])], revision: 1, reset: false, sent: [:])
    return db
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

    func testMergeKeepsNewerEdits() {
        var db = seeded()
        let id = db.addTask("Старое")!
        let sent = db.outgoing()
        db.edit(.tasks, id, ["title": "Новое"])  // while the request is on its way
        db.merge(["tasks": .array(sent[.tasks]!.map { .object($0.merging(["extra": 5]) { $1 }) })], revision: 7, reset: false, sent: sent)
        XCTAssertEqual(db.task(id)?.title, "Новое")
        XCTAssertEqual(db.pending, 1)
        var row = db.outgoing()[.tasks]![0]
        row["updated_at"] = .int(row["updated_at"]!.int! + 1)
        row["title"] = "С сервера"
        row["extra"] = 5
        db.merge(["tasks": .array([.object(row)])], revision: 8, reset: false, sent: [:])
        XCTAssertEqual(db.task(id)?.title, "С сервера")
        XCTAssertEqual(db.pending, 0)
        db.edit(.tasks, id, ["title": "С сервера"])
        XCTAssertEqual(db.pending, 0)  // nothing has changed
        db.setMyDay(id, true)
        XCTAssertEqual(db.outgoing()[.tasks]?[0]["extra"], 5)  // unknown fields are kept
        db.merge([:], revision: 2, reset: true, sent: db.outgoing())
        XCTAssertEqual(db.pending, 2)  // a restored server gets everything again
        db.signedIn(server: "https://s", username: "anna")
        XCTAssertTrue(db.tasks.isEmpty && db.revision == 0)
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
