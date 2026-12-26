import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, Equatable, Sendable {
    case offline, notAsterleo, oldServer, wrongPassword, unauthorized, signInFailed, limitReached, tooManyAttempts, tooManyRequests
    // oldServer has to be updated: it does not know this way of syncing yet. oldApp is the other way round.
    case oldApp
    /// Passwords and tokens would travel through the internet without protection.
    case notProtected
    /// The data of this account is encrypted with a key that is not on this device: it needs the recovery code.
    case needsKey
    /// The server let the user sign in with the provider but not into Asterleo: not_allowed, no_email, disabled, failed.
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
    /// Nil if the server is not set up for the import from Microsoft To Do.
    public var todo: TodoAccess?
    public init(providers: [String] = [], apple: Bool = false, terms: Bool = false, todo: TodoAccess? = nil) {
        (self.providers, self.apple, self.terms, self.todo) = (providers, apple, terms, todo)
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

    /// Whether passwords and tokens may go to this address: over HTTPS, or without it if nobody on the internet can listen in,
    /// that is on this device, in a private network and in a VPN such as Tailscale.
    public static func isProtected(_ server: String) -> Bool {
        guard let address = URLComponents(string: server), var host = address.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else { return false }
        guard address.scheme == "http" else { return address.scheme == "https" }
        while host.hasSuffix(".") { host.removeLast() }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { $0.count <= 3 && $0.allSatisfy(\.isASCII) ? UInt8($0) : nil }
        if parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil {
            return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b))
        }
        if host.contains(":") { return host == "::1" || host.range(of: "^(f[cd][0-9a-f]{2}|fe[89ab][0-9a-f]):", options: .regularExpression) != nil }
        // A name without a dot belongs to the local network, unless it is a number in disguise.
        return host.range(of: "^[a-z][a-z0-9_-]*$", options: .regularExpression) != nil || [".local", ".lan", ".home.arpa", ".internal", ".ts.net"].contains { host.hasSuffix($0) }
    }

    private func call(_ path: String, body: Row? = nil, token: String? = nil, timeout: TimeInterval = 30) async throws -> Row {
        guard let url = URL(string: "\(server)/api/\(path)"), url.host != nil else { throw APIError.notAsterleo }
        guard Self.isProtected(server) else { throw url.scheme == "http" ? APIError.notProtected : .notAsterleo }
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
            NSLog("Asterleo: \(path.prefix(12)) \(error)")
            #endif
            throw APIError.offline
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.notAsterleo }
        guard let reply = try? JSONValue.parse(data).object else {
            // A proxy answers instead of a server that is being restarted.
            throw (502...504).contains(status) ? APIError.offline : .notAsterleo
        }
        switch status {
        case 200: return reply
        case 401: throw path == "login" ? APIError.wrongPassword : path == "oauth/token" ? .signInFailed : .unauthorized
        case 403 where path == "oauth/apple": throw APIError.refused(reply["detail"]?.string ?? "failed")
        case 409: throw APIError.needsKey
        case 426: throw APIError.oldApp
        case 413: throw APIError.limitReached
        case 429: throw path == "login" ? APIError.tooManyAttempts : .tooManyRequests
        default: throw APIError.server(status)
        }
    }

    public func authOptions() async throws -> AuthOptions {
        do {
            let r = try await call("auth", timeout: 20)
            guard let providers = r["providers"]?.array else { throw APIError.notAsterleo }
            let todo = r["todo"]?.object.map { TodoAccess(client: $0["client"]?.string ?? "", tenant: $0["tenant"]?.string ?? "") }
            return AuthOptions(providers: providers.compactMap(\.string), apple: r["apple"]?.bool == true, terms: r["terms"]?.bool == true, todo: todo)
        } catch APIError.server(404) {
            return AuthOptions()  // servers before version 1.1 accept only passwords
        }
    }

    private func signIn(_ path: String, _ body: Row, device: String) async throws -> SignIn {
        let r = try await call(path, body: body.merging(["device_name": .string(device)]) { $1 })
        guard let token = r["token"]?.string, let name = r["username"]?.string else { throw APIError.notAsterleo }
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
            .init(name: "redirect", value: "asterleo://auth"), .init(name: "state", value: state),
            .init(name: "challenge", value: challenge), .init(name: "lang", value: language),
        ]
        return c?.url
    }

    /// Tells the server which key this device has made, if it is the first one of the account, and returns the mark of the
    /// key in use. With [replaces] the user starts over because that key is lost: the server deletes all rows.
    func key(token: String, check: String? = nil, replaces: String? = nil) async throws -> String? {
        do { return try await call("key", body: ["check": .init(check), "replaces": .init(replaces)], token: token)["check"]?.string } catch APIError.server(404) {
            throw APIError.oldServer
        }
    }

    func sync(keys: Keys, cursor: String, changes: [DataTable: [Row]], token: String, check: Bool) async throws -> Reply {
        var names: [String: RowID] = [:], items: [JSONValue] = []
        for (t, table) in changes {
            for r in table {
                let id = r["id"]?.string ?? "", name = keys.name(t, id)
                names[name] = RowID(table: t, id: id)
                items.append(.object(["id": .string(name), "rev": .int(Swift.max(r.rev, 0)), "data": .string(try keys.seal(t, r))]))
            }
        }
        let r = try await call("sync", body: ["protocol": 3, "key": .string(keys.check), "cursor": .string(cursor), "items": .array(items), "check": .bool(check)], token: token)
        guard let cursor = r["cursor"]?.string else { throw APIError.notAsterleo }
        var reply = Reply(cursor: cursor, more: r["more"]?.bool == true, reset: r["reset"]?.bool == true, now: r["now"]?.int ?? 0, copy: r["copy"]?.int ?? 0, digest: r["digest"]?.string)
        for (name, rev) in r["accepted"]?.object ?? [:] { if let row = names[name] { reply.accepted[row] = rev.int } }
        reply.rejected = Set((r["rejected"]?.object ?? [:]).keys.compactMap { names[$0] })
        for case .object(let x) in r["items"]?.array ?? [] {
            guard let name = x["id"]?.string, let rev = x["rev"] else { continue }
            if let (t, row) = keys.open(name, x["data"]?.string ?? "") { reply.items.append((t, row.merging(["rev": rev]) { $1 })) } else { reply.damaged[name] = rev.int }
        }
        return reply
    }
}

/// Where the device token and the secret of the account are kept: the keychain on a phone, memory in tests.
public protocol TokenStore: Sendable {
    func token() -> String?
    func setToken(_ token: String?)
    /// It outlives a sign-out: the user does not have to enter the code again on the same device.
    func secret(of account: String) -> Data?
    func setSecret(_ secret: Data?, of account: String)
}

public struct Syncer: Sendable {
    public let storage: Storage
    public let tokens: TokenStore
    let session: URLSession
    /// Only the app itself makes the key of a new account, not its widgets.
    let makesKeys: Bool
    /// Everything that makes, checks or replaces the key.
    private let gate = Gate()

    public init(storage: Storage, tokens: TokenStore, session: URLSession = .shared, makesKeys: Bool = true) {
        (self.storage, self.tokens, self.session, self.makesKeys) = (storage, tokens, session, makesKeys)
    }

    /// False until the user has written down the recovery code that this device has made.
    public static let codeSaved = "code_saved"

    public var keys: Keys? { keys(of: storage.read()) }
    private func keys(of db: Database) -> Keys? { db.hasAccount ? tokens.secret(of: db.account).map(Keys.init(secret:)) : nil }

    public func signIn(_ s: SignIn) {
        tokens.setToken(s.token)
        storage.edit { $0.signedIn(server: s.server, username: s.username) }
    }

    /// - Parameter forgetKey: the account is deleted
    public func signOut(forgetKey: Bool = false) {
        tokens.setToken(nil)
        if forgetKey { tokens.setSecret(nil, of: storage.read().account) }
        storage.edit { $0.signOut() }
    }

    /// Sends local changes and takes in those from other devices. Returns when both sides have the same data. It may be
    /// broken off at any point and started again. With [check] the checksums are compared as well, and if they differ, all
    /// rows are compared one by one.
    public func sync(check: Bool = false) async throws {
        var reading = false  // from the beginning: first find out what the server has, then send only what it lacks
        var checked = !check
        while true {
            guard let token = tokens.token() else { return }
            let start = storage.read()
            guard start.hasAccount else { return }
            let api = API(server: start.server, session: session)
            let keys = try await gate.run {
                if let known = self.keys(of: start) { return known }
                return try await self.makeKey(api, token, start.account)
            }
            if start.cursor.isEmpty { reading = true }
            let sent = reading ? [:] : start.outgoing()
            let reply: Reply, asked = start.time()
            do {
                reply = try await api.sync(keys: keys, cursor: start.cursor, changes: sent, token: token, check: !checked && sent.isEmpty)
            } catch APIError.unauthorized {
                if tokens.token() == token { tokens.setToken(nil) }
                throw APIError.unauthorized
            } catch APIError.needsKey {
                let known = try await gate.run { () -> Bool in
                    let known = try await api.key(token: token)
                    if known == keys.check { return true }
                    // The server was restored from a copy that is older than the key: the key stays.
                    if known == nil, try await api.key(token: token, check: keys.check) == keys.check { return true }
                    // It may have been replaced here while the request was on its way.
                    guard tokens.secret(of: start.account) == keys.secret else { return true }
                    tokens.setSecret(nil, of: start.account)
                    return false
                }
                if known { continue }
                throw APIError.needsKey
            }
            let done = storage.edit { db -> Bool in
                guard db.session == start.session, tokens.secret(of: start.account) == keys.secret else { return true }  // signed out in the meantime
                // A widget has synced while this request was on its way. Its answer is newer, so ask again.
                guard db.cursor == start.cursor else { return false }
                db.merge(reply, sent: sent, keys: keys)
                db.setClock(server: reply.now, asked: asked)
                reading = reply.more && (reading || reply.reset)
                // An edit in the meantime changes the sum, so only quiet moments count.
                if reply.more || db.cursor.isEmpty || db.isWaiting { return false }
                db.settle()
                if db.isWaiting { return false }
                if let digest = reply.digest {
                    checked = true
                    db.forgetDeletions(keys)
                    if digest != db.digest(keys) { db.startOver() }
                }
                return checked && !db.cursor.isEmpty
            }
            if done { return }
        }
    }

    /// The first device of an account makes the key, any other one needs the recovery code. Only behind the gate: of two keys
    /// made at once, one would be lost.
    private func makeKey(_ api: API, _ token: String, _ account: String) async throws -> Keys {
        guard makesKeys, try await api.key(token: token) == nil else { throw APIError.needsKey }
        let keys = Keys.new()
        tokens.setSecret(keys.secret, of: account)  // before the request: its answer may get lost
        storage.edit { $0.set(Self.codeSaved, false) }
        if try await api.key(token: token, check: keys.check) == keys.check { return keys }
        tokens.setSecret(nil, of: account)
        storage.edit { $0.set(Self.codeSaved, nil) }
        throw APIError.needsKey
    }

    /// The user has entered the recovery code or scanned it. Returns false if it is the code of another account.
    public func unlock(_ keys: Keys) async throws -> Bool { try await gate.run { try await self.use(keys) } }

    private func use(_ keys: Keys) async throws -> Bool {
        guard let token = tokens.token() else { throw APIError.unauthorized }
        let db = storage.read(), api = API(server: db.server, session: session)
        var known = try await api.key(token: token)
        if known == nil { known = try await api.key(token: token, check: keys.check) }
        guard known == keys.check else { return false }
        tokens.setSecret(keys.secret, of: db.account)
        storage.edit {
            $0.startOver()
            $0.set(Self.codeSaved, true)
        }
        return true
    }

    /// The code is lost and with it everything on the server. What is on this device stays.
    public func replaceKey() async throws { try await gate.run { try await self.makeAnotherKey() } }

    private func makeAnotherKey() async throws {
        guard let token = tokens.token() else { throw APIError.unauthorized }
        let db = storage.read(), api = API(server: db.server, session: session)
        let old = try await api.key(token: token), keys = Keys.new()
        tokens.setSecret(keys.secret, of: db.account)
        storage.edit {
            $0.startOver()
            $0.set(Self.codeSaved, false)
        }
        guard try await api.key(token: token, check: keys.check, replaces: old) == keys.check else { throw APIError.needsKey }
    }
}
