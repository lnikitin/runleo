import XCTest
@testable import RunLeoCore

final class MemoryTokens: TokenStore, @unchecked Sendable {
    private var value: String?
    func token() -> String? { value }
    func setToken(_ token: String?) { value = token }
}

/// Runs against a real server when RUNLEO_TEST_SERVER is set: user test, password test-password.
final class ServerTests: XCTestCase {
    var server = ""

    override func setUpWithError() throws {
        guard let s = ProcessInfo.processInfo.environment["RUNLEO_TEST_SERVER"] else { throw XCTSkip("no server") }
        server = s
    }

    func device() async throws -> Syncer {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let s = Syncer(storage: Storage(directory: dir), tokens: MemoryTokens())
        s.signIn(try await API(server: server).login(username: "test", password: "test-password", device: "swift"))
        try await s.sync()
        return s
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
