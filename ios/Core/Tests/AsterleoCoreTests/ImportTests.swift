import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AsterleoCore

/// Against the stand-in for Microsoft: ASTERLEO_TEST_MICROSOFT=http://127.0.0.1:18083, see server/tests/fake_microsoft.py.
final class ImportTests: XCTestCase {
    private actor Seen {
        var lists: [Int] = []
        func add(_ n: Int) { lists.append(n) }
    }

    func testReadsEverything() async throws {
        guard let address = ProcessInfo.processInfo.environment["ASTERLEO_TEST_MICROSOFT"] else { throw XCTSkip("no server") }
        let microsoft = MicrosoftToDo(TodoAccess(client: "client", tenant: "common"), login: address, graph: address + "/v1.0")
        for code in ["expand", "plain"] {
            let seen = Seen()
            let lists = try await microsoft.read(microsoft.token(code: code, verifier: "v")) { done, all, _ in
                await seen.add(done)
                XCTAssertEqual(all, 20)
            }
            let order = await seen.lists
            XCTAssertEqual(order, Array(0...20))
            let data = MicrosoftToDo.convert(lists, home: "home")
            XCTAssertEqual([DataTable.lists, .tasks, .steps].map { data.rows[$0]!.count }, [18, 18 + 230 + 15, 2])
        }
        do {
            _ = try await microsoft.read("old")
            XCTFail("the token is wrong")
        } catch { XCTAssertEqual(error as? ImportError, .refused) }
    }
}
