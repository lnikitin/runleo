import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AsterleoCore

final class MemoryTokens: TokenStore, @unchecked Sendable {
    private var value: String?, secrets: [String: Data] = [:]
    func token() -> String? { value }
    func setToken(_ token: String?) { value = token }
    func secret(of account: String) -> Data? { secrets[account] }
    func setSecret(_ secret: Data?, of account: String) { secrets[account] = secret }

    /// What the user has written down on the first device. The tests of the app itself need it, too.
    static var code: String {
        get { (try? String(contentsOfFile: "/tmp/asterleo-code", encoding: .utf8)) ?? "" }
        set { try? newValue.write(toFile: "/tmp/asterleo-code", atomically: true, encoding: .utf8) }
    }
}

private extension Syncer {
    func start(_ server: String) async throws {
        signIn(try await API(server: server).login(username: "test", password: "test-password", device: "swift"))
        do {
            try await sync()
            MemoryTokens.code = keys!.recoveryCode  // the first device has made the key
        } catch APIError.needsKey {
            guard let keys = Keys(code: MemoryTokens.code), try await unlock(keys) else { return XCTFail("wrong code") }
            try await sync()
        }
    }
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
        return z ^ z >> 31
    }
}

/// Runs against server/tests/chaos.py when ASTERLEO_TEST_SERVER is set.
final class ServerTests: XCTestCase {
    var server = ""

    private let environment = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        guard let s = environment["ASTERLEO_TEST_SERVER"] else { throw XCTSkip("no server") }
        server = s
        #if os(Linux)
        try await chaos("rate=0&polite")
        #else
        try await chaos("rate=0")
        #endif
    }

    private func chaos(_ query: String) async throws { _ = try await URLSession.shared.data(from: URL(string: "\(server)/chaos?\(query)")!) }

    /// A phone. Its clock may be wrong, and its app may be closed at any moment.
    private final class Phone: @unchecked Sendable {
        let tokens = MemoryTokens(), folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), skew: Int64
        private(set) var syncer: Syncer
        var db: Database { syncer.storage.read() }

        init(_ server: String, skew: Int64 = 0) async throws {
            self.skew = skew
            syncer = Syncer(storage: Storage(directory: folder) { Date().milliseconds + skew }, tokens: tokens)
            try await syncer.start(server)
        }

        /// Of another user, with the key from the first device
        init(_ server: String, skew: Int64, user: String, keys: Keys?) async throws {
            self.skew = skew
            syncer = Syncer(storage: Storage(directory: folder) { Date().milliseconds + skew }, tokens: tokens)
            syncer.signIn(try await API(server: server).login(username: user, password: "test-password", device: "swift"))
            if let keys { _ = try await syncer.unlock(keys) }
            try await syncer.sync()
        }

        func restart() {
            let skew = skew
            syncer = Syncer(storage: Storage(directory: folder) { Date().milliseconds + skew }, tokens: tokens)
        }

        @discardableResult
        func edit<T>(_ body: (inout Database) -> T) -> T { syncer.storage.edit(body) }
    }

    /// The import brings the files of To Do, but only once, and not those that the user has removed here.
    func testFilesFromMicrosoft() async throws {
        guard let address = environment["ASTERLEO_TEST_MICROSOFT"] else { throw XCTSkip("no server") }
        let a = try await Phone(server), b = try await Phone(server), microsoft = MicrosoftToDo(TodoAccess(client: "client", tenant: "common"), login: address, graph: address + "/v1.0")
        a.edit { db in for t in db.tasks { db.delete(.tasks, t.id) } }
        func bring(_ d: Phone, goOn: Bool = true) async throws -> [Int] {
            var data = MicrosoftToDo.convert(try await microsoft.read("plain"), home: d.db.defaultList!.id)
            XCTAssert(data.hasFiles)
            let rows = data
            d.edit { _ = $0.bring(rows, restore: true) }
            let added = await d.syncer.files.bring(microsoft, token: "plain", &data) { _, all in goOn && all == 1 }
            return [added, data.attachments.count]
        }
        func rent(_ d: Phone) -> TaskItem { d.db.tasks.first { $0.title == "Оплатить аренду" }! }
        var results = [try await bring(a, goOn: false)]
        for _ in 0..<2 { results.append(try await bring(a)) }
        XCTAssertEqual(results, [[0, 1], [3, 0], [0, 0]])  // skipped, brought, on their way
        try await a.syncer.sync()
        try await a.syncer.files.send()
        try await a.syncer.sync()
        try await b.syncer.sync()
        let files = rent(b).files.sorted { $0.name < $1.name }
        XCTAssertEqual(files.map(\.name), ["Квитанция_ март.jpg", "Пустой.txt", "Счёт 42.pdf"])
        XCTAssertEqual(files.map(\.size), [40_000, 0, 2_900_000])
        let name = Data("Счёт 42.pdf".utf8), url = try await b.syncer.files.fetch(files[2])
        XCTAssertEqual(try Data(contentsOf: url), Data((0..<2_900_000).map { name[$0 % name.count] }))
        let id = rent(b).id
        b.edit { $0.removeFile(files[2].id, from: id) }
        let again = try await bring(b)
        XCTAssertEqual(again + [rent(b).files.count], [0, 0, 2])
        a.edit { $0.delete(.tasks, id) }
        try await a.syncer.sync()
    }

    /// Files are sent and opened over a bad connection, and the app is closed in the middle.
    func testFilesArrive() async throws {
        let grain: Int64 = 1 << 14, a = try await Phone(server), b = try await Phone(server)
        func keep(_ what: () async throws -> Bool) async throws {
            for _ in 0..<500 {
                if (try? await what()) == true { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("it does not work")
        }
        a.edit { db in for t in db.tasks { db.delete(.tasks, t.id) } }
        try await a.syncer.sync()
        try await a.syncer.files.send()
        try await a.syncer.files.askRoom()
        let before = a.db.room!.used, tasks = (0..<3).map { n in a.edit { $0.addTask("File \(n)")! } }
        let content = [0, 5, 2_500_000].enumerated().map { n, size in Data((0..<Int64(size)).map { UInt8(($0 * $0 + Int64(n)) % 251) }) }
        for n in 0..<3 { try await a.syncer.files.add(content[n], as: "\(n).bin", to: tasks[n]) }
        let source = a.folder.appendingPathComponent("Copy.txt")
        try Data("copy".utf8).write(to: source)
        try await a.syncer.files.add(source, to: tasks[1])
        try FileManager.default.removeItem(at: source)
        do {
            try await a.syncer.files.add(source, to: tasks[1])
            XCTFail("there is no such file")
        } catch { XCTAssertEqual(error, .unreadable) }
        try await a.syncer.sync()
        try await b.syncer.sync()
        XCTAssertEqual(b.db.task(tasks[2])!.files, [])  // not before it has arrived
        #if os(Linux)
        try await chaos("rate=0.3&polite")
        #else
        try await chaos("rate=0.3")
        #endif
        try? await a.syncer.files.send()
        a.restart()
        try await keep {
            try await a.syncer.files.send()
            try await a.syncer.sync()
            return a.db.uploads.isEmpty
        }
        try await keep {
            try await b.syncer.sync()
            return b.db.task(tasks[1])?.files.count == 2
        }
        for n in 0..<3 {
            let f = b.db.task(tasks[n])!.files[0]
            XCTAssertEqual(f.name, "\(n).bin")
            try await keep { try Data(contentsOf: await b.syncer.files.fetch(f)) == content[n] }
        }
        try await chaos("rate=0")
        try await a.syncer.files.askRoom()
        XCTAssertEqual(a.db.room!.used - before, (3 + 153) * grain)
        // One is removed, one goes with its task, and one is cancelled before it is sent.
        let copy = a.db.task(tasks[1])!.files.first { $0.name == "Copy.txt" }!
        try await a.syncer.files.add(Data("no".utf8), as: "no", to: tasks[0])
        a.edit { db in
            db.removeFile(copy.id, from: tasks[1])
            db.removeFile(db.uploads[0].file.id, from: tasks[0])
            db.delete(.tasks, tasks[2])
        }
        try await a.syncer.sync()
        try await a.syncer.files.send()
        try await b.syncer.sync()
        XCTAssertEqual([a.db.room!.used - before, Int64(a.db.uploads.count), Int64(b.db.task(tasks[1])!.files.count)], [2 * grain, 0, 1])
        do {
            _ = try await b.syncer.files.fetch(Attachment(id: String(repeating: "0", count: 32), name: "x", size: 5, key: copy.key, at: 0))
            XCTFail("there is no such file")
        } catch { XCTAssertEqual(error as? APIError, .server(404)) }
        func copies() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: b.folder.appendingPathComponent("files").path).count) ?? 0 }
        XCTAssertEqual(copies(), 3)
        b.syncer.files.tidy()
        XCTAssertEqual(copies(), 2)
        b.syncer.signOut()
        XCTAssertEqual(copies(), 0)
        print("files have arrived over a bad connection")
    }

    /// Five devices edit the same tasks while requests get lost, apps are closed, clocks are wrong and the server is
    /// restored from a copy. At the end everyone must have the same data and every edit.
    func testNothingIsLostOnABadConnection() async throws {
        var dice = Dice(state: environment["ASTERLEO_TEST_SEED"].flatMap(UInt64.init) ?? 7)
        var phones: [Phone] = []
        for skew in [0, 40 * 60_000, -3 * 3_600_000, 700, -86_400_000] as [Int64] { phones.append(try await Phone(server, skew: skew)) }
        let home = phones[0].db.defaultList!.id
        // Few tasks: the phones often change the same one.
        phones[0].edit { db in
            for t in db.tasks { db.delete(.tasks, t.id) }
            for n in 0..<8 { db.addTask("start \(n)", list: home) }
        }
        for p in phones { try await p.syncer.sync() }

        struct Key: Hashable { var id: String, field: String }
        var written: [Key: [(time: Int64, value: String)]] = [:]
        var deleted: [String: Int64] = [:], edited: [String: Int64] = [:], lines: [String: Set<String>] = [:]
        var removed: [(Phone, TaskItem)] = [], syncs: [Task<Void, Never>] = []
        let began = Date().milliseconds, length = Int64((environment["ASTERLEO_TEST_SECONDS"].flatMap(Double.init) ?? 20) * 1000)
        var counter = 0, copied = false, restored = false
        try await chaos("rate=0.45")
        while Date().milliseconds < began + length {
            let p = phones.randomElement(using: &dice)!, now = Date().milliseconds, db = p.db
            counter += 1
            let n = counter
            func wrote(_ id: String, _ field: String, _ value: String) {
                written[Key(id: id, field: field), default: []].append((now, value))
                edited[id] = now
            }
            if let t = db.tasks.randomElement(using: &dice) {
                switch Int.random(in: 0..<12, using: &dice) {
                case 0, 1: if db.tasks.count < 12, let id = p.edit({ $0.addTask("new \(n)", list: home) }) { wrote(id, "title", "new \(n)") }
                case 2, 3: p.edit { $0.edit(.tasks, t.id, ["title": .string("title \(n)")]) }; wrote(t.id, "title", "title \(n)")
                case 4: p.edit { $0.edit(.tasks, t.id, ["is_important": .bool(!t.isImportant)]) }; wrote(t.id, "important", "\(!t.isImportant)")
                case 5: let due = Day(2027, 1, 1) + n; p.edit { $0.setDue(t.id, due) }; wrote(t.id, "due", due.iso)
                case 6, 7:
                    p.edit { $0.setNote(t.id, t.note.isEmpty ? "line \(n)" : t.note + "\nline \(n)", from: t.note) }
                    edited[t.id] = now
                    lines[t.id, default: []].insert("line \(n)")
                case 8: p.edit { $0.setDone(t.id, !t.isDone) }; wrote(t.id, "done", "\(!t.isDone)")
                case 9 where Int.random(in: 0..<4, using: &dice) == 0:
                    // Moving a task is not an edit that brings it back, but undoing the deletion is.
                    p.edit { db in db.reorder(.tasks, db.tasks, from: db.tasks.firstIndex { $0.id == t.id }!, to: 0) }
                    removed.append((p, p.db.task(t.id)!))
                    p.edit { $0.delete(.tasks, t.id) }
                    deleted[t.id] = now
                case 10 where Int.random(in: 0..<3, using: &dice) == 0: p.restart()  // the app was closed and opened again
                case 11 where !removed.isEmpty && Bool.random(using: &dice):
                    let (phone, before) = removed.removeLast()
                    if phone.db.task(before.id) == nil { phone.edit { $0.restore(before) }; edited[before.id] = now }
                default: break
                }
            }
            // Often the next edit comes before the sync has finished, and sometimes the sync is broken off.
            if Int.random(in: 0..<3, using: &dice) > 0 {
                let s = p.syncer, check = Int.random(in: 0..<10, using: &dice) == 0
                syncs.append(Task { try? await s.sync(check: check) })
            }
            #if !os(Linux)  // URLSession crashes there when a request is cancelled at a bad moment
            if Int.random(in: 0..<8, using: &dice) == 0 { syncs.suffix(3).randomElement(using: &dice)?.cancel() }
            #endif
            try await Task.sleep(for: .milliseconds(Int.random(in: 0..<60, using: &dice)))
            let part = Double(Date().milliseconds - began) / Double(length)
            if !copied, part > 0.35 { try await chaos("copy"); copied = true }
            if !restored, part > 0.7 { try await chaos("restore"); restored = true }
        }
        for s in syncs { await s.value }
        try await chaos("rate=0")
        for _ in 0..<3 { for p in phones { try await p.syncer.sync(check: true) } }
        let db = phones[0].db
        print("\(counter) actions, \(db.tasks.count) tasks")
        for p in phones {
            XCTAssertEqual(p.db.pending, 0)
            XCTAssertEqual(p.db.digest(p.syncer.keys!), db.digest(p.syncer.keys!))
            for (a, b) in zip(p.db.tasks, db.tasks) where a != b {
                XCTFail("\(a.row.filter { b.row[$0.key] != $0.value }) \(b.row.filter { a.row[$0.key] != $0.value })")
            }
            XCTAssertEqual(p.db.tasks.count, db.tasks.count)
        }
        // Two devices may set the same field almost at once; which of them is later is known only up to the clocks.
        let close: Int64 = 2500
        for (key, writes) in written where deleted[key.id] == nil {
            guard let t = db.task(key.id) else { XCTFail("task \(key.id) is lost: \(writes)"); continue }
            let value = switch key.field {
            case "title": t.title
            case "important": "\(t.isImportant)"
            case "due": t.due?.iso ?? ""
            default: "\(t.isDone)"
            }
            let possible = writes.filter { $0.time >= writes.last!.time - close }.map(\.value)
            XCTAssertTrue(possible.contains(value), "\(key.field) of \(key.id) is \(value), not \(possible)")
        }
        for (id, expected) in lines where deleted[id] == nil {
            let note = Set(db.task(id)?.note.components(separatedBy: "\n") ?? [])
            XCTAssertTrue(note.isSuperset(of: expected), "\(expected.subtracting(note)) are not in the note of \(id)")
        }
        for (id, time) in deleted {
            let later = edited[id] ?? 0
            if later > time + close { XCTAssertNotNil(db.task(id), "\(id) was edited after it had been deleted") }
            if later < time - close { XCTAssertNil(db.task(id), "\(id) was deleted") }
        }
    }

    /// Three people with two phones each, on a bad connection: they share lists, join them, change the secret and edit the same
    /// tasks, while syncs are running. The server is restored from a copy in between.
    private final class Ear: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func hear(_ news: [Activity]) { lock.withLock { all += news.map { "\($0.deed) \($0.who) \($0.title)" } } }
        func take() -> [String] { lock.withLock { defer { all = [] }; return all } }
    }

    /// What the others do in a shared list is told once, also if a part of the app that Apple wakes up is faster than the app.
    func testOthersAreHeard() async throws {
        func person(_ skew: Int64) async throws -> Phone {
            let name = "h" + UUID().uuidString.prefix(8).lowercased()
            try await chaos("user=\(name)")
            return try await Phone(server, skew: skew, user: name, keys: nil)
        }
        let lev = try await person(0), anna = try await person(-3 * 3_600_000), app = Ear(), service = Ear()
        let woken = Syncer(storage: anna.syncer.storage, tokens: anna.tokens, makesKeys: false)
        anna.syncer.listen(others: true) { app.hear($0) }
        woken.listen { service.hear($0) }
        let list = lev.edit { db in
            let list = db.addList("Ремонт")
            db.addTask("Купить краску", list: list)
            return list
        }
        try await lev.syncer.sharing.share(list, as: "Лев")
        try await anna.syncer.sharing.join(ListLink(in: try await lev.syncer.sharing.link(to: list))!, as: "Анна")
        try await lev.syncer.sync()
        try await anna.syncer.sync()
        XCTAssertEqual(app.take(), [])

        lev.edit { $0.addTask("Дверь", list: list, assignee: anna.db.member(list)) }
        try await lev.syncer.sync()
        try await anna.syncer.sync()
        try await anna.syncer.sync()
        XCTAssertEqual(app.take(), ["assigned Лев Дверь"])

        lev.edit { db in db.setDone(db.tasks.first { $0.title == "Купить краску" }!.id, true) }
        try await lev.syncer.sync()
        try await woken.sync()
        try await anna.syncer.sync()
        XCTAssertEqual(service.take(), ["completed Лев Купить краску"])
        XCTAssertEqual(app.take(), [])
        XCTAssertEqual(anna.db.latestActivity(after: Date(timeIntervalSinceNow: -60))?.title, "Купить краску")
        try await woken.wake(at: nil)  // this server cannot do it, and that is no reason for an error
    }

    func testNothingIsLostBetweenPeople() async throws {
        var dice = Dice(state: (environment["ASTERLEO_TEST_SEED"].flatMap(UInt64.init) ?? 7) + 1000)
        var phones: [Phone] = []
        for (first, second) in [(0, 40 * 60_000), (-3 * 3_600_000, 700), (0, -86_400_000)] as [(Int64, Int64)] {
            let name = "p" + UUID().uuidString.prefix(8).lowercased()
            try await chaos("user=\(name)")
            let phone = try await Phone(server, skew: first, user: name, keys: nil)
            phones += [phone, try await Phone(server, skew: second, user: name, keys: phone.syncer.keys)]
        }
        let a = phones[0], b = phones[1], lists = a.edit { db in ["Поездка", "Дом"].map { db.addList($0) } }
        for (n, list) in lists.enumerated() { a.edit { db in for k in 0..<3 { db.addTask("start \(n)\(k)", list: list) } } }
        func link(_ list: String) async throws -> ListLink { ListLink(in: try await a.syncer.sharing.link(to: list))! }
        try await a.syncer.sharing.share(lists[0], as: "Лев")
        try await b.syncer.sync()
        for n in [2, 4] {
            try await phones[n].syncer.sharing.join(link(lists[0]), as: "Гость")
            try await phones[n + 1].syncer.sync()
            XCTAssertEqual(phones[n + 1].db.tasks.filter { $0.listID == lists[0] }.count, 3)
        }
        let look = try await phones[2].syncer.sharing.look(link(lists[0]))
        XCTAssertTrue(look.name == "Поездка" && look.people.count == 3 && look.tasks.count == 3)

        var titles: [String: [(time: Int64, value: String)]] = [:], lines: [String: Set<String>] = [:], moved: Set<String> = [], syncs: [Task<Void, Never>] = []
        let began = Date().milliseconds, length = Int64((environment["ASTERLEO_TEST_SECONDS"].flatMap(Double.init) ?? 20) * 1000)
        var counter = 0, copied = false, restored = false, deeds = [0, 0, 0]
        try await chaos("rate=0.3")
        while Date().milliseconds < began + length {
            let k = Int.random(in: 0..<6, using: &dice), p = phones[k], now = Date().milliseconds, db = p.db
            counter += 1
            let n = counter
            func tried(_ deed: Int, _ body: () async throws -> Void) async { if (try? await body()) != nil { deeds[deed] += 1 } }
            if let t = db.tasks.randomElement(using: &dice), let list = db.lists.randomElement(using: &dice)?.id {
                switch Int.random(in: 0..<24, using: &dice) {
                case 0...2: if db.tasks.count < 20, let id = p.edit({ $0.addTask("new \(n)", list: list) }) { titles[id] = [(now, "new \(n)")] }
                case 3...7:
                    p.edit { $0.edit(.tasks, t.id, ["title": .string("title \(n)")]) }
                    titles[t.id, default: []].append((now, "title \(n)"))
                case 8...11:
                    p.edit { $0.setNote(t.id, t.note.isEmpty ? "line \(n)" : t.note + "\nline \(n)", from: t.note) }
                    lines[t.id, default: []].insert("line \(n)")
                case 12, 13: p.edit { $0.setDone(t.id, !t.isDone) }
                case 14: p.edit { $0.edit(.tasks, t.id, ["is_important": .bool(!t.isImportant)]) }
                case 15 where t.listID != list && Bool.random(using: &dice):
                    p.edit { $0.edit(.tasks, t.id, ["list_id": .string(list)]) }
                    moved.insert(t.id)  // if others edit it in the old place at that moment, it stays there for them, too
                case 16: p.restart()
                case 17, 18: if k < 2 { await tried(0) { try await p.syncer.sharing.share(lists[1], as: "Лев") } }
                case 19, 20: if k > 1, a.db.shared[lists[1]] != nil, db.shared[lists[1]] == nil { await tried(1) { try await p.syncer.sharing.join(link(lists[1]), as: "Гость") } }
                case 21: if k < 2 { await tried(2) { try await p.syncer.sharing.remove([], from: lists[0]) } }
                default: break
                }
            }
            if Int.random(in: 0..<3, using: &dice) > 0 {
                let s = p.syncer, check = Int.random(in: 0..<10, using: &dice) == 0
                syncs.append(Task { try? await s.sync(check: check) })
            }
            #if !os(Linux)
            if Int.random(in: 0..<8, using: &dice) == 0 { syncs.suffix(3).randomElement(using: &dice)?.cancel() }
            #endif
            try await Task.sleep(for: .milliseconds(Int.random(in: 0..<60, using: &dice)))
            let part = Double(Date().milliseconds - began) / Double(length)
            if !copied, part > 0.35 { try await chaos("copy"); copied = true }
            if !restored, part > 0.7 { try await chaos("restore"); restored = true }
        }
        for s in syncs { await s.value }
        try await chaos("rate=0")
        for _ in 0..<4 { for p in phones { try await p.syncer.sync(check: true) } }
        print("\(counter) actions, with shared lists: shared \(deeds[0]), joined \(deeds[1]), new secrets \(deeds[2])")
        // Whoever has missed a new secret on the way gets a new link.
        for (n, p) in phones.enumerated() {
            for (list, s) in p.db.shared where s.locked {
                print("device \(n) needs a new link")
                try await p.syncer.sharing.join(link(list), as: "Снова")
            }
        }
        for _ in 0..<4 { for p in phones { try await p.syncer.sync(check: true) } }
        for n in [0, 2, 4] {
            XCTAssertEqual(phones[n].db.tasks, phones[n + 1].db.tasks)
            XCTAssertEqual(phones[n].db.lists, phones[n + 1].db.lists)
        }
        for list in lists {
            let all = phones.map(\.db).filter { $0.shared[list] != nil }.map { $0.tasks.filter { $0.listID == list && !moved.contains($0.id) }.map { [$0.id, $0.title, $0.note, "\($0.isDone)"] } }
            XCTAssertLessThanOrEqual(Set(all).count, 1, "\(all)")
        }
        XCTAssertTrue(phones[4].db.shared[lists[0]] != nil && phones.allSatisfy { $0.db.pending == 0 })
        let found = Dictionary(phones.flatMap { $0.db.tasks.map { ($0.id, $0) } }) { $1 }
        for (id, writes) in titles where !moved.contains(id) {
            guard let t = found[id] else { XCTFail("\(id) is lost: \(writes)"); continue }
            XCTAssertTrue(writes.contains { $0.time >= writes.last!.time - 2500 && $0.value == t.title }, "\(t.title) instead of \(writes)")
        }
        for (id, expected) in lines where !moved.contains(id) {
            let note = Set(found[id]?.note.components(separatedBy: "\n") ?? [])
            XCTAssertTrue(note.isSuperset(of: expected), "\(expected.subtracting(note)) are not in the note of \(id)")
        }
    }

    /// Right after the first sign-in several syncs start at once. All of them must use the same key.
    func testOneKeyForAnAccount() async throws {
        for _ in 0..<5 {
            let name = "u" + UUID().uuidString.prefix(8).lowercased(), tokens = MemoryTokens()
            try await chaos("user=\(name)")
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let syncer = Syncer(storage: Storage(directory: folder), tokens: tokens)
            syncer.signIn(try await API(server: server).login(username: name, password: "test-password", device: "swift"))
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<4 { group.addTask { try await syncer.sync() } }
                try await group.waitForAll()
            }
            let check = try await API(server: server).key(token: tokens.token()!)
            XCTAssertEqual(check, syncer.keys?.check)
            // The user starts over while syncs are running.
            try await withThrowingTaskGroup(of: Void.self) { group in
                for n in 0..<4 { group.addTask { if n == 1 { try await syncer.replaceKey() } else { try await syncer.sync() } } }
                try await group.waitForAll()
            }
            let new = try await API(server: server).key(token: tokens.token()!)
            XCTAssertNotEqual(new, check)
            XCTAssertEqual(new, syncer.keys?.check)
        }
    }

    func testChangesArriveAtOnce() async throws {
        let a = try await Phone(server), b = try await Phone(server)
        let live = [a, b].map { Live(syncer: $0.syncer) { _ in } }
        var jobs = live.map { l in Task { await l.run() } }
        func arrival(_ name: String, from: Phone, to: Phone, by: Live) async throws -> Int64 {
            let start = Date().milliseconds, id = from.edit { $0.addTask(name)! }
            by.nudge()
            while to.db.task(id) == nil {
                try await Task.sleep(for: .milliseconds(2))
                if Date().milliseconds - start > 30_000 { XCTFail("\(name) has not arrived"); break }
            }
            return Date().milliseconds - start
        }
        try await Task.sleep(for: .seconds(1.5))
        var times: [Int64] = []
        for n in 0..<20 {
            try await Task.sleep(for: .milliseconds(Int.random(in: 0..<300)))
            times.append(n % 2 == 0 ? try await arrival("a\(n)", from: a, to: b, by: live[0]) : try await arrival("b\(n)", from: b, to: a, by: live[1]))
        }
        times.sort()
        print("another device has an edit after \(times[10]) ms, at most \(times[19]) ms")
        XCTAssertTrue(times[10] < 500 && times[19] < 1500, "\(times)")
        // The network swallows a request, and nobody notices for some time.
        try await chaos("swallow=1")
        let lost = try await arrival("lost", from: a, to: b, by: live[0])
        print("after a lost request it is there after \(lost) ms")
        XCTAssertTrue((5000...9000).contains(lost), "\(lost)")
        // A third of the requests fail: it takes longer, but it never stops.
        try await chaos("rate=0.35")
        times = []
        for n in 0..<12 { times.append(try await arrival("bad\(n)", from: a, to: b, by: live[0])) }
        times.sort()
        print("on a bad connection after \(times[6]) ms, at most \(times[11]) ms")
        // The server is away for a while and comes back.
        try await chaos("copy&restore&rate=0")
        _ = try await arrival("after a restart", from: b, to: a, by: live[1])
        for j in jobs { j.cancel() }
        for j in jobs { await j.value }
        jobs = live.map { l in Task { await l.run() } }
        let after = try await arrival("after a change of the network", from: a, to: b, by: live[0])
        XCTAssertLessThan(after, 5000)
        for j in jobs { j.cancel() }
    }

    func device() async throws -> Syncer {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let s = Syncer(storage: Storage(directory: dir), tokens: MemoryTokens())
        try await s.start(server)
        return s
    }

    /// Another device has a newer app, which seals its rows in a way that this one does not know.
    func testANewerApp() async throws {
        let a = try await Phone(server), b = try await Phone(server)
        let task = a.edit { $0.addTask("Old")! }
        try await a.syncer.sync()
        try await b.syncer.sync()
        let keys = a.syncer.keys!, name = keys.name(.tasks, task), api = API(server: server), token = a.tokens.token()!
        func send(_ items: [Row] = []) async throws -> [Row] {
            let body: Row = ["protocol": 3, "key": .string(keys.check), "cursor": "", "items": .array(items.map { .object($0) })]
            return try await api.call("sync", body: body, who: .token(token))["items"]!.array!.map { $0.object! }
        }
        func stored(_ id: String) async throws -> Row { try await send().first { $0["id"] == .string(id) }! }
        let later = JSONValue.string("Ag" + String(repeating: "A", count: 82)), new = Identifiers.random().replacingOccurrences(of: "-", with: "")
        var rev = try await stored(name)["rev"]!
        _ = try await send([["id": .string(name), "rev": rev, "data": later], ["id": .string(new), "rev": 0, "data": later]])
        b.edit { $0.edit(.tasks, task, ["title": "Mine"]) }
        try await b.syncer.sync(check: true)
        let other = b.edit { $0.addTask("Other")! }
        try await b.syncer.sync(check: true)
        var data = try await stored(name)["data"]!
        XCTAssert(data == later && b.db.isBehind && b.db.pending == 1 && b.db.task(task)?.title == "Mine")
        try await a.syncer.sync(check: true)
        XCTAssert(a.db.task(other) != nil && a.db.task(task)?.title == "Old")
        // Even an app that starts again and compares everything leaves it alone.
        b.restart()
        try await b.syncer.sync(check: true)
        data = try await stored(name)["data"]!
        XCTAssert(data == later && b.db.isBehind)
        // The newer app has written the row the old way again: now both changes come together.
        rev = try await stored(name)["rev"]!
        _ = try await send([["id": .string(name), "rev": rev, "data": .string(try keys.seal(.tasks, a.db.main.row(.tasks, task)!.adding(["note": "from the new app"])))]])
        try await b.syncer.sync(check: true)
        try await a.syncer.sync(check: true)
        XCTAssert(a.db.task(task)?.title == "Mine" && b.db.pending == 0)
        rev = try await stored(new)["rev"]!
        _ = try await send([["id": .string(new), "rev": rev, "data": "AQ=="]])  // the server forgets it for the next tests
        try await b.syncer.sync(check: true)
        XCTAssertFalse(b.db.isBehind)
    }

    /// The user's own server has moved: the app says so, and goes over when the user agrees.
    func testAnotherAddress() async throws {
        Pages.all = ["old.example": (410, #"{"detail":"The server has moved","moved":"\#(server)"}"#)]
        let a = try await Phone(server), syncer = Syncer(storage: a.syncer.storage, tokens: a.tokens, session: Pages.session)
        await syncer.move(to: "https://old.example")
        let task = a.edit { $0.addTask("On the way")! }
        await expect(.moved(server)) { try await syncer.sync() }
        XCTAssertEqual(a.db.notice(.moved(server), today: Day(2027, 1, 1)), .moved(server))
        await syncer.move(to: server)
        try await syncer.sync(check: true)
        let b = try await Phone(server)
        XCTAssert(b.db.task(task)?.title == "On the way" && a.db.pending == 0)
    }

    func testLostCode() async throws {
        let a = try await device()
        let task = a.storage.edit { $0.addTask("Паспорт")! }
        try await a.sync()
        let b = try await device()
        XCTAssertEqual(b.storage.read().task(task)?.title, "Паспорт")
        let foreign = try await b.unlock(Keys.new())
        XCTAssertFalse(foreign)
        // The user starts over on one device; the other one needs the new code and keeps its tasks.
        let offline = a.storage.edit { $0.addTask("Без сети")! }
        try await b.replaceKey()
        try await b.sync()
        XCTAssertEqual(b.storage.read().settings[Syncer.codeSaved], false)
        for _ in 0..<2 { await expect(.needsKey) { try await a.sync() } }
        XCTAssertNil(a.keys)
        MemoryTokens.code = b.keys!.recoveryCode
        let known = try await a.unlock(b.keys!)
        XCTAssertTrue(known)
        for d in [a, b] { try await d.sync(check: true) }
        XCTAssertEqual(b.storage.read().task(offline)?.title, "Без сети")
        XCTAssertEqual(a.storage.read().tasks, b.storage.read().tasks)
        // A widget does not make keys.
        let widget = Syncer(storage: Storage(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), tokens: MemoryTokens(), makesKeys: false)
        widget.signIn(try await API(server: server).login(username: "test", password: "test-password", device: "widget"))
        await expect(.needsKey) { try await widget.sync() }
        a.storage.edit { db in db.tasks.forEach { db.delete(.tasks, $0.id) } }
        try await a.sync()
    }

    func testTwoDevices() async throws {
        let a = try await device(), b = try await device()
        let id = a.storage.edit { db -> String in
            let list = db.addList("Поездка")
            db.setTheme(of: .list(list), "ocean")
            db.setTheme(of: .myDay, "space")
            let id = db.addTask("Билеты", list: list, due: Day(2026, 12, 31), recurrence: .init(.yearly))!
            db.addStep("Паспорт", to: id)
            return id
        }
        try await a.sync()
        XCTAssertEqual(a.storage.read().pending, 0)
        try await b.sync()
        let got = b.storage.read()
        XCTAssertEqual(got.task(id)?.recurrence?.day, 31)
        XCTAssertEqual(got.steps(of: id).map(\.title), ["Паспорт"])
        XCTAssertEqual(got.theme(of: .myDay), "space")
        // Both finish the task offline: one next occurrence appears.
        let before = got.tasks.count
        a.storage.edit { $0.setDone(id, true) }
        b.storage.edit { $0.setDone(id, true) }
        try await a.sync()
        try await b.sync()
        try await a.sync()
        XCTAssertEqual(a.storage.read().tasks.count, before + 1)
        XCTAssertEqual(Set(a.storage.read().tasks), Set(b.storage.read().tasks))
        // The app and its widget sync at the same moment.
        let widget = Syncer(storage: a.storage, tokens: a.tokens)
        a.storage.edit { _ = $0.addTask("Одна") }
        async let x: Void = a.sync()
        async let y: Void = widget.sync()
        _ = try await (x, y)
        try await b.sync()
        XCTAssertEqual(Set(a.storage.read().tasks), Set(b.storage.read().tasks))
        a.storage.edit { db in db.tasks.forEach { db.delete(.tasks, $0.id) } }
        try await a.sync()
        try await b.sync()
        XCTAssertTrue(b.storage.read().tasks.isEmpty)
    }

    func testErrors() async throws {
        let api = API(server: server)
        await expect(.wrongPassword) { _ = try await api.login(username: "test", password: "no", device: "") }
        await expect(.signInFailed) { _ = try await api.exchange(code: "x", verifier: "y", device: "") }
        await expect(.offline) { _ = try await API(server: "http://127.0.0.1:1").authOptions() }
        let options = try await api.authOptions()
        XCTAssertFalse(options.apple)
        let a = try await device()
        a.tokens.setToken("expired")
        await expect(.unauthorized) { try await a.sync() }
        XCTAssertNil(a.tokens.token())
        XCTAssertTrue(a.storage.read().hasAccount)  // the data stays, the app asks to sign in again
    }

    private func expect(_ expected: APIError, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("no error")
        } catch { XCTAssertEqual(error as? APIError, expected) }
    }
}
