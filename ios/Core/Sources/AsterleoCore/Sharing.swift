import Foundation

/// A shared list as somebody sees it who only has the link.
public struct Look: Sendable {
    public let link: ListLink, name: String
    /// Names of the members
    public let people: [String]
    /// The open tasks
    public let tasks: [TaskItem]
    let store: RowStore
}

/// Who has access to a shared list, as the server says, the owner first.
public struct Members: Sendable {
    public struct Member: Identifiable, Hashable, Sendable {
        public let id: String, name: String, isOwner: Bool, isMe: Bool
        public init(id: String, name: String, isOwner: Bool, isMe: Bool) { (self.id, self.name, self.isOwner, self.isMe) = (id, name, isOwner, isMe) }
    }

    public let people: [Member]
    /// Whoever has the link can join.
    public let isOpen: Bool
}

/// What a device does with shared lists. All this needs a connection. The server side is rust/server/src/spaces.rs.
public struct Sharing: Sendable {
    let syncer: Syncer
    private var storage: Storage { syncer.storage }

    private func who() throws -> Who {
        guard let token = syncer.tokens.token() else { throw APIError.unauthorized }
        return .token(token)
    }

    @discardableResult
    private func space(_ list: String, _ action: String? = nil, _ body: Row? = nil) async throws -> Row {
        try await syncer.api().call(["spaces", list, action].compactMap { $0 }.joined(separator: "/"), body: body, who: who())
    }

    /// An edit after a request, unless the user has signed out in the meantime
    private func edit(_ start: Database, _ body: (inout Database) -> Void) { storage.edit { if $0.session == start.session { body(&$0) } } }

    /// The rows that go together with a request, so that nobody ever sees the list without them
    private func first(_ keys: Keys, _ people: [Row], _ list: Row? = nil) throws -> JSONValue {
        .array(try (people.map { (DataTable.people, $0) } + (list.map { [(DataTable.lists, $0)] } ?? [])).map { t, r in
            .object(["id": .string(keys.name(t, r.id)), "rev": 0, "data": .string(try keys.seal(t, r))])
        })
    }

    /// With which a member introduces themselves: to whom a new secret is sealed, and how they are called
    private func card(_ db: Database, _ member: String, _ name: String, _ key: String) -> Row {
        let now = JSONValue.int(db.time() + db.clock)
        return ["id": .string(member), "name": .string(name), "key": .string(key), "deleted": false, "created_at": now, "updated_at": now]
    }

    private func members(_ info: Row) -> [String] { (info["members"]?.array ?? []).compactMap(\.string) }

    // MARK: Part of the sync

    /// The server hears that the user has left a list or does not share it any more.
    func passOnLeaving() async throws {
        let db = storage.read()
        for list in db.main.all(.spaces).filter({ $0.isDeleted && $0["done"]?.bool == false }).map(\.id).sorted() {
            try await space(list, "leave", [:])
            edit(db) { $0.write(nil, .spaces, list, ["done": true]) }
        }
    }

    /// False if the list is not here any more or cannot be synced now
    func sync(_ list: String, check: Bool) async throws -> Bool {
        for _ in 0..<4 {
            let db = storage.read()
            do { return try await syncer.exchange(list, check: check) } catch APIError.needsKey {
                guard try await repair(list, known: true) else { return false }
            } catch APIError.server(410) {
                edit(db) { $0.forget(list, done: true) }
                return false
            } catch APIError.server(404) {
                guard try await repair(list, known: false) else { return false }
            }
        }
        return false
    }

    /// Whether the server has done it
    private func tried(_ request: () async throws -> Void) async throws -> Bool {
        do { try await request() } catch let e as APIError where e != .offline { return false }
        return true
    }

    /// The server does not know the list or the member, or it has another key. True if it is worth trying again.
    private func repair(_ list: String, known: Bool) async throws -> Bool {
        let db = storage.read()
        guard let s = db.shared[list], let mine = db.main.live(.spaces, list) else { return false }
        let member = mine["member"]?.string ?? "", owner = mine["owner"]?.bool == true, epoch = mine["epoch"]?.int ?? 1
        let me = (s.store.row(.people, member) ?? card(db, member, "", mine["public"]?.string ?? "")).adding(["deleted": false])
        // Without it this device has never seen the list, and another one has to make it again.
        let row = s.store.row(.lists, list)
        func create() async throws {
            _ = try await syncer.api().call("spaces", body: [
                "id": .string(list), "member": .string(member), "key": .string(s.keys.check), "epoch": .int(epoch), "word": .string(s.keys.word), "items": first(s.keys, [me], row),
            ], who: who())
        }
        guard known else {
            // It was restored from a copy that is older than the list or than the member.
            if owner, row == nil { return false }
            let done = try await tried {
                if owner { try await create() } else { try await space(list, "join", ["word": .string(s.keys.word), "member": .string(member), "items": first(s.keys, [me])]) }
            }
            if done { edit(db) { $0.change(list) { $0.startOver() } } }
            return done  // the owner has to be first; until then the list stays as it is
        }
        let info: Row
        do { info = try await space(list) } catch APIError.server { return true }  // it is gone, and the next attempt finds that out
        if info["key"]?.string == s.keys.check { return true }
        let there = info["epoch"]?.int ?? 0
        if there < epoch {
            // The copy is older than the present key.
            guard owner, row != nil else { return false }
            try await changeKey(list, info, s.keys, epoch, remove: members(info).filter { s.store.row(.people, $0)?.isDeleted == true })
            return true
        }
        let sealer = info["sealer"]?.string ?? "", envelope = info["envelope"]?.string
        let key = sealer == mine["keeper"]?.string ? mine["keeper_key"]?.string : s.store.row(.people, sealer)?["key"]?.string
        if let envelope, let secret = Pocket.open(mine["private"]?.string ?? "", key ?? "", list, info["key"]?.string ?? "", envelope) {
            edit(db) { $0.newSecret(list, secret, epoch: there) }
            return true
        }
        // Two devices of the owner have begun to share the list at the same moment, and nothing is in it yet.
        var settled = false
        if owner, row != nil, envelope == nil { settled = try await tried(create) }
        edit(db) { if $0.shared[list]?.keys == s.keys { $0.lock(list, !settled) } }
        return settled
    }

    private func changeKey(_ list: String, _ info: Row, _ keys: Keys, _ epoch: Int64, remove: [String]) async throws {
        let db = storage.read()
        guard let s = db.shared[list], let mine = db.main.live(.spaces, list) else { throw APIError.server(410) }
        var envelopes: Row = [:]
        for m in members(info) where !remove.contains(m) {
            // Without a key a member needs a new link.
            let key = m == mine["member"]?.string ? mine["public"]?.string : s.store.row(.people, m)?["key"]?.string
            if let sealed = Pocket.seal(mine["private"]?.string ?? "", key ?? "", list, keys) { envelopes[m] = .string(sealed) }
        }
        try await space(list, "key", [
            "key": .string(keys.check), "epoch": .int(epoch), "word": .string(keys.word), "replaces": info["key"] ?? .null, "envelopes": .object(envelopes), "remove": .array(remove.map { .string($0) }),
            "items": first(keys, s.store.allLive(.people).filter { !remove.contains($0.id) }, s.store.row(.lists, list)),
        ])
        edit(db) {
            for m in remove { $0.write(list, .people, m, ["deleted": true]) }
            $0.newSecret(list, keys.secret, epoch: epoch)
        }
    }

    // MARK: What the user does

    /// The list [list] of the account is shared from now on. [name] is what the others see of the user.
    public func share(_ list: String, as name: String) async throws { try await share(list, as: name, keys: .new(), member: Keys.random().hex, pair: Pocket()) }

    func share(_ list: String, as name: String, keys: Keys, member: String, pair: Pocket) async throws {
        try await syncer.turns.run {
            try await syncer.sync()
            let db = storage.read()
            if db.shared[list] != nil { return }  // another device of the user was faster
            guard let found = db.main.live(.lists, list), found["is_default"]?.bool != true else { throw APIError.server(410) }
            let epoch = (db.main.row(.spaces, list)?["epoch"]?.int ?? 0) + 1, old = found.without(["is_default", "moved"]), common = old.without(placeFields)
            let me = card(db, member, name, pair.open)
            _ = try await syncer.api().call("spaces", body: [
                "id": .string(list), "key": .string(keys.check), "epoch": .int(epoch), "word": .string(keys.word), "member": .string(member), "items": first(keys, [me], common),
            ], who: who())
            var about: Row = [
                "epoch": .int(epoch), "member": .string(member), "private": .string(pair.secret), "public": .string(pair.open), "keeper": .string(member), "keeper_key": .string(pair.open), "owner": true,
            ]
            for f in placeFields { about[f] = old[f] ?? .null }
            edit(db) { [about] db in
                guard db.main.live(.lists, list) != nil else { return }
                db.enter(list, keys.secret, about)
                db.put(list, .people, me)
                db.bringIn(list, .lists, common)
                db.write(nil, .lists, list, ["deleted": true, "moved": .string(list)])
                for t in db.main.allLive(.tasks) where t["list_id"]?.string == list { db.moveTask(t.id, to: list) }
            }
            try await syncer.sync()
        }
    }

    /// The address of the web version, to which the links lead
    private static let web = "web"

    /// The link to a shared list. It leads to the web version if the server has one.
    public func link(to list: String) async throws -> String {
        let web = (try? await syncer.api().authOptions().web) ?? storage.read().settings[Self.web]?.string ?? ""
        storage.edit { $0.set(Self.web, .string(web)) }
        guard let secret = storage.read().shared[list]?.keys.secret else { throw APIError.server(410) }
        return ListLink(list: list, secret: secret).text(web: web)
    }

    /// What is behind a link, for somebody who has not joined yet
    public func look(_ link: ListLink) async throws -> Look {
        let keys = Keys(secret: link.secret)
        var store = RowStore(DataTable.ofSharedList), more = true
        while more {
            let reply = try await syncer.api().sync(list: link.list, keys: keys, cursor: store.cursor, changes: [:], who: .link(keys.word), check: false)
            if reply.more, reply.cursor == store.cursor { throw APIError.notAsterleo }
            store.merge(reply, sent: [:], keys: keys)
            more = reply.more
        }
        let tasks = store.allLive(.tasks).map(TaskItem.init(row:)).filter { !$0.isDone }.sorted(by: TaskItem.byPosition)
        return Look(link: link, name: store.row(.lists, link.list)?["name"]?.string ?? "", people: store.allLive(.people).map { $0["name"]?.string ?? "" }, tasks: tasks, store: store)
    }

    /// The user becomes a member of the list behind the link.
    public func join(_ link: ListLink, as name: String) async throws { try await join(link, as: name, member: Keys.random().hex, pair: Pocket()) }

    func join(_ link: ListLink, as name: String, member: String, pair: Pocket) async throws {
        try await syncer.turns.run {
            try await syncer.sync()
            let db = storage.read(), list = link.list
            if db.shared[list]?.locked == false { return }
            if db.main.live(.lists, list) != nil { throw APIError.server(409) }  // a list of the account
            // First only as a visitor: so the key of the owner is known before anybody can change it.
            let look = try await look(link), keys = Keys(secret: link.secret), me = card(storage.read(), member, name, pair.open)
            let info = try await space(list, "join", ["word": .string(keys.word), "member": .string(member), "items": first(keys, [me])])
            let owner = info["owner"]?.string ?? ""
            edit(db) {
                $0.enter(list, link.secret, [
                    "epoch": info["epoch"] ?? .null, "member": .string(member), "private": .string(pair.secret), "public": .string(pair.open), "owner": .bool(owner == member),
                    "position": .double($0.lists.reduce(0) { max($0, $1.position) } + 1), "show_completed": true,
                    // Whose new secrets are to be trusted from now on
                    "keeper": .string(owner), "keeper_key": owner == member ? .string(pair.open) : look.store.row(.people, owner)?["key"] ?? "",
                ])
                $0.change(list) { store in
                    for t in DataTable.ofSharedList { for r in look.store.all(t) where store.row(t, r.id) == nil { store.keep(t, r) } }
                    store.put(.people, me)
                }
            }
            try await syncer.sync()
        }
    }

    public func members(of list: String) async throws -> Members {
        let info = try await space(list), names = Dictionary(uniqueKeysWithValues: storage.read().people(list).map { ($0.id, $0.name) })
        return Members(people: members(info).map { .init(id: $0, name: names[$0] ?? "", isOwner: $0 == info["owner"]?.string, isMe: $0 == info["member"]?.string) }, isOpen: info["open"]?.bool == true)
    }

    /// Takes the list away from these members, and gives the others a new secret. Without a name only the link changes.
    public func remove(_ who: [String], from list: String) async throws { try await remove(who, from: list, keys: .new()) }

    func remove(_ who: [String], from list: String, keys: Keys) async throws {
        try await syncer.turns.run {
            try await syncer.sync()
            let info = try await space(list), known = storage.read().main.row(.spaces, list)?["epoch"]?.int ?? 0
            try await changeKey(list, info, keys, max(known, info["epoch"]?.int ?? 0) + 1, remove: members(info).filter(who.contains))
            try await syncer.sync()
        }
    }

    /// Switches the link on or off. Those who have joined stay.
    public func setOpen(_ list: String, _ open: Bool) async throws { try await space(list, "open", ["open": .bool(open)]) }

    /// A member leaves the list. If it is the owner, the others lose it, and with [keep] it is a list of the account again.
    public func leave(_ list: String, keep: Bool) async throws {
        try await syncer.turns.run {
            try await syncer.sync()
            let db = storage.read()
            if db.shared[list] == nil { return }
            if !db.owns(list) {
                edit(db) { $0.write(list, .people, $0.member(list), ["deleted": true]) }
                do { _ = try await syncer.exchange(list, check: false) } catch let e as APIError where e != .offline && e != .unauthorized {}
            }
            edit(db) { db in
                if keep, db.owns(list), let row = db.shared[list]?.store.row(.lists, list) {
                    var place: Row = [:]
                    for f in placeFields { place[f] = db.main.row(.spaces, list)?[f] ?? .null }
                    db.bringIn(nil, .lists, row, place)
                    for t in db.shared[list]!.store.allLive(.tasks) { db.moveTask(t.id, to: list) }
                }
                db.forget(list, done: false)
            }
            try await syncer.sync()
        }
    }
}
