import Foundation

// Shared lists. Each one is a store of its own with a secret of its own, and here is how the rows of the account and those of
// the shared lists make one whole: the screens see one set of lists and tasks and do not have to know where a row is.
// server/tools/asterleo.py has the same rules and explains them.

/// Where a list is and how it looks is a matter of taste, so these fields of a shared list are in the account of each member.
let placeFields: Set<String> = ["position", "group_id", "color", "sort_by", "show_completed"]

/// The same with these fields of a task.
let personalFields: Set<String> = ["my_day", "is_important", "reminder_at"]
private let movable: [DataTable] = [.lists, .tasks, .steps]

public struct SharedList: Sendable {
    var store: RowStore, keys: Keys
    /// There is another secret, and it could not be opened: the user needs a new link. What has been edited stays here until then.
    public internal(set) var locked = false

    init(keys: Keys) { (store, self.keys) = (RowStore(DataTable.ofSharedList), keys) }

    init?(_ o: Row) {
        guard let secret = o["secret"]?.string.flatMap(Data.init(secret:)), let store = RowStore(o, DataTable.ofSharedList) else { return nil }
        (self.store, keys, locked) = (store, Keys(secret: secret), o["locked"]?.bool == true)
    }

    var encoded: Row { store.encoded.adding(["secret": .string(keys.secret.hex), "locked": .bool(locked)]) }
}

public struct Person: Identifiable, Hashable, Sendable {
    public let id: String, name: String
    /// The color of their circle, see `tones`
    public let tone: Int

    public init(id: String, name: String, tone: Int = 0) { (self.id, self.name, self.tone) = (id, name, tone) }
}

/// A null place is the account, any other one is the id of a shared list.
extension Database {
    var sharedIDs: [String] { shared.keys.sorted() }
    func store(_ place: String?) -> RowStore? { place.map { shared[$0]?.store } ?? main }

    mutating func change(_ place: String?, _ body: (inout RowStore) -> Void) {
        if let place { if shared[place] != nil { body(&shared[place]!.store) } } else { body(&main) }
    }

    mutating func write(_ place: String?, _ t: DataTable, _ id: String, _ fields: Row) {
        let now = time() + clock
        change(place) { $0.write(t, id, fields, now: now) }
    }

    mutating func put(_ place: String?, _ t: DataTable, _ row: Row) { change(place) { $0.put(t, row) } }

    // MARK: What the screens show

    /// The shared list where this row is; nil if it is a row of the account.
    public func place(_ t: DataTable, _ id: String) -> String? {
        if t == .lists { return sharedList(id) }
        return main.live(t, id) != nil ? nil : sharedIDs.first { shared[$0]!.store.live(t, id) != nil }
    }

    /// The list itself if it is a shared one
    public func sharedList(_ id: String) -> String? { shared[id] != nil && main.live(.lists, id) == nil ? id : nil }

    private func listRow(_ id: String) -> Row {
        let mine = main.row(.spaces, id) ?? [:]
        var row: Row = ["id": .string(id), "name": .string(shared[id]?.store.row(.lists, id)?["name"]?.string ?? "")]  // its deletion by a member does not count: they leave it instead
        for f in placeFields { row[f] = mine[f] ?? .null }
        return row
    }

    private func taskRow(_ list: String, _ task: Row) -> Row {
        let own = main.live(.own, task.id)
        return task.adding(["list_id": .string(list), "my_day": own?["my_day"] ?? .null, "is_important": .bool(own?["is_important"]?.bool == true), "reminder_at": own?["reminder_at"] ?? .null])
    }

    /// Nobody can put a row in the place of one of the account.
    func sharedRows(_ t: DataTable) -> [Row] {
        if t == .lists { return sharedIDs.filter { main.live(t, $0) == nil }.map(listRow) }
        var seen: Set<String> = []
        return sharedIDs.flatMap { list in
            shared[list]!.store.allLive(t).filter { main.live(t, $0.id) == nil && seen.insert($0.id).inserted }.map { t == .tasks ? taskRow(list, $0) : $0 }
        }
    }

    /// A row as the screens see it
    func seen(_ t: DataTable, _ id: String) -> Row? {
        if let mine = main.live(t, id) { return mine }
        if t == .lists { return shared[id] == nil ? nil : listRow(id) }
        guard let list = place(t, id), let row = shared[list]?.store.live(t, id) else { return nil }
        return t == .tasks ? taskRow(list, row) : row
    }

    /// The user's own name among the members, as the server knows it
    public func member(_ list: String) -> String { main.row(.spaces, list)?["member"]?.string ?? "" }
    public func owns(_ list: String) -> Bool { main.row(.spaces, list)?["owner"]?.bool == true }

    /// Members with the names that they have given themselves
    public func people(_ list: String) -> [Person] {
        let all = shared[list]?.store.allLive(.people) ?? []
        return zip(all, tones(all.map(\.id))).map { Person(id: $0.id, name: $0["name"]?.string ?? "", tone: $1) }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    /// How the user is called in shared lists
    public var ownName: String { sharedIDs.compactMap { shared[$0]!.store.row(.people, member($0))?["name"]?.string }.first { !$0.isEmpty } ?? "" }
    public mutating func setOwnName(_ list: String, _ name: String) { write(list, .people, member(list), ["name": .string(name)]) }

    // MARK: Editing

    /// An edit of a list, a task or a step, wherever it is
    mutating func apply(_ t: DataTable, _ id: String, _ fields: Row) {
        var new = fields
        if t == .tasks, let to = new["list_id"]?.string, sharedList(to) != place(t, id) {
            moveTask(id, to: to)
            new["list_id"] = nil
        }
        guard let list = place(t, id) else {
            if !new.isEmpty { write(nil, t, id, new) }
            return
        }
        let (personal, common) = new.split(t == .tasks ? personalFields : t == .lists ? placeFields : [])
        if !personal.isEmpty { if t == .tasks { write(nil, .own, id, personal.adding(["deleted": false])) } else { write(nil, .spaces, id, personal) } }
        if !common.isEmpty { write(list, t, id, common) }
    }

    // MARK: Moving between the account and shared lists

    /// A row leaves its old place only after it has arrived at the new one. Otherwise it would be nowhere if this device broke
    /// down in between.
    func isHeld(_ place: String?, _ t: DataTable, _ id: String) -> Bool {
        guard movable.contains(t), store(place)?.row(t, id)?.isDeleted == true else { return false }
        return ([nil] + shared.keys.map(Optional.some)).contains { $0 != place && store($0)?.live(t, id) != nil && store($0)!.marked(t).contains(id) }
    }

    /// Puts a row into another store, with the times of its fields and the history of its note.
    mutating func bringIn(_ target: String?, _ t: DataTable, _ from: Row, _ fields: Row = [:]) {
        guard let store = store(target) else { return }
        let whole = from.without(["moved"]).adding(["deleted": false]), id = whole.id
        guard let old = store.row(t, id) else {
            return put(target, t, whole.edited(id, fields.adding(["deleted": false]), at: max(time() + clock, whole.updated + 1)))
        }
        if !old.isDeleted { return followRow(target, t, whole) }  // another device has brought it already
        write(target, t, id, whole.adding(fields).adding(old["moved"] == nil ? [:] : ["moved": .null]))
    }

    /// My Day, the star and the reminder of a task that goes into a shared list, with the times when they were set
    private mutating func keepOwn(_ task: Row) {
        if main.row(.own, task.id) != nil {
            var fields: Row = ["deleted": false]
            for f in personalFields { fields[f] = task[f] ?? .null }
            write(nil, .own, task.id, fields)
        } else if personalFields.contains(where: { task[$0]?.isSet == true }) { main.put(.own, task.only(personalFields)) }
    }

    /// Moves a task with its steps into the list of another store.
    mutating func moveTask(_ id: String, to list: String) {
        let from = place(.tasks, id), to = sharedList(list)
        guard let source = store(from), var task = source.row(.tasks, id) else { return }
        var gone: Row = ["deleted": true]
        if from == nil, let to { gone["moved"] = .string(to) }
        if let from {
            if to == nil {
                task = taskRow(from, task)
                if main.live(.own, id) != nil { write(nil, .own, id, ["deleted": true]) }
            }
        } else {
            keepOwn(task)
            task = task.without(personalFields)
        }
        bringIn(to, .tasks, task, ["list_id": .string(list)])
        write(from, .tasks, id, gone)
        for step in source.allLive(.steps) where step["task_id"]?.string == id {
            bringIn(to, .steps, step)
            write(from, .steps, step.id, gone)
        }
    }

    /// Edits that lose against the move of their row: those made here, and those that others have sent before this device sent
    /// the move. Call it before the answer is taken in, and [followMoves] after that.
    func late(_ reply: Reply) -> [RowID: Row] {
        var edits: [RowID: Row] = [:]
        for t in movable { for id in main.marked(t) { if let r = main.live(t, id) { edits[RowID(table: t, id: id)] = r } } }
        // An edit from the server counts instead of the one that was made here.
        for (t, r) in reply.items where movable.contains(t) && !r.isDeleted && main.row(t, r.id)?.moved != nil { edits[RowID(table: t, id: r.id)] = r }
        return edits
    }

    mutating func followMoves(_ late: [RowID: Row]) {
        for (at, edit) in late {
            guard let now = main.row(at.table, at.id), now.isDeleted, now.moved != nil else { continue }
            moving[at] = moving[at].map { .merge(local: $0, remote: edit.adding(["rev": 0]), linear: false, copied: false) } ?? edit
        }
    }

    private func isReady(_ list: String?) -> Bool { list.flatMap { shared[$0] }?.store.isReady == true }

    /// What another device has edited or added here without knowing yet that the list is shared goes there, too.
    mutating func joinLate() {
        if shared.isEmpty, moving.isEmpty { return }
        for t in movable {
            for r in main.allLive(t) where r.moved.map({ shared[$0] != nil }) == true {
                moving[RowID(table: t, id: r.id)] = r  // an edit that is later than the move has brought it back
                write(nil, t, r.id, ["deleted": true])
            }
        }
        func target(_ t: DataTable, _ id: JSONValue?) -> String? {
            let to = main.row(t, id?.string ?? "").flatMap { $0.isDeleted ? $0.moved : nil }
            return isReady(to) ? to : nil
        }
        for r in main.allLive(.tasks) { if let to = target(.lists, r["list_id"]) { moveTask(r.id, to: to) } }
        for r in main.allLive(.steps) {
            guard let to = target(.tasks, r["task_id"]) else { continue }
            bringIn(to, .steps, r)
            write(nil, .steps, r.id, ["deleted": true, "moved": .string(to)])
        }
        for (at, edit) in moving {
            let to = main.row(at.table, at.id)?.moved
            if isReady(to) { followRow(to, at.table, edit) } else if let to, main.live(.spaces, to) != nil { continue }
            moving[at] = nil
        }
    }

    /// Joins an edit that was made in the old place with the row in the new one.
    private mutating func followRow(_ target: String?, _ t: DataTable, _ whole: Row) {
        let edit = t == .lists ? whole.only(["name"]) : whole, id = edit.id, personal = target == nil ? [] : personalFields
        guard let there = store(target)?.row(t, id) else {
            return bringIn(target, t, edit.without(personal), t == .tasks && target != nil ? ["list_id": .init(target)] : [:])
        }
        if t == .tasks, target != nil {
            if let own = main.row(.own, id) {
                let merged = Row.merge(local: edit.only(personalFields), remote: own.adding(["rev": .int(own.rev)]), linear: false, copied: false)
                if merged.wire != own.wire { main.put(.own, merged) }
            } else { keepOwn(edit) }
        }
        let local = edit.without(personal.union(["moved", "list_id", "deleted"])).adding(edit.filter { $0.key == "base" })
        let merged = Row.merge(local: local, remote: there.adding(["rev": .int(there.rev)]), linear: false, copied: false).adding(there.filter { $0.key == "base" })
        if merged.wire != there.wire { put(target, t, merged) }
    }

    /// When a repeating task is finished, by whomever, the star and the reminder go on with the next one.
    mutating func follow(_ list: String) {
        guard let store = shared[list]?.store else { return }
        for r in store.allLive(.tasks) {
            guard let from = r["from"]?.string, let old = store.row(.tasks, from).map(TaskItem.init(row:)), old.isDone, main.row(.own, r.id) == nil,
                  let mine = main.live(.own, from).map(TaskItem.init(row:)) else { continue }
            let reminder = mine.row["reminder_at"]?.int.flatMap { $0 == 0 ? nil : $0 }
            guard mine.isImportant || reminder != nil else { continue }
            var days = 0
            if let due = TaskItem(row: r).due, let before = old.due { days = due - before }
            write(nil, .own, r.id, ["my_day": .null, "is_important": .bool(mine.isImportant), "reminder_at": reminder.map { .int($0 + Int64(days) * 86_400_000) } ?? .null, "deleted": false])
        }
    }

    // MARK: Sharing

    /// Everything goes to the server anew, sealed with another secret.
    private mutating func renew(_ list: String, _ secret: Data) {
        guard shared[list] != nil else { return }
        shared[list]!.keys = Keys(secret: secret)
        shared[list]!.locked = false
        shared[list]!.store.startOver()
    }

    mutating func lock(_ list: String, _ locked: Bool) { if let s = shared[list], s.locked != locked { shared[list]!.locked = locked } }

    /// The list is a shared one from now on, or it has got another secret.
    mutating func enter(_ list: String, _ secret: Data, _ about: Row) {
        let first: Row = main.row(.spaces, list) == nil ? ["created_at": .int(time())] : [:]
        write(nil, .spaces, list, first.adding(about).adding(["deleted": false, "done": false, "secret": .string(secret.hex)]))
        if shared[list] == nil { shared[list] = SharedList(keys: Keys(secret: secret)) } else { renew(list, secret) }  // with a new link: what has not been sent yet goes with the new secret
    }

    mutating func newSecret(_ list: String, _ secret: Data, epoch: Int64) {
        if let mine = main.row(.spaces, list), mine["secret"]?.string != secret.hex { write(nil, .spaces, list, ["secret": .string(secret.hex), "epoch": .int(epoch)]) }
        renew(list, secret)
    }

    /// Other devices of the user may have joined, left or got a new secret.
    mutating func openSpaces() {
        for r in main.all(.spaces).sorted(by: { $0.id < $1.id }) {
            let list = r.id, secret = r["secret"]?.string.flatMap(Data.init(secret:))
            if r.isDeleted {
                guard let s = shared[list] else { continue }
                for t in [DataTable.tasks, .steps] {
                    for id in s.store.marked(t) {
                        if let edit = s.store.live(t, id), main.live(t, id) != nil { followRow(nil, t, edit) }  // sharing was stopped: the list is in the account again
                    }
                }
                shared[list] = nil
            } else if let secret {
                if let s = shared[list] { if s.keys.secret != secret { renew(list, secret) } } else { shared[list] = SharedList(keys: Keys(secret: secret)) }
            }
        }
    }

    /// The list is not here any more. [done]: the server knows it.
    mutating func forget(_ list: String, done: Bool) {
        guard let s = shared[list] else { return }
        for own in main.allLive(.own) where s.store.row(.tasks, own.id) != nil { write(nil, .own, own.id, ["deleted": true]) }
        write(nil, .spaces, list, ["deleted": true, "done": .bool(done)])
        shared[list] = nil
    }

    /// Whether the message of the server says that there is something to fetch: `rev` is the last change of the account, and
    /// `spaces` has those of the shared lists, 0 for one that is not there any more.
    func isNews(_ message: Row) -> Bool {
        (message["rev"]?.int ?? 0) > main.revision || (message["spaces"]?.object ?? [:]).contains { id, rev in shared[id].map { rev.int == 0 || (rev.int ?? 0) > $0.store.revision } == true }
    }
}

private extension Row {
    /// The shared list into which this row of the account has moved
    var moved: String? { self["moved"]?.string.flatMap { $0.isEmpty ? nil : $0 } }
}

extension JSONValue {
    var isSet: Bool { self != .null && self != false }
}

extension Data {
    /// The 16 bytes of a secret, written in hexadecimal digits
    init?(secret: String) {
        let digits = secret.compactMap(\.hexDigitValue)
        guard digits.count == 32, secret.count == 32 else { return nil }
        self.init(stride(from: 0, to: 32, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }
}
