import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, Equatable, Sendable {
    case offline, notAsterleo, oldServer, wrongPassword, unauthorized, signInFailed, limitReached, tooManyAttempts, tooManyRequests
    // oldServer has to be updated: it does not know this way of syncing yet. oldApp is the other way round.
    case oldApp
    /// The server is at another address now: what it says about that, see [Syncer.follow].
    case moved(String)
    /// Passwords and tokens would travel through the internet without protection.
    case notProtected
    /// The data of this account is encrypted with a key that is not on this device: it needs the recovery code.
    case needsKey
    /// A file is not what it was when it was added.
    case damaged
    case diskFull
    /// The server let the user sign in with the provider but not into Asterleo: not_allowed, no_email, disabled, failed.
    case refused(String)
    case server(Int)
}

extension APIError {
    /// Whatever else was to be done with the server does not work either.
    var isAboutTheServer: Bool {
        switch self {
        case .offline, .unauthorized, .moved: true
        default: false
        }
    }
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
    /// The address of the web version, empty if the server has none.
    public var web = ""
    public init(providers: [String] = [], apple: Bool = false, terms: Bool = false, todo: TodoAccess? = nil, web: String = "") {
        (self.providers, self.apple, self.terms, self.todo, self.web) = (providers, apple, terms, todo, web)
    }
}

/// Who asks: a device, or somebody who only has the link to a shared list and knows its word.
enum Who: Sendable { case token(String), link(String) }

/// How long a sync waits for an answer. It usually comes at once, so a request that the network has swallowed must not hold up
/// the next one for long. A connection that is only slow gets twice the time after every failure.
final class Patience: @unchecked Sendable {
    static let shared = Patience()
    private let lock = NSLock()
    private var factor = 1.0

    func seconds(_ size: Int) -> TimeInterval { lock.withLock { (6 + Double(size) / 16_000) * factor } }
    func answered() { lock.withLock { factor = 1 } }
    func lost() { lock.withLock { factor = min(factor * 2, 8) } }
}

/// Answers instead of a server in tests: path, body and word -> status and answer, nil without a connection
typealias StandIn = @Sendable (String, Row?, String?) -> (Int, Row)?

public struct API: Sendable {
    public let server: String
    let session: URLSession
    private let standIn: StandIn?

    public init(server: String, session: URLSession = .shared) { self.init(server: server, session: session, standIn: nil) }

    init(server: String, session: URLSession, standIn: StandIn?) { (self.server, self.session, self.standIn) = (Self.normalize(server), session, standIn) }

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

    func call(_ path: String, body: Row? = nil, who: Who? = nil, timeout: TimeInterval = 30, sync: Bool = false) async throws -> Row {
        if let standIn {
            var word: String?
            if case .link(let w) = who { word = w }
            guard let (status, reply) = standIn(path, body, word) else { throw APIError.offline }
            return try judge(path, status, reply)
        }
        let (status, data) = try await exchange(path, body.map { try JSONValue.object($0).data() }, "application/json", who, timeout: sync ? nil : timeout)
        return try judge(path, status, data)
    }

    /// Sends a sealed part of a file, or gets it.
    func part(_ id: String, _ n: Int, token: String, _ body: Data? = nil) async throws -> Data {
        let path = "files/\(id)/\(n)", (status, data) = try await exchange(path, body, "application/octet-stream", .token(token), method: "PUT")
        if status != 200 { _ = try judge(path, status, data) }
        return data
    }

    /// Without a [timeout] it is a sync or a part of a file: they wait as long as is usual at the moment.
    private func exchange(_ path: String, _ body: Data?, _ kind: String, _ who: Who?, timeout: TimeInterval? = nil, method: String = "POST") async throws -> (Int, Data) {
        guard let url = URL(string: "\(server)/api/\(path)"), url.host != nil else { throw APIError.notAsterleo }
        guard Self.isProtected(server) else { throw url.scheme == "http" ? APIError.notProtected : .notAsterleo }
        let patient = timeout == nil
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = timeout ?? Patience.shared.seconds(body?.count ?? 0)  // on Linux the initializer does not do it
        switch who {
        case .token(let token): request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .link(let word): request.setValue("Link \(word)", forHTTPHeaderField: "Authorization")
        case nil: break
        }
        if let body {
            request.httpMethod = method
            request.httpBody = body
            request.setValue(kind, forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do {
            do { (data, response) = try await session.data(for: request) } catch let e as URLError where e.code == .networkConnectionLost {
                // The connection was kept from an earlier request, and the server had closed it in the meantime.
                (data, response) = try await session.data(for: request)
            }
            if patient { Patience.shared.answered() }
        } catch {
            if patient, (error as? URLError)?.code == .timedOut { Patience.shared.lost() }
            #if DEBUG
            NSLog("Asterleo: \(path.prefix(12)) \(error)")
            #endif
            throw APIError.offline
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.notAsterleo }
        return (status, data)
    }

    private func judge(_ path: String, _ status: Int, _ data: Data) throws -> Row {
        guard let reply = try? JSONValue.parse(data).object else {
            // A proxy answers instead of a server that is being restarted.
            throw (502...504).contains(status) ? APIError.offline : .notAsterleo
        }
        return try judge(path, status, reply)
    }

    private func judge(_ path: String, _ status: Int, _ reply: Row) throws -> Row {
        switch status {
        case 200: return reply
        case 401: throw path == "login" ? APIError.wrongPassword : path == "oauth/token" ? .signInFailed : .unauthorized
        case 403 where path == "oauth/apple": throw APIError.refused(reply["detail"]?.string ?? "failed")
        case 409 where !path.hasPrefix("files"): throw APIError.needsKey
        case 410 where reply["moved"]?.string != nil: throw APIError.moved(reply["moved"]!.string!)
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
            return AuthOptions(providers: providers.compactMap(\.string), apple: r["apple"]?.bool == true, terms: r["terms"]?.bool == true, todo: todo, web: r["web"]?.string ?? "")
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
        _ = try await call(everywhere ? "logout/all" : "logout", body: [:], who: .token(token))
    }

    public func deleteAccount(token: String) async throws { _ = try await call("account/delete", body: [:], who: .token(token)) }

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
        do { return try await call("key", body: ["check": .init(check), "replaces": .init(replaces)], who: .token(token), sync: true)["check"]?.string } catch APIError.server(404) {
            throw APIError.oldServer
        }
    }

    /// The rows of the account, or with [list] those of a shared list
    func sync(list: String?, keys: Keys, cursor: String, changes: Changes, who: Who, check: Bool, tell: Bool = false) async throws -> Reply {
        var names: [String: RowID] = [:], items: [JSONValue] = []
        for (t, table) in changes {
            for r in table {
                let name = keys.name(t, r.id)
                names[name] = RowID(table: t, id: r.id)
                var item: Row = ["id": .string(name), "rev": .int(Swift.max(r.rev, 0)), "data": .string(try keys.seal(t, r))]
                let files = t == .tasks ? r.neededFiles : []
                if !files.isEmpty { item["files"] = .array(files.map { .string($0) }) }
                items.append(.object(item))
            }
        }
        var body: Row = ["protocol": 3, "key": .string(keys.check), "cursor": .string(cursor), "items": .array(items), "check": .bool(check)]
        if tell { body["tell"] = true }  // the phones of the others should hear of it
        let r = try await call(list.map { "spaces/\($0)/sync" } ?? "sync", body: body, who: who, sync: true), kinds = list == nil ? DataTable.ofAccount : DataTable.ofSharedList
        guard let cursor = r["cursor"]?.string else { throw APIError.notAsterleo }
        var reply = Reply(cursor: cursor, more: r["more"]?.bool == true, reset: r["reset"]?.bool == true, now: r["now"]?.int ?? 0, copy: r["copy"]?.int ?? 0, digest: r["digest"]?.string, ends: r["ends"]?.string ?? "")
        for (name, rev) in r["accepted"]?.object ?? [:] { if let row = names[name] { reply.accepted[row] = rev.int } }
        reply.rejected = Set((r["rejected"]?.object ?? [:]).keys.compactMap { names[$0] })
        for case .object(let x) in r["items"]?.array ?? [] {
            guard let name = x["id"]?.string, let rev = x["rev"] else { continue }
            // Rows of other tables have no business there.
            let data = x["data"]?.string ?? ""
            if let (t, row) = keys.open(name, data), kinds.contains(t) { reply.items.append((t, row.adding(["rev": rev]))) } else if Keys.isNewer(data) { reply.newer[name] = rev.int } else { reply.damaged[name] = rev.int }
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
    let gate = Gate()
    /// What the user does with shared lists goes one after the other.
    let turns = Gate()
    /// Files go one after the other.
    let sending = Gate()
    private let ears = Ears()
    public let progress = FileProgress()
    private let standIn: StandIn?
    /// The address of the public service that this app is made for; empty for one that asks for the address
    let server: String
    public let service: Service

    public init(storage: Storage, tokens: TokenStore, session: URLSession = .shared, makesKeys: Bool = true, server: String = "", service: Service = Service()) {
        self.init(storage: storage, tokens: tokens, session: session, makesKeys: makesKeys, server: server, service: service, standIn: nil)
    }

    init(storage: Storage, tokens: TokenStore, session: URLSession = .shared, makesKeys: Bool = true, server: String = "", service: Service = Service(), standIn: StandIn?) {
        (self.server, self.service) = (server, service)
        (self.storage, self.tokens, self.session, self.makesKeys, self.standIn) = (storage, tokens, session, makesKeys, standIn)
    }

    public var sharing: Sharing { Sharing(syncer: self) }
    public var files: Files { Files(syncer: self) }
    func api() -> API { api(storage.read()) }
    private func api(_ db: Database) -> API { api(db.server) }
    func api(_ server: String) -> API { API(server: server, session: session, standIn: standIn) }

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
        files.forgetAll()
    }

    /// Sends local changes and takes in those from other devices. Returns when both sides have the same data. It may be
    /// broken off at any point and started again. With [check] the checksums are compared as well, and if they differ, all
    /// rows are compared one by one.
    ///
    /// First the rows of the account, because they tell which shared lists there are, and then those of each shared list. A
    /// list that makes trouble does not keep the others from going on.
    public func sync(check: Bool = false) async throws {
        ears.begin(storage.read())
        defer { ears.end(storage.read()) }
        do { try await syncAll(check: check) } catch APIError.moved(let line) {
            guard await follow(line) else { throw unsigned(line, from: storage.read().server) }
            try await syncAll(check: true)
        }
    }

    /// [body] is told what the other members have done in the shared lists. [others]: other parts of the app do the same, so what they have
    /// fetched is no news here.
    public func listen(others: Bool = false, _ body: (@Sendable ([Activity]) -> Void)?) { ears.listen(others: others, body) }

    /// From now on the server wakes this device up through Apple when others do something in a shared list, or, without an address, not
    /// any more. A server that cannot do this does not know the request.
    public func wake(at address: String?, sandbox: Bool = false) async throws {
        guard let token = tokens.token() else { return }
        let body: Row = ["service": address == nil ? .null : "apple", "token": .init(address), "sandbox": .bool(sandbox)]
        do { _ = try await api().call("push", body: body, who: .token(token)) } catch APIError.server(404) {}
    }

    private func syncAll(check: Bool) async throws {
        var first = true
        while try await exchange(nil, check: check && first) {
            storage.edit { $0.openSpaces() }
            try await sharing.passOnLeaving()
            var trouble: APIError?, synced: [String] = []
            for list in storage.read().sharedIDs {
                do {
                    if try await sharing.sync(list, check: check && first) { synced.append(list) }
                } catch let e as APIError where !e.isAboutTheServer { trouble = e }
            }
            let again = storage.edit { [synced] db -> Bool in
                for list in synced { db.follow(list) }
                db.joinLate()
                return db.isWaiting() || synced.contains { db.isWaiting($0) }
            }
            if !again {
                if let trouble { throw trouble }
                return
            }
            first = false
        }
    }

    /// The same for the rows of the account, or those of the shared list [place]. False if they are not here any more.
    func exchange(_ place: String?, check: Bool) async throws -> Bool {
        var checked = !check, refusals = 0
        while true {
            let start = storage.read()
            guard let token = tokens.token(), start.hasAccount, let store = start.store(place) else { return false }
            let api = api(start), keys: Keys
            if let place { keys = start.shared[place]!.keys } else {
                keys = try await gate.run {
                    if let known = self.keys(of: start) { return known }
                    return try await self.makeKey(api, token, start.account)
                }
            }
            let sent = start.outgoing(place), reply: Reply, asked = start.time()
            let tell = place.map { start.isWorthTelling($0, sent) } == true
            do {
                reply = try await api.sync(list: place, keys: keys, cursor: store.cursor, changes: sent, who: .token(token), check: !checked && sent.isEmpty, tell: tell)
            } catch APIError.unauthorized {
                if tokens.token() == token { tokens.setToken(nil) }
                throw APIError.unauthorized
            } catch APIError.needsKey where place == nil {
                refusals += 1
                if refusals > 3 { throw APIError.server(409) }  // it says one thing and then another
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
            if reply.more, reply.cursor == store.cursor { throw APIError.notAsterleo }  // this would never end
            let done = storage.edit { db -> Bool? in
                // Signed out in the meantime: the answer belongs to nobody.
                guard db.session == start.session, place != nil || tokens.secret(of: start.account) == keys.secret else { return nil }
                // A widget has synced while this request was on its way. Its answer is newer, so ask again.
                guard db.store(place)?.cursor == store.cursor, place.map({ db.shared[$0]?.keys == keys }) != false else { return false }
                db.merge(place, reply, sent: sent, keys: keys)
                db.setClock(server: reply.now, asked: asked)
                if tell, let place, sent.allSatisfy({ t, rows in rows.allSatisfy { reply.accepted[RowID(table: t, id: $0.id)] != nil } }) { db.setTold(place, asked + start.clock) }
                // An edit in the meantime changes the sum, so only quiet moments count.
                if reply.more || db.isWaiting(place) { return false }
                if place == nil { db.settle() }
                if db.isWaiting(place) { return false }
                if let digest = reply.digest {
                    checked = true
                    let now = db.time()
                    db.change(place) {
                        $0.forgetDeletions(keys, now: now)
                        if digest != $0.digest(keys) { $0.startOver() }
                    }
                }
                return checked && db.store(place)?.cursor.isEmpty == false
            }
            guard let done else { return false }
            if done { return true }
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
        let db = storage.read(), api = api(db)
        var known = try await api.key(token: token)
        if known == nil { known = try await api.key(token: token, check: keys.check) }
        guard known == keys.check else { return false }
        tokens.setSecret(keys.secret, of: db.account)
        storage.edit {
            $0.main.startOver()
            $0.set(Self.codeSaved, true)
        }
        return true
    }

    /// The code is lost and with it everything on the server. What is on this device stays.
    public func replaceKey() async throws { try await gate.run { try await self.makeAnotherKey() } }

    private func makeAnotherKey() async throws {
        guard let token = tokens.token() else { throw APIError.unauthorized }
        let db = storage.read(), api = api(db)
        let old = try await api.key(token: token), keys = Keys.new()
        tokens.setSecret(keys.secret, of: db.account)
        storage.edit {
            $0.main.startOver()
            $0.set(Self.codeSaved, false)
        }
        guard try await api.key(token: token, check: keys.check, replaces: old) == keys.check else { throw APIError.needsKey }
    }
}
