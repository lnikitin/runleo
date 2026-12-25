import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, Equatable, Sendable {
    case offline, notRunLeo, wrongPassword, unauthorized, signInFailed, limitReached, tooManyAttempts, tooManyRequests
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

    private func call(_ path: String, body: Row? = nil, token: String? = nil, timeout: TimeInterval = 60) async throws -> Row {
        guard let url = URL(string: "\(server)/api/\(path)"), url.host != nil else { throw APIError.notRunLeo }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONValue.object(body).data()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw APIError.offline }
        guard let status = (response as? HTTPURLResponse)?.statusCode, let reply = try? JSONValue.parse(data).object else {
            throw APIError.notRunLeo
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

    struct Reply { var revision: Int64, reset: Bool, changes: Row }

    func sync(since: Int64, changes: [DataTable: [Row]], token: String) async throws -> Reply {
        let sent = changes.reduce(into: Row()) { $0[$1.key.rawValue] = .array($1.value.map { .object($0) }) }
        let r = try await call("sync", body: ["since": .int(since), "changes": .object(sent)], token: token)
        guard let revision = r["rev"]?.int, let changes = r["changes"]?.object else { throw APIError.notRunLeo }
        return Reply(revision: revision, reset: r["reset"]?.bool == true, changes: changes)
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

    /// Sends local changes and takes in those from other devices.
    public func sync() async throws {
        for _ in 0..<5 {
            guard let token = tokens.token() else { return }
            let start = storage.read(), sent = start.outgoing()
            guard start.hasAccount else { return }
            let reply: API.Reply
            do {
                reply = try await API(server: start.server, session: session).sync(since: start.revision, changes: sent, token: token)
            } catch APIError.unauthorized {
                if tokens.token() == token { tokens.setToken(nil) }
                throw APIError.unauthorized
            }
            let again = storage.edit { db -> Bool in
                guard db.session == start.session else { return false }  // signed out in the meantime
                // A widget has synced while this request was on its way. Its answer is newer, so ask again.
                guard db.revision == start.revision else { return true }
                db.merge(reply.changes, revision: reply.revision, reset: reply.reset, sent: sent)
                return db.pending > 0
            }
            if !again { return }
        }
    }
}
