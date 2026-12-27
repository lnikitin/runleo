import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AsterleoCore

/// Answers for pages of example hosts. Everything else goes through the network.
final class Pages: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var all: [String: (Int, String)] = [:]

    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Pages.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".example") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let (status, text) = Self.all[url.absoluteString] ?? Self.all[url.host!] else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// What the operator has signed, and what the app makes of it
final class ServiceTests: XCTestCase {
    private let rules = shared("rules.json").object!

    func testSignedMessages() {
        let signed = rules["signed"]!.object!, keys = signed["keys"]!.array!.map { $0.string! }
        for x in signed["moved"]!.array!.map({ $0.object! }) {
            let result = moved(x["line"]!.string!, keys: keys, here: x["here"]!.string!, number: x["number"]!.int!)
            XCTAssertEqual(result?.server, x["result"]?.array?[0].string, "\(x)")
            XCTAssertEqual(result?.number, x["result"]?.array?[1].int, "\(x)")
        }
        XCTAssertNil(moved(signed["moved"]!.array![0].object!["line"]!.string!, keys: [], here: "https://api.old.example", number: 0))
        for x in rules["newer"]!.array!.map({ $0.array! }) { XCTAssertEqual(Keys.isNewer(x[0].string!), x[1].bool, "\(x)") }
    }

    /// The server of the public service has gone, and a page elsewhere says where it is now.
    func testANewAddress() async throws {
        let signed = rules["signed"]!.object!, lines = signed["moved"]!.array!.map { $0.object!["line"]!.string! }, line = lines[0], forged = lines[4]
        let old = "https://api.old.example", new = "https://api.new.example", tokens = MemoryTokens()
        Pages.all = ["https://pages.example/moved.txt": (200, "\(forged)\n\(line)\n"), "auth.old.example": (410, #"{"detail":"The server has moved","moved":"\#(line)"}"#)]
        let storage = Storage(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        func syncer(_ places: [String]) -> Syncer {
            Syncer(storage: storage, tokens: tokens, session: Pages.session, server: old, service: Service(keys: signed["keys"]!.array!.map { $0.string! }, places: places))
        }
        let s = syncer(["https://nobody.example/x", "https://pages.example/moved.txt"])
        s.signIn(SignIn(server: "https://todo.example.com", username: "anna", token: "token"))
        var found = await s.lookForServer(), followed = await s.follow(line)
        XCTAssert(found == false && !followed)  // the user has a server of their own
        s.signIn(SignIn(server: old, username: "anna", token: "token"))
        tokens.setSecret(Data(repeating: 7, count: 16), of: "anna \(old)")
        s.storage.edit { db in
            db = seeded()
            _ = db.addTask("Налоги")
            db.move(to: old)
        }
        tokens.setSecret(Data(repeating: 7, count: 16), of: s.storage.read().account)
        let before = s.storage.read()
        for bad in [forged, "https://evil.example"] {
            followed = await s.follow(bad)
            XCTAssertFalse(followed)
        }
        found = await s.lookForServer()
        XCTAssertEqual(found, true)
        let db = s.storage.read()
        XCTAssertEqual([db.server, s.publicServer], [new, new])
        XCTAssertEqual([db.tasks.count, Int(s.keys?.secret.first ?? 0)], [1, 7])
        XCTAssertNotEqual(db.session, before.session)
        followed = await s.follow(line)
        XCTAssertFalse(followed)  // it counts once
        // Without an account the next sign-in goes to the new address at once.
        s.signOut()
        XCTAssertEqual([s.storage.read().server, s.publicServer], [new, new])
        s.signIn(SignIn(server: new, username: "anna", token: "token"))
        found = await syncer(["https://nobody.example/x"]).lookForServer()
        XCTAssertNil(found)
    }

    /// Somebody signs in at the old address.
    func testSigningInAtTheOldAddress() async throws {
        let signed = rules["signed"]!.object!, line = signed["moved"]!.array![0].object!["line"]!.string!
        let old = "https://api.old.example", new = "https://api.new.example"
        Pages.all = ["api.old.example": (410, #"{"detail":"The server has moved","moved":"\#(line)"}"#), "api.new.example": (200, #"{"providers":["google"]}"#)]
        func syncer(_ keys: [String], for server: String = old) -> Syncer {
            Syncer(storage: Storage(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), tokens: MemoryTokens(), session: Pages.session, server: server, service: Service(keys: keys))
        }
        let (server, options) = try await syncer(signed["keys"]!.array!.map { $0.string! }).authOptions(old + "/")
        XCTAssertEqual([server] + options.providers, [new, "google"])
        // Without the signature the user decides about their own server. About that of the public service nobody can know.
        for (server, expected) in [(old, APIError.oldApp), ("", .moved(line))] {
            do {
                _ = try await syncer([], for: server).authOptions(old)
                XCTFail("nobody has signed that")
            } catch { XCTAssertEqual(error as? APIError, expected) }
        }
    }

    func testNotices() {
        var db = seeded()
        let today = Day(2027, 3, 1)
        XCTAssertNil(db.notice(nil, today: today))
        db.set("ends", "2027-05-01")
        XCTAssertNil(db.notice(nil, today: today))
        db.set("ends", "2027-04-30")
        XCTAssertEqual(db.notice(.offline, today: today), .ends(Day(2027, 4, 30)))
        XCTAssertEqual(db.notice(.oldApp, today: today), .outdated)
        XCTAssertEqual(db.notice(.moved("https://new.example"), today: today), .moved("https://new.example"))
        for x in ["eyJ.abc", "http://evil.example", "https://a@b.example", "https://b.example/#x", "javascript:x"] { XCTAssertEqual(db.notice(.moved(x), today: today), .outdated, x) }
    }
}
