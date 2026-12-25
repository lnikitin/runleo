import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, Equatable, Sendable {
    case offline, notRunLeo, oldServer, wrongPassword, unauthorized, signInFailed, limitReached, tooManyAttempts, tooManyRequests
    // oldServer has to be updated: it does not know this way of syncing yet.
    /// The server let the user sign in with the provider but not into RunLeo: not_allowed, no_email, disabled, failed.
    case refused(String)
    case server(Int)
}

public struct SignIn: Equatable, Sendable {
    public let server: String, username: String, token: String
}

public struct AuthOptions: Equatable, Sendable {
    public var providers: [String] = []
    /// The iPhone app may use Sign in with Apple.
    public var apple = false
    public var terms = false
    public init(providers: [String] = [], apple: Bool = false, terms: Bool = false) {
        (self.providers, self.apple, self.terms) = (providers, apple, terms)
    }
}

public struct API: Sendable {
    public let server: String
    let session: URLSession

    public init(server: String, session: URLSession = .shared) {
        self.server = Self.normalize(server)
        self.session = session
    }

    public static func normalize(_ address: String) -> String {
        var s = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty || s.contains("://") ? s : "https://" + s
    }

    private func call(_ path: String, body: Row? = nil, token: String? = nil, timeout: TimeInterval = 30) async throws -> Row {
        guard let url = URL(string: "\(server)/api/\(path)"), url.host != nil else { throw APIError.notRunLeo }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONValue.object(body).data()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do {
            do { (data, response) = try await session.data(for: request) } catch let e as URLError where e.code == .networkConnectionLost {
                // The connection was kept from an earlier request, and the server had closed it in the meantime.
                (data, response) = try await session.data(for: request)
            }
        } catch {
            #if DEBUG
            NSLog("RunLeo: \(path.prefix(12)) \(error)")
            #endif
            throw APIError.offline
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.notRunLeo }
        guard let reply = try? JSONValue.parse(data).object else {
            // A proxy answers instead of a server that is being restarted.
            throw (502...504).contains(status) ? APIError.offline : .notRunLeo
        }
        switch status {
        case 200: return reply
        case 401: throw path == "login" ? APIError.wrongPassword : path == "oauth/token" ? .signInFailed : .unauthorized
        case 403 where path == "oauth/apple": throw APIError.refused(reply["detail"]?.string ?? "failed")
        case 413: throw APIError.limitReached
        case 429: throw path == "login" ? APIError.tooManyAttempts : .tooManyRequests
        default: throw APIError.server(status)
        }
    }

    public func authOptions() async throws -> AuthOptions {
        do {
            let r = try await call("auth", timeout: 20)
            guard let providers = r["providers"]?.array else { throw APIError.notRunLeo }
            return AuthOptions(providers: providers.compactMap(\.string), apple: r["apple"]?.bool == true, terms: r["terms"]?.bool == true)
        } catch APIError.server(404) {
            return AuthOptions()  // servers before version 1.1 accept only passwords
        }
    }

    private func signIn(_ path: String, _ body: Row, device: String) async throws -> SignIn {
        let r = try await call(path, body: body.merging(["device_name": .string(device)]) { $1 })
        guard let token = r["token"]?.string, let name = r["username"]?.string else { throw APIError.notRunLeo }
        return SignIn(server: server, username: name, token: token)
    }

    public func login(username: String, password: String, device: String) async throws -> SignIn {
        try await signIn("login", ["username": .string(username), "password": .string(password)], device: device)
    }

    /// Finishes a sign-in in the browser with the one-time code.
    public func exchange(code: String, verifier: String, device: String) async throws -> SignIn {
        try await signIn("oauth/token", ["code": .string(code), "verifier": .string(verifier)], device: device)
    }

    public func apple(code: String, nonce: String, device: String) async throws -> SignIn {
        try await signIn("oauth/apple", ["code": .string(code), "nonce": .string(nonce)], device: device)
    }

    public func signOut(token: String, everywhere: Bool = false) async throws {
        _ = try await call(everywhere ? "logout/all" : "logout", body: [:], token: token)
    }

    public func deleteAccount(token: String) async throws { _ = try await call("account/delete", body: [:], token: token) }

    /// Address that opens the sign-in page of [provider].
    public func startURL(provider: String, state: String, challenge: String, language: String) -> URL? {
        var c = URLComponents(string: "\(server)/api/oauth/start/\(provider)")
        c?.queryItems = [
            .init(name: "redirect", value: "runleo://auth"), .init(name: "state", value: state),
            .init(name: "challenge", value: challenge), .init(name: "lang", value: language),
        ]
        return c?.url
    }

    func sync(cursor: String, changes: [DataTable: [Row]], token: String, check: Bool) async throws -> Reply {
        let sent = changes.reduce(into: Row()) { $0[$1.key.rawValue] = .array($1.value.map { .object($0) }) }
        let r = try await call("sync", body: ["protocol": 2, "cursor": .string(cursor), "changes": .object(sent), "check": .bool(check)], token: token)
        guard let cursor = r["cursor"]?.string else { throw r["rev"] == nil ? APIError.notRunLeo : .oldServer }
        return Reply(cursor: cursor, more: r["more"]?.bool == true, reset: r["reset"]?.bool == true, changes: r["changes"]?.object ?? [:],
                     rejected: Set((r["rejected"]?.array ?? []).compactMap { $0.object?["id"]?.string }), now: r["now"]?.int ?? 0, digest: r["digest"]?.string)
    }

    /// Returns when something has changed after [revision] or after half a minute, with the revision of the last change.
    func waitForChange(after revision: Int64, token: String) async throws -> Int64 {
        guard let r = try await call("wait?rev=\(revision)", token: token, timeout: 40)["rev"]?.int else { throw APIError.notRunLeo }
        return r
    }
}

/// Where the device token is kept: the keychain on a phone, memory in tests.
public protocol TokenStore: Sendable {
    func token() -> String?
    func setToken(_ token: String?)
}

public struct Syncer: Sendable {
    public let storage: Storage
    public let tokens: TokenStore
    let session: URLSession

    public init(storage: Storage, tokens: TokenStore, session: URLSession = .shared) {
        (self.storage, self.tokens, self.session) = (storage, tokens, session)
    }

    public func signIn(_ s: SignIn) {
        tokens.setToken(s.token)
        storage.edit { $0.signedIn(server: s.server, username: s.username) }
    }

    /// Sends local changes and takes in those from other devices. Returns when both sides have the same data. It may be
    /// broken off at any point and started again. With [check] the checksums are compared as well, and if they differ, all
    /// rows are compared one by one.
    public func sync(check: Bool = false) async throws {
        var reading = false  // from the beginning: first find out what the server has, then send only what it lacks
        var checked = false
        while true {
            guard let token = tokens.token() else { return }
            let start = storage.read()
            guard start.hasAccount else { return }
            if start.cursor.isEmpty { reading = true }
            let sent = reading ? [:] : start.outgoing()
            let reply: Reply
            do {
                reply = try await API(server: start.server, session: session).sync(cursor: start.cursor, changes: sent, token: token, check: check && !checked && sent.isEmpty)
            } catch APIError.unauthorized {
                if tokens.token() == token { tokens.setToken(nil) }
                throw APIError.unauthorized
            }
            enum Result { case merged, ask, notMine }
            let result = storage.edit { db -> Result in
                guard db.session == start.session else { return .notMine }  // signed out in the meantime
                // A widget has synced while this request was on its way. Its answer is newer, so ask again.
                guard db.cursor == start.cursor else { return .ask }
                db.merge(reply, sent: sent)
                db.setClock(server: reply.now)
                // An edit in the meantime changes the sum, so only quiet moments count.
                if let digest = reply.digest, !reply.more, db.pending == 0 {
                    checked = true
                    if digest != db.digest() { db.startOver() }
                }
                return .merged
            }
            if result == .notMine { return }
            if result == .ask { continue }
            reading = reply.more && (reading || reply.reset)
            let now = storage.read()
            if !reply.more, !now.cursor.isEmpty, now.outgoing(limit: 1).isEmpty { return }
        }
    }
}
