import Foundation

public enum DataTable: String, CaseIterable, Sendable { case groups, lists, tasks, steps, views }

/// Names a row on this device.
struct RowID: Hashable, Sendable { var table: DataTable, id: String }

/// An answer of the server, see rust/server/src/sync.rs.
struct Reply {
    var cursor: String, more = false, reset = false, now: Int64 = 0
    /// The last revision that the device may have seen before the server was restored from a copy.
    var copy: Int64 = 0
    /// Revisions of the rows that are stored now.
    var accepted: [RowID: Int64] = [:]
    /// Rows with their revision in `rev`.
    var items: [(DataTable, Row)] = []
    var rejected: Set<RowID> = []
    /// Names and revisions of rows that cannot be read.
    var damaged: [String: Int64] = [:]
    var digest: String?
}

/// Local copy of the data with the rules for editing and merging. The apps always work with it; the server is only
/// needed for syncing. server/tools/asterleo.py and the Android app have the same rules: change them together,
/// tests/rules.json checks that they agree.
public struct Database: Sendable {
    public private(set) var rows: [DataTable: [String: Row]] = [:]
    public private(set) var dirty: [DataTable: Set<String>] = [:]
    /// How far this device has read the changes on the server.
    public private(set) var cursor = ""
    public var revision: Int64 { Int64(cursor.prefix { $0 != "." }) ?? 0 }
    /// How far the clock of the server is ahead of this device, in milliseconds.
    public private(set) var clock: Int64 = 0
    /// Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit
    /// or start.
    private var refused: [RowID: Int64] = [:]
    /// Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read.
    private var others: [String: Int64] = [:]
    public private(set) var server = ""
    public private(set) var username = ""
    /// Changes with every sign-in, so that a late answer to a previous user is not mixed in.
    public private(set) var session = ""
    /// Settings of this device only.
    public private(set) var settings: Row = [:]
    /// The clock of the device.
    var time: @Sendable () -> Int64 = { Date().milliseconds }
    /// There is something to save.
    var touched = false

    public init() {}

    public var hasAccount: Bool { !username.isEmpty }
    /// The secrets of different accounts are kept under these names.
    var account: String { "\(username) \(server)" }
    public var pending: Int { dirty.values.reduce(0) { $0 + $1.count } }

    // MARK: File

    public init(data: Data) throws {
        guard let o = try JSONValue.parse(data).object, let tables = o["rows"]?.object, let marks = o["dirty"]?.object else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let current = o["format"]?.int == Self.format
        for t in DataTable.allCases {
            dirty[t] = Set((marks[t.rawValue]?.array ?? []).compactMap(\.string))
            for case .object(var r) in tables[t.rawValue]?.array ?? [] {
                guard let id = r["id"]?.string else { continue }
                if !current { r["base"] = nil }
                rows[t, default: [:]][id] = r
            }
        }
        cursor = o["cursor"]?.string ?? ""
        others = (o["others"]?.object ?? [:]).compactMapValues(\.int)
        // The versions before the encryption counted the changes in another way.
        if !current { startOver() }
        touched = false
        clock = o["clock"]?.int ?? 0
        server = o["server"]?.string ?? ""
        username = o["username"]?.string ?? ""
        session = o["session"]?.string ?? ""
        settings = o["settings"]?.object ?? [:]
    }

    public func data() throws -> Data {
        var tables: Row = [:], marks: Row = [:]
        for t in DataTable.allCases {
            tables[t.rawValue] = .array((rows[t] ?? [:]).values.map { .object($0) })
            marks[t.rawValue] = .array((dirty[t] ?? []).map { .string($0) })
        }
        return try JSONValue.object([
            "rows": .object(tables), "dirty": .object(marks), "format": .int(Self.format), "cursor": .string(cursor),
            "others": .object(others.mapValues { .int($0) }), "clock": .int(clock), "server": .string(server),
            "username": .string(username), "session": .string(session), "settings": .object(settings),
        ]).data()
    }

    /// The latest time that a server may name, the year 2100: the stamps stay numbers that every app can count with.
    private static let latestStamp: Int64 = 4_102_444_800_000
    private static let keepDeleted: Int64 = 60 * 24 * 3_600_000
    private static let format: Int64 = 3

    // MARK: Account

    public mutating func signedIn(server: String, username: String) {
        if hasAccount, server != self.server || username != self.username { signOut() }
        self.server = server
        self.username = username
        session = Identifiers.random()
        touched = true
    }

    /// Forgets the user but keeps the server address and the settings of the device.
    public mutating func signOut() {
        rows = [:]
        dirty = [:]
        cursor = ""
        refused = [:]
        others = [:]
        username = ""
        session = ""
        touched = true
    }

    public mutating func set(_ key: String, _ value: JSONValue?) {
        guard settings[key] != value else { return }
        settings[key] = value
        touched = true
    }

    // MARK: Sync

    /// Whether there is something to send.
    var isWaiting: Bool {
        dirty.contains { t, ids in ids.contains { id in rows[t]?[id].map { refused[RowID(table: t, id: id)] != $0.updated } ?? false } }
    }

    /// Rows to send, at most [limit]. A list goes after its tasks: otherwise the other devices would think that they are to
    /// be kept.
    func outgoing(limit: Int = 300, size: Int = 1_000_000) -> [DataTable: [Row]] {
        var out: [DataTable: [Row]] = [:], last: [Row] = [], count = 0, room = size
        func take(_ t: DataTable, _ r: Row) {
            guard count < limit, room > 0 else { return }
            out[t, default: []].append(r)
            count += 1
            room -= 300 + (r["note"]?.string?.utf8.count ?? 0) * 3 / 2
        }
        for t in DataTable.allCases {
            for id in dirty[t] ?? [] {
                guard let r = rows[t]?[id], refused[RowID(table: t, id: id)] != r.updated else { continue }
                if t == .lists, r.isDeleted { last.append(r) } else { take(t, r) }
            }
        }
        for r in last { take(.lists, r) }
        return out
    }

    /// Takes in the answer of the server to [sent].
    mutating func merge(_ reply: Reply, sent: [DataTable: [Row]]) {
        touched = true
        // The server was restored from a copy: every row is compared anew, and what it lacks is sent again.
        if reply.reset { startOver() }
        for (t, table) in sent {
            for before in table {
                guard let id = before["id"]?.string else { continue }
                let row = RowID(table: t, id: id)
                if reply.rejected.contains(row) { refused[row] = before.updated }
                guard let rev = reply.accepted[row], var now = rows[t]?[id] else { continue }
                refused[row] = nil
                now["base"] = nil
                if now.updated == before.updated {
                    dirty[t]?.remove(id)
                    now = now.wire
                } else if now["note"] != nil, now.version != before.version {
                    // The note that has just been accepted is what the next edit started from.
                    now["base"] = before.noteBase
                }
                now["rev"] = .int(rev)
                rows[t]![id] = now
            }
        }
        for (t, remote) in reply.items {
            guard let id = remote["id"]?.string else { continue }
            let local = rows[t]?[id]
            if let local, local.rev >= remote.rev { continue }
            refused[RowID(table: t, id: id)] = nil
            let edited = dirty[t]?.contains(id) == true  // here and not sent yet, or not compared yet
            // Later versions never have earlier stamps. If this one has, the server has given out an old version as a new one.
            let old = !edited && local.map { remote.updated < $0.updated } == true
            if let local, edited || old {
                let merged = Row.merge(local: local, remote: remote, linear: !old && local.rev > 0, copied: old || (local.rev < 0 && remote.rev <= reply.copy))
                if merged.wire != remote.wire {
                    rows[t]![id] = merged
                    dirty[t, default: []].insert(id)
                    continue
                }
            }
            dirty[t]?.remove(id)
            rows[t, default: [:]][id] = remote
        }
        cursor = reply.cursor
    }

    /// Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again.
    mutating func merge(_ reply: Reply, sent: [DataTable: [Row]], keys: Keys) {
        merge(reply, sent: sent)
        if !others.isEmpty { for (t, r) in reply.items { others[keys.name(t, r["id"]?.string ?? "")] = nil } }
        guard !reply.damaged.isEmpty else { return }
        var here: [String: RowID] = [:]
        for (t, table) in rows { for id in table.keys { here[keys.name(t, id)] = RowID(table: t, id: id) } }
        for (name, rev) in reply.damaged {
            if let row = here[name] {
                rows[row.table]![row.id]!["rev"] = .int(rev)
                dirty[row.table, default: []].insert(row.id)
            } else { others[name] = rev }
        }
    }

    /// Sets the clock by the server, which looked at its own at some moment between [asked] and now. Nobody knows when, so a
    /// slow answer changes nothing as long as the difference known so far is possible.
    mutating func setClock(server: Int64, asked: Int64) {
        let now = time(), server = min(server, Self.latestStamp), ahead = max(server - now, min(server - min(asked, now), clock))
        guard ahead != clock else { return }
        clock = ahead
        touched = true
    }

    /// After everything has been read. Gives the same result on every device that does it.
    mutating func settle() {
        let home = defaultList?.id ?? Identifiers.named("default list")
        if defaultList == nil {
            write(.lists, home, ["name": "Tasks", "is_default": true, "deleted": false, "position": 0, "show_completed": true, "created_at": 0])
        }
        for t in tasks {
            let old = rows[.lists]?[t.listID]
            if let old, !old.isDeleted { continue }
            // The list was deleted on one device while another one added or edited a task in it.
            rows[.tasks]![t.id] = t.row.with("list_id", .string(home), at: max(t.row.stamp("list_id"), old?.updated ?? 0) + 1)
            dirty[.tasks, default: []].insert(t.id)
            touched = true
        }
    }

    /// Checksum of the names and revisions, the same as on the server when both have the same data.
    func digest(_ keys: Keys) -> String {
        var sum: UInt64 = 0
        func add(_ name: String, _ rev: Int64) { sum &+= sha256("\(name)/\(rev)").prefix(8).reduce(0) { $0 << 8 | UInt64($1) } }
        for (name, rev) in others { add(name, rev) }
        for (t, table) in rows { for (id, r) in table where r.rev > 0 { add(keys.name(t, id), r.rev) } }
        let s = String(sum, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    /// Compares every row with the server anew.
    mutating func startOver() {
        for (t, table) in rows {
            dirty[t, default: []].formUnion(table.keys)
            rows[t] = table.mapValues { $0.merging(["rev": $0.rev == 0 ? 0 : -1]) { $1 } }
        }
        others = [:]
        cursor = ""
        touched = true
    }

    /// Old deletions do not have to take up space on every device.
    mutating func forgetDeletions(_ keys: Keys) {
        let oldest = time() - Self.keepDeleted
        for (t, table) in rows {
            for (id, r) in table where r.isDeleted && r.updated < oldest && dirty[t]?.contains(id) != true {
                others[keys.name(t, id)] = r.rev
                rows[t]![id] = nil
                touched = true
            }
        }
    }

    // MARK: Reading

    private func live(_ t: DataTable, _ id: String) -> Row? { rows[t]?[id].flatMap { $0.isDeleted ? nil : $0 } }
    private func all<E: Entity>(_ t: DataTable) -> [E] {
        (rows[t] ?? [:]).values.filter { !$0.isDeleted }.map(E.init(row:)).sorted(by: E.byPosition)
    }

    public var groups: [ListGroup] { all(.groups) }
    public var lists: [TaskList] { all(.lists) }
    public var tasks: [TaskItem] { all(.tasks) }
    public var stepsByTask: [String: [Step]] { Dictionary(grouping: all(.steps), by: \Step.taskID) }
    public func steps(of task: String) -> [Step] { (all(.steps) as [Step]).filter { $0.taskID == task } }
    public func task(_ id: String) -> TaskItem? { live(.tasks, id).map(TaskItem.init(row:)) }
    public func list(_ id: String) -> TaskList? { live(.lists, id).map(TaskList.init(row:)) }
    public func group(_ id: String) -> ListGroup? { live(.groups, id).map(ListGroup.init(row:)) }
    public var defaultList: TaskList? { lists.first(where: \.isDefault) }

    /// Built-in views get the same id on every device.
    private func viewID(_ kind: String) -> String { Identifiers.named("\(defaultList?.id ?? "null")/\(kind)") }

    /// Key of the theme, the same as in the other apps.
    public func theme(of view: ViewRef) -> String? {
        if let id = view.listID { return list(id)?.color }
        return live(.views, viewID(view.kind))?["color"]?.string
    }

    // MARK: Editing

    private mutating func write(_ t: DataTable, _ id: String, _ fields: Row) {
        let old = rows[t]?[id] ?? [:]
        // A new edit is always later than the previous one, even if the device clock is behind.
        rows[t, default: [:]][id] = old.edited(id, fields, at: max(time() + clock, old.updated + 1))
        dirty[t, default: []].insert(id)
        touched = true
    }

    @discardableResult
    mutating func add(_ t: DataTable, id: String = Identifiers.random(), _ fields: Row) -> String {
        write(t, id, ["created_at": .int(time()), "deleted": false].merging(fields) { $1 })
        return id
    }

    /// Fields that belong together are given together, even if some of them stay the same.
    public mutating func edit(_ t: DataTable, _ id: String, _ fields: Row) {
        guard let old = live(t, id), fields.contains(where: { old[$0.key] ?? .null != $0.value }) else { return }
        write(t, id, fields)
    }

    public mutating func setTheme(of view: ViewRef, _ key: String?) {
        if let id = view.listID { return edit(.lists, id, ["color": .init(key)]) }
        write(.views, viewID(view.kind), ["kind": .string(view.kind), "color": .init(key), "deleted": false])
    }

    private func top<E: Entity>(_ xs: [E]) -> JSONValue { .double(xs.reduce(1) { min($0, $1.position) } - 1) }
    private func bottom<E: Entity>(_ xs: [E]) -> JSONValue { .double(xs.reduce(0) { max($0, $1.position) } + 1) }

    @discardableResult
    public mutating func addGroup(_ name: String) -> String { add(.groups, ["name": .string(name), "position": bottom(groups)]) }

    @discardableResult
    public mutating func addList(_ name: String, group: String? = nil) -> String {
        add(.lists, ["name": .string(name), "group_id": .init(group), "position": bottom(lists), "show_completed": true])
    }

    /// Returns nil until the first sync has brought the default list.
    @discardableResult
    public mutating func addTask(_ title: String, list: String? = nil, important: Bool = false, myDay: Bool = false, due: Day? = nil,
                                 reminder: Date? = nil, recurrence: Recurrence? = nil, today: Day = .today) -> String? {
        guard let list = list ?? defaultList?.id else { return nil }
        let due = due ?? (recurrence == nil ? nil : today)
        return add(.tasks, [
            "list_id": .string(list), "title": .string(title), "note": "", "is_completed": false,
            "is_important": .bool(important), "my_day": .init(myDay ? today.iso : nil), "due_date": .init(due?.iso),
            "reminder_at": reminder.map { .int($0.milliseconds) } ?? .null,
            "recurrence": .init(recurrence?.anchored(to: due!).encoded), "position": top(tasks),
        ])
    }

    @discardableResult
    public mutating func addStep(_ title: String, to task: String) -> String {
        add(.steps, ["task_id": .string(task), "title": .string(title), "is_completed": false, "position": bottom(steps(of: task))])
    }

    /// [from] is the text that the user started from. Another one may have come since then.
    public mutating func setNote(_ id: String, _ text: String, from: String) {
        guard let old = task(id)?.note else { return }
        let new = String(mergeText(base: from, ours: old, theirs: text).prefix(maxNote))
        if new != old { write(.tasks, id, ["note": .string(new)]) }
    }

    public mutating func setMyDay(_ id: String, _ on: Bool, today: Day = .today) {
        edit(.tasks, id, ["my_day": .init(on ? today.iso : nil)])
    }

    public mutating func setReminder(_ id: String, _ date: Date?) {
        edit(.tasks, id, ["reminder_at": date.map { .int($0.milliseconds) } ?? .null])
    }

    public mutating func setRecurrence(_ id: String, _ rule: Recurrence?, today: Day = .today) {
        guard let t = task(id) else { return }
        let due = t.due ?? today
        edit(.tasks, id, rule == nil ? ["recurrence": nil]
            : ["recurrence": .init(rule!.anchored(to: due).encoded), "due_date": .string(due.iso)])
    }

    public mutating func setDue(_ id: String, _ due: Day?) {
        guard let t = task(id) else { return }
        // No recurrence without a due date; a new due date supplies the day of the month.
        var rule = due == nil ? nil : t.recurrence
        rule?.day = nil
        edit(.tasks, id, ["due_date": .init(due?.iso), "recurrence": .init(due.flatMap { rule?.anchored(to: $0).encoded })])
    }

    public mutating func setDone(_ id: String, _ done: Bool, now: Date? = nil) {
        guard let t = task(id), t.isDone != done else { return }
        let now = now ?? Date(milliseconds: time())
        let rule = t.recurrence
        var fields: Row = ["is_completed": .bool(done), "completed_at": done ? .int(now.milliseconds) : .null]
        if done, rule != nil { fields["recurrence"] = .null }
        write(.tasks, id, fields)
        guard done, let rule else { return }
        let today = Day(now), due = t.due ?? today, next = rule.next(after: due, today: today)
        // Same id on every device: completing the task twice offline creates no duplicate.
        let nextID = Identifiers.named("\(id)/\(next.iso)")
        guard rows[.tasks]?[nextID] == nil else { return }
        write(.tasks, nextID, t.row.merging([
            "is_completed": false, "completed_at": nil, "my_day": nil, "due_date": .string(next.iso),
            "reminder_at": t.reminder.map { .int($0.adding(days: next - due).milliseconds) } ?? .null,
            "recurrence": .string(rule.anchored(to: due).encoded), "created_at": .int(now.milliseconds),
        ]) { $1 })
        // The note goes on from here: if another device has made the same task, the two notes have a common past.
        let new = rows[.tasks]![nextID]!
        rows[.tasks]![nextID] = .pack(nextID, new.fields, new.stamps.merging(["note": t.row.stamp("note")]) { $1 }, was: t.row.was)
        for s in steps(of: id) {
            write(.steps, Identifiers.named("\(nextID)/\(s.id)"), s.row.merging(["task_id": .string(nextID), "is_completed": false]) { $1 })
        }
    }

    public mutating func delete(_ t: DataTable, _ id: String) { edit(t, id, ["deleted": true]) }

    public mutating func restore(_ task: TaskItem) { write(.tasks, task.id, task.row.merging(["deleted": false]) { $1 }) }

    public mutating func deleteList(_ id: String) {
        for t in tasks where t.listID == id { delete(.tasks, t.id) }
        delete(.lists, id)
    }

    /// The lists of the group stay.
    public mutating func deleteGroup(_ id: String) {
        for l in lists where l.groupID == id { edit(.lists, l.id, ["group_id": nil]) }
        delete(.groups, id)
    }

    /// Adds what another app had. The rows have the same id at every import and the time of their last change there. What has
    /// been deleted here stays deleted, unless the user asks to [restore] it.
    public mutating func bring(_ data: TodoData, restore: Bool = false) -> Brought {
        var result = Brought()
        for t in [DataTable.lists, .tasks, .steps] {
            for new in data.rows[t] ?? [] {
                guard let id = new["id"]?.string else { continue }
                let count = t == .tasks ? 1 : 0
                let whole = (["deleted": false, "todo": .string(new.importMarks(t))] as Row).merging(new) { $1 }
                guard let old = rows[t]?[id] else {
                    rows[t, default: [:]][id] = whole
                    dirty[t, default: []].insert(id)
                    touched = true
                    result.added += count
                    continue
                }
                if old.isDeleted {
                    if restore { write(t, id, whole) }
                    if restore { result.added += count } else { result.deleted += count }
                } else {
                    let fields = old.imported(t, new)
                    if !fields.isEmpty { write(t, id, fields) }
                    if fields.keys.contains(where: { $0 != "todo" }) { result.changed += count } else { result.same += count }
                }
            }
        }
        return result
    }

    /// Moves an item to position [to] in the displayed order, counted without the item itself.
    public mutating func reorder<E: Entity>(_ t: DataTable, _ shown: [E], from: Int, to: Int) {
        var order = shown
        let item = order.remove(at: from)
        order.insert(item, at: to)
        let previous = to > 0 ? order[to - 1].position : nil
        let next = to + 1 < order.count ? order[to + 1].position : nil
        if let previous, let next, next - previous < 1e-6 {
            for (i, x) in order.enumerated() { write(t, x.id, ["position": .double(Double(i))]) }
            return
        }
        let p = previous.map { a in next.map { (a + $0) / 2 } ?? a + 1 } ?? (next ?? 0) - 1
        write(t, item.id, ["position": .double(p)])
    }
}
