import XCTest
@testable import AsterleoCore

final class ConnectorTests: XCTestCase {
    private var folder: URL!
    private var storage: Storage!
    private var connector: Connector { Connector(storage: storage, folder: folder, version: "1") }

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("asterleo-\(Identifiers.random())")
        storage = Storage(directory: folder)
    }

    private struct Told: Error { let text: String }

    private func ask(_ tool: String, _ arguments: Row) throws -> Row {
        let message: JSONValue = .object(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": .object(["name": .string(tool), "arguments": .object(arguments)])])
        let result = try XCTUnwrap(connector.answer(message)?.object?["result"]?.object)
        let text = try XCTUnwrap(result["content"]?.array?.first?.object?["text"]?.string)
        if result["isError"] == true { throw Told(text: text) }
        return try XCTUnwrap(JSONValue.parse(Data(text.utf8)).object)
    }

    func testTasksForAModel() throws {
        storage.edit {
            $0.signedIn(server: "https://s", username: "lev")
            $0.settle()
        }
        XCTAssertThrowsError(try ask("list_lists", [:])) { XCTAssert(($0 as? Told)?.text.contains("not allowed") == true) }
        var access = ConnectorAccess()
        access.enabled = true
        access.save(folder)
        let work = storage.edit { $0.addList("Работа") }
        let due = (Day.today + 1).iso
        let task = try ask("add_task", ["title": " Отчёт ", "list": "работа", "due": .string(due), "reminder": .string("\(due)T09:30"), "repeat": "monthly", "note": "за год",
                                        "steps": .array(["Цифры", ""]), "my_day": true])
        XCTAssertEqual([task["title"], task["list"], task["reminder"]], ["Отчёт", "Работа", .string("\(due)T09:30")])
        XCTAssertEqual([task["note"], task["steps"], task["repeat"]?.object?["freq"]], ["за год", .array([.object(["title": "Цифры", "completed": false])]), "monthly"])
        _ = try ask("add_task", ["title": "Хлеб"])
        func found(_ a: Row) throws -> [String?] { try ask("find_tasks", a)["tasks"]?.array?.map { $0.object?["title"]?.string } ?? [] }
        XCTAssertEqual(try found(["view": "planned"]), ["Отчёт"])
        XCTAssertEqual(try found(["text": "цифры"]), ["Отчёт"])
        XCTAssertEqual(try found(["list": "Tasks"]), ["Хлеб"])
        XCTAssertEqual(try found(["due_until": .string(Day.today.iso)]), [])
        let id = task["id"]!
        let changed = try ask("update_task", ["id": id, "due": "", "add_to_note": "и квартал", "important": true])
        XCTAssertNil(changed["due"])
        XCTAssertNil(changed["repeat"])
        XCTAssertEqual([changed["note"], changed["important"]], ["за год\nи квартал", true])
        _ = try ask("update_task", ["id": id, "completed": true])
        XCTAssertEqual(try found(["view": "completed"]), ["Отчёт"])

        // Members of a shared list
        let trip = storage.edit { shareAList(&$0) }
        var boat = try ask("add_task", ["title": "Лодка", "list": "Поездка", "assign_to": "анна"])
        XCTAssertEqual([boat["assigned_to"], boat["completed_by"]], ["Анна", nil])
        boat = try ask("update_task", ["id": boat["id"]!, "assign_to": "me", "completed": false])
        XCTAssertEqual(boat["assigned_to"], "me")
        XCTAssertEqual(try found(["view": "assigned_to_me"]), ["Лодка"])
        XCTAssertNil(try ask("update_task", ["id": boat["id"]!, "assign_to": ""])["assigned_to"])
        XCTAssertEqual(try ask("update_task", ["id": boat["id"]!, "completed": true, "assign_to": "петрова"])["completed_by"], "me")
        let shown = try ask("list_lists", [:])["lists"]?.array?.compactMap(\.object).first { $0["id"]?.string == trip }
        XCTAssertEqual(shown?["members"], .array(["Анна", "Анна Петрова", "Лев"]))

        // Mistakes come back as sentences and change nothing.
        let pending = storage.read().pending
        for (tool, a, part) in [("add_task", ["title": ""], "title"), ("add_task", ["title": "x", "list": "Дача"], "Работа"), ("add_task", ["title": "x", "due": "завтра"], "2026-12-25"),
                                ("update_task", ["id": "no"], "find_tasks"), ("delete_task", ["id": id], "no tool"),
                                ("add_task", ["title": "x", "assign_to": "me"], "not shared"), ("add_task", ["title": "x", "list": "Поездка", "assign_to": "ан"], "Анна Петрова, Лев")] as [(String, Row, String)] {
            XCTAssertThrowsError(try ask(tool, a)) { XCTAssert(($0 as? Told)?.text.contains(part) == true, "\(tool): \($0)") }
        }
        XCTAssertEqual(storage.read().pending, pending)

        // A hidden list does not exist for the model.
        access.toggle(work)
        access.save(folder)
        XCTAssertEqual(ConnectorAccess(folder: folder), access)
        XCTAssertEqual(try found(["text": "отчёт"]), [])
        XCTAssertThrowsError(try ask("get_task", ["id": id]))
        XCTAssertThrowsError(try ask("add_task", ["title": "x", "list": "Работа"]))
        XCTAssertEqual(try ask("list_lists", [:])["lists"]?.array?.count, 2)
    }

    func testBothGenerationsOfTheProtocol() throws {
        func say(_ m: Row) -> Row? { connector.answer(.object(m.merging(["jsonrpc": "2.0"]) { $1 }))?.object }
        let hello = say(["id": 0, "method": "initialize", "params": .object(["protocolVersion": "2025-06-18"])])
        XCTAssertEqual(hello?["result"]?.object?["protocolVersion"], "2025-06-18")
        XCTAssertNil(say(["method": "notifications/initialized"]))
        let old = say(["id": 1, "method": "tools/list"])?["result"]?.object
        XCTAssertNil(old?["resultType"])
        // The same tools as in the program for Windows
        let shared = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../rust/core/src/tools.json")
        XCTAssertEqual(old?["tools"], try JSONValue.parse(Data(contentsOf: shared)))
        func meta(_ v: String) -> JSONValue { .object(["_meta": .object(["io.modelcontextprotocol/protocolVersion": .string(v)])]) }
        let new = say(["id": "a", "method": "server/discover", "params": meta("2026-07-28")])
        XCTAssertEqual([new?["id"], new?["result"]?.object?["resultType"], new?["result"]?.object?["supportedVersions"]], ["a", "complete", .array(["2026-07-28"])])
        XCTAssertEqual(say(["id": 3, "method": "tools/list", "params": meta("1900-01-01")])?["error"]?.object?["code"], -32022)
        XCTAssertEqual(say(["id": 4, "method": "resources/list"])?["error"]?.object?["code"], -32601)
    }

    func testBundleForClaude() throws {
        let file = folder.appendingPathComponent("Asterleo.mcpb")
        try connectorBundle(program: "/Applications/Мои/Asterleo.app/Contents/MacOS/Asterleo", version: "1.3.0", icon: Data([1, 2, 3])).write(to: file)
        let python = Process(), out = Pipe()
        python.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        python.arguments = ["-c", "import sys,zipfile,json; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print(json.loads(z.read('manifest.json'))['server']['mcp_config']['command'], z.namelist(), len(z.read('icon.png')))", file.path]
        python.standardOutput = out
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { throw XCTSkip("no Python") }
        try python.run()
        python.waitUntilExit()
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                       "/Applications/Мои/Asterleo.app/Contents/MacOS/Asterleo ['manifest.json', 'asterleo.sh', 'icon.png'] 3\n")
    }
}
