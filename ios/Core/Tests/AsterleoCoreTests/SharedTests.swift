import XCTest
@testable import AsterleoCore

/// Shared lists: the links and envelopes of tests/rules.json and the histories of tests/shared.json.
final class SharedTests: XCTestCase {
    private let rules = shared("rules.json").object!["shared"]!.object!
    private func cases(_ key: String) -> [Row] { rules[key]!.array!.map { $0.object! } }
    private static func keys(_ secret: JSONValue?) -> Keys { Keys(secret: Data(secret: secret!.string!)!) }

    func testLinks() {
        for c in cases("words") { XCTAssertEqual(Self.keys(c["secret"]).word, c["word"]!.string) }
        for c in cases("links") {
            let secret = Self.keys(c["secret"]).secret
            XCTAssertEqual(ListLink(list: c["id"]!.string!, secret: secret).text(web: c["web"]!.string!), c["link"]!.string)
            XCTAssertEqual(ListLink(in: c["link"]!.string!), ListLink(list: c["id"]!.string!, secret: secret))
        }
        for x in rules["found"]!.array!.map({ $0.array! }) { XCTAssertEqual(ListLink(in: x[0].string!) != nil, x[1].bool, x[0].string!) }
        let keys = Self.keys(cases("words")[0]["secret"])
        for c in cases("names") { XCTAssertEqual(keys.name(DataTable(rawValue: c["table"]!.string!)!, c["id"]!.string!), c["name"]!.string) }
    }

    func testEnvelopes() {
        func open(_ c: Row, _ envelope: String) -> String? { Pocket.open(c["private"]!.string!, c["public"]!.string!, c["list"]!.string!, c["check"]!.string!, envelope)?.hex }
        let all = cases("envelopes")
        for c in all { XCTAssertEqual(open(c, c["envelope"]!.string!), c["secret"]!.string, "\(c)") }
        let (a, b) = (all[0], all[1]), keys = Self.keys(a["secret"])
        XCTAssertEqual(open(b, Pocket.seal(a["private"]!.string!, a["public"]!.string!, a["list"]!.string!, keys)!), a["secret"]!.string)
        XCTAssertNil(Pocket.seal(a["private"]!.string!, "AAAA", "x", keys))
        let new = Pocket()
        XCTAssertEqual([new.open.count, new.secret.count], [86, 43])
        XCTAssertNotNil(Pocket.seal(a["private"]!.string!, new.open, "x", keys))
    }

    /// Answers as the server did when the history was recorded, and looks whether the requests are the same.
    private final class Script: @unchecked Sendable {
        var place = "", requests: [Row] = [], time: Int64 = 0
        let known: [String: Keys]

        init(_ known: [Keys]) { self.known = Dictionary(known.flatMap { [($0.check, $0), ($0.word, $0)] }) { $1 } }

        func answer(_ path: String, _ body: Row?, _ word: String?) -> (Int, Row)? {
            guard !requests.isEmpty else {
                XCTFail("\(place): nobody expects \(path)")
                return nil
            }
            let next = requests.removeFirst()
            XCTAssertEqual([path, word], [next["path"]!.string, next["word"]?.string], place)
            var sent = body ?? [:], expected = next["body"]?.object ?? [:]
            let keys = (sent["key"] ?? sent["word"])?.string.flatMap { known[$0] }
            // As the recorder has written them: opened and in order
            if let items = sent["items"]?.array {
                let rows = items.map { x -> (DataTable, JSONValue, Row, JSONValue?) in
                    let item = x.object!, (t, r) = keys!.open(item["id"]!.string!, item["data"]!.string!)!
                    return (t, item["rev"]!, r, item["files"])
                }
                sent["items"] = .array(rows.sorted { "\($0.0.rawValue)/\($0.2.id)" < "\($1.0.rawValue)/\($1.2.id)" }.map { .array([.string($0.rawValue), $1, .object($2)] + ($3.map { [$0] } ?? [])) })
            }
            if let envelopes = sent["envelopes"]?.object { sent["envelopes"] = .array(envelopes.keys.sorted().map { .string($0) }) }
            for key in Set(sent.keys).union(expected.keys) where sent[key] == nil || sent[key] == .null { (sent[key], expected[key]) = (nil, expected[key] == .null ? nil : expected[key]) }
            XCTAssertEqual(sent, expected, "\(place), \(path)")
            switch next["status"]?.int {
            case 0: return nil
            case nil: return (200, next["reply"]!.object!)
            case let status?: return (Int(status), [:])
            }
        }
    }

    /// What devices did in the tests of server/tests/test_spaces.py: every request, and the rows after it.
    func testHistories() async throws {
        func table(_ v: JSONValue?) -> DataTable { DataTable(rawValue: v!.string!)! }
        let devices = shared("shared.json").array!.map { $0.object! }
        let known = devices.flatMap { d in (d["known"]!.array! + [d["secret"]!]).map { Self.keys($0) } }
        for (n, device) in devices.enumerated() {
            let script = Script(known), standIn: StandIn = { script.answer($0, $1, $2) }, tokens = MemoryTokens(), folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            var syncer = Syncer(storage: Storage(directory: folder) { script.time }, tokens: tokens, standIn: standIn)
            syncer.signIn(SignIn(server: "https://s", username: "u", token: "t"))
            tokens.setSecret(Self.keys(device["secret"]).secret, of: syncer.storage.read().account)
            for (i, step) in device["steps"]!.array!.map({ $0.object! }).enumerated() {
                let place = "\(device["name"]!.string!) (device \(n)), step \(i), \(step["do"]!.string!)", with = step["with"]?.object ?? [:], id = with["id"]?.string ?? ""
                (script.place, script.time, script.requests) = (place, step["at"]!.int!, (step["http"]?.array ?? []).map { $0.object! })
                // The app is closed and opened again.
                if i % 5 == 4 { syncer = Syncer(storage: Storage(directory: folder) { script.time }, tokens: tokens, standIn: standIn) }
                let storage = syncer.storage, sharing = syncer.sharing
                let fields = with.filter { !["id", "table", "list_id", "task_id", "next_id"].contains($0.key) }
                func text(_ key: String) -> String { with[key]!.string! }
                let pair = with["pair"]?.array.map { Pocket(secret: $0[0].string!, open: $0[1].string!) }
                var failed = false
                do {
                    switch step["do"]!.string! {
                    case "add": storage.edit { _ = $0.add(table(with["table"]), id: id, fields) }
                    case "new_task": storage.edit { _ = $0.putTask(id, in: text("list_id"), fields) }
                    case "new_step": storage.edit { _ = $0.putStep(id, in: text("task_id"), fields) }
                    case "change": storage.edit { $0.apply(table(with["table"]), id, with.filter { $0.key != "id" && $0.key != "table" }) }
                    case "note": storage.edit { $0.setNote(id, text("text"), from: text("start")) }
                    case "finish": storage.edit { $0.finish(id, true, at: script.time, next: with["next_id"]?.string, fields) }
                    case "share": try await sharing.share(id, as: text("name"), keys: Self.keys(with["secret"]), member: text("member"), pair: pair!)
                    case "join": if let link = ListLink(in: text("text")) { try await sharing.join(link, as: text("name"), member: text("member"), pair: pair!) }
                    case "remove": try await sharing.remove(with["who"]!.array!.map { $0.string! }, from: id, keys: Self.keys(with["secret"]))
                    case "leave": try await sharing.leave(id, keep: true)
                    case "sync": try await syncer.sync(check: with["check"]?.bool == true)
                    default: XCTFail(place)
                    }
                } catch is APIError { failed = true }
                XCTAssertEqual(failed, step["fails"]?.bool == true, place)
                XCTAssertEqual(script.requests.first?["path"]?.string, nil, "\(place): was not sent")
                let db = storage.read()
                XCTAssertEqual(db.sharedIDs, step["stores"]!.array!.compactMap(\.string).sorted(), place)
                for (list, tables) in step["rows"]?.object ?? [:] {
                    for (t, rows) in tables.object! {
                        for (row, expected) in rows.object! {
                            XCTAssertEqual(db.store(list.isEmpty ? nil : list)?.row(DataTable(rawValue: t)!, row), expected.object, "\(place), \(list) \(t) \(row)")
                        }
                    }
                }
                XCTAssertEqual(db.pending, Int(step["pending"]!.int!), place)
                XCTAssertEqual(db.sharedIDs.filter { db.shared[$0]!.locked }, (step["locked"]?.array ?? []).compactMap(\.string).sorted(), place)
                if (testRun?.totalFailureCount ?? 0) > 0 { return }  // the rest would only be a consequence
            }
            let db = try Database(data: syncer.storage.read().data())
            for (name, mine) in [("tasks", db.tasks.map(\.row)), ("lists", db.lists.map(\.row)), ("todo", db.stepsByTask.values.flatMap { $0 }.sorted(by: Step.byPosition).map(\.row))] {
                XCTAssertEqual(mine, device[name]!.array!.map { $0.object! }, "\(script.place), \(name)")
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
