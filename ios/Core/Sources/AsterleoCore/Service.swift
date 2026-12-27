import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// What an app knows about the service that it is made for, from design/service.json: how it learns that the server has another
/// address, and where the user gets a new version. Only what the operator has signed counts, with a key that is not on any server.
public struct Service: Sendable {
    /// The public halves of the keys that the apps believe. Without one, nothing here ever happens.
    public var keys: [String] = []
    /// The last message about a move, so that a new version of the app knows of it from the start
    public var moved = ""
    /// Pages with the last message, for when the server does not answer any more
    public var places: [String] = []
    /// Where the user gets a new version of each app
    public var stores: [String: String] = [:]

    public init(keys: [String] = [], moved: String = "", places: [String] = [], stores: [String: String] = [:]) {
        (self.keys, self.moved, self.places, self.stores) = (keys, moved, places, stores)
    }

    public init(data: Data) {
        let o = (try? JSONValue.parse(data))?.object ?? [:]
        func list(_ name: String) -> [String] { (o[name]?.array ?? []).compactMap(\.string) }
        self.init(keys: list("keys"), moved: o["moved"]?.string ?? "", places: list("places"), stores: (o["stores"]?.object ?? [:]).compactMapValues(\.string))
    }
}

/// What is signed in this line for this [purpose] by one of these [keys]
private func signed(_ purpose: String, _ line: String, _ keys: [String]) -> Row? {
    let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    let isText = { (part: String) in !part.isEmpty && part.utf8.allSatisfy { UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 || UInt8(ascii: "A")...UInt8(ascii: "Z") ~= $0 || UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") } }
    guard line.utf8.count <= 10_000, parts.count >= 2, parts.allSatisfy(isText) else { return nil }
    let data = parts.compactMap { Data(url: $0) }
    guard data.count == parts.count else { return nil }
    let message = Data("asterleo/\(purpose)/1\n".utf8) + data[0], marks = data.dropFirst().compactMap { try? P256.Signing.ECDSASignature(rawRepresentation: $0) }
    let isRight = keys.compactMap { Data(url: $0) }.compactMap { try? P256.Signing.PublicKey(rawRepresentation: $0) }.contains { key in
        marks.contains { key.isValidSignature($0, for: message) }
    }
    return isRight ? (try? JSONValue.parse(data[0]))?.object : nil
}

/// Where the server is now for an app whose server is [here], and the number of this message. [number] is that of the last one that
/// the app has followed: an older message never counts again.
func moved(_ line: String, keys: [String], here: String, number: Int64) -> (server: String, number: Int64)? {
    guard let m = signed("moved", line, keys), let server = m["server"]?.string, case .int(let new)? = m["number"], let old = m["from"]?.array,
          server.wholeMatch(of: #/https://[a-z0-9]([a-z0-9.\-]*[a-z0-9])?(:[0-9]{1,5})?/#) != nil,
          new > number, new < 1 << 31, server == here || old.contains(.string(here)) else { return nil }
    return (server, new)
}

/// What the user has to know about the app and its server
public enum Notice: Equatable, Sendable {
    /// It does not sync any more.
    case outdated
    /// Another device has a newer app, and what it has written cannot be read here.
    case behind
    /// It syncs until the end of this day.
    case ends(Day)
    /// The user's own server says that it has another address. Nobody has signed that, so the user decides.
    case moved(String)
}

extension Database {
    /// Another device has a newer app.
    public var isBehind: Bool { main.isBehind || shared.values.contains { $0.store.isBehind } }

    public func notice(_ error: APIError?, today: Day) -> Notice? {
        switch error {
        case .oldApp: return .outdated
        case .moved(let to): return API.isProtected(to) && API.normalize(to) == to && !to.contains { "?#@".contains($0) } ? .moved(to) : .outdated
        default: break
        }
        if isBehind { return .behind }
        // The user hears of the end 60 days before it.
        return settings["ends"]?.string.flatMap(Day.init(iso:)).flatMap { $0 < today + 61 ? .ends($0) : nil }
    }
}

extension Syncer {
    /// The address of the public service today. Empty if this app is not made for one.
    public var publicServer: String { server.isEmpty ? "" : storage.read().settings["moved"]?.object?["server"]?.string ?? server }

    /// Goes over to another server if the operator says so. False if this message is not for this app.
    @discardableResult
    public func follow(_ line: String) async -> Bool {
        let db = storage.read(), here = db.server.isEmpty ? publicServer : db.server
        guard let new = await follow(line, from: here) else { return false }
        return new != here
    }

    /// The new address of the server at [here], if the operator has signed this message
    private func follow(_ line: String, from here: String) async -> String? {
        let db = storage.read()
        guard let new = moved(line, keys: service.keys, here: here, number: db.settings["moved"]?.object?["number"]?.int ?? 0) else { return nil }
        if db.server == here { await move(to: new.server) }
        storage.edit { $0.set("moved", .object(["number": .int(new.number), "server": .string(new.server)])) }
        return new.server
    }

    /// The account is at another address from now on. Its key stays the same, and so does everything that is here: if the new
    /// server lacks something, the next sync brings it there.
    public func move(to server: String) async {
        try? await gate.run {
            let db = storage.read()
            guard db.server != server else { return }
            var new = db
            new.move(to: server)
            // The old one stays: another device may still look for it there in the keychain.
            if db.hasAccount, let secret = tokens.secret(of: db.account) { tokens.setSecret(secret, of: new.account) }
            storage.edit { $0.move(to: server) }
        }
    }

    /// The server at [here] names another address, and the operator has not signed it. The user knows whether a server of their own has
    /// moved, but not whether that of the public service has: there only a new version of the app helps.
    func unsigned(_ line: String, from here: String) -> APIError { !here.isEmpty && here == publicServer ? .oldApp : .moved(line) }

    /// Asks a server how one can sign in there. It may be at another address by now: then the new one answers.
    public func authOptions(_ server: String) async throws -> (String, AuthOptions) {
        let here = API.normalize(server)
        do { return (here, try await api(here).authOptions()) } catch APIError.moved(let line) {
            guard let new = await follow(line, from: here) else { throw unsigned(line, from: here) }
            return (new, try await api(new).authOptions())
        }
    }

    /// The server of the public service does not answer. Perhaps it has another address now. Nil if there is no connection at all.
    func lookForServer() async -> Bool? {
        let here = storage.read().server
        guard !service.keys.isEmpty, !here.isEmpty, here == publicServer else { return false }
        var answered = false
        for place in service.places {
            guard let url = URL(string: place) else { continue }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.timeoutInterval = 10
            guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            answered = true
            for line in String(decoding: data.prefix(1 << 16), as: UTF8.self).split(whereSeparator: \.isNewline) {
                if await follow(String(line)) { return true }
            }
        }
        return answered ? false : nil
    }
}
