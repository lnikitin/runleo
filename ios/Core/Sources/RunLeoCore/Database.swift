import Foundation

public enum DataTable: String, CaseIterable, Sendable { case groups, lists, tasks, steps, views }

/// An answer of the server, see server/app/sync.py.
struct Reply {
    var cursor: String, more = false, reset = false, changes: Row = [:]
    /// Ids of the rows that the server has not accepted.
    var rejected: Set<String> = []
    var now: Int64 = 0, digest: String?
}

/// Local copy of the data with the rules for editing and merging. The apps always work with it; the server is only
/// needed for syncing. The Android app has the same rules in Kotlin: change them together, tests/rules.json checks that
/// they agree.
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
    private var refused: [String: Int64] = [:]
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
    public var pending: Int { dirty.values.reduce(0) { $0 + $1.count } }

    // MARK: File

    public init(data: Data) throws {
        guard let o = try JSONValue.parse(data).object, let tables = o["rows"]?.object, let marks = o["dirty"]?.object else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let oldest = Date().milliseconds - Self.keepDeleted
        for t in DataTable.allCases {
            dirty[t] = Set((marks[t.rawValue]?.array ?? []).compactMap(\.string))
            for case .object(let r) in tables[t.rawValue]?.array ?? [] {
                guard let id = r["id"]?.string, !r.isDeleted || r.updated > oldest || dirty[t]!.contains(id) else { continue }
                rows[t, default: [:]][id] = r
            }
        }
        cursor = o["cursor"]?.string ?? ""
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
            "rows": .object(tables), "dirty": .object(marks), "cursor": .string(cursor), "clock": .int(clock), "server": .string(server),
            "username": .string(username), "session": .string(session), "settings": .object(settings),
        ]).data()
    }

    private static let keepDeleted: Int64 = 60 * 24 * 3_600_000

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

    /// Rows to send, at most [limit]. A list is deleted after its tasks: otherwise the server would think they are to be
    /// kept.
    func outgoing(limit: Int = 300, size: Int = 1_000_000) -> [DataTable: [Row]] {
        var out: [DataTable: [Row]] = [:], last: [Row] = [], count = 0, room = size
        func take(_ t: DataTable, _ r: Row) {
            guard count < limit, room > 0 else { return }
            out[t, default: []].append(r)
            count += 1
            room -= 300 + (r["note"]?.string?.utf8.count ?? 0) * (r["base"] == nil ? 1 : 3)
        }
        for t in DataTable.allCases {
            for id in dirty[t] ?? [] {
                guard let r = rows[t]?[id], refused[id] != r.updated else { continue }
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
        if reply.reset {
            compareAll()
            for (id, r) in rows[.tasks] ?? [:] {
                rows[.tasks]![id]!["base"] = .object((r["base"]?.object ?? [:]).merging(["lost": true]) { $1 })
            }
        }
        for t in DataTable.allCases {
            let asked = Dictionary((sent[t] ?? []).map { ($0["id"]?.string ?? "", $0) }) { $1 }
            var answered: Set<String> = []
            for case .object(let remote) in reply.changes[t.rawValue]?.array ?? [] {
                guard let id = remote["id"]?.string else { continue }
                answered.insert(id)
                refused[id] = nil
                let before = asked[id]
                if let local = rows[t]?[id], dirty[t]?.contains(id) == true, before?.updated != local.updated,
                   // Edited again while the request was on its way, or not sent yet.
                   var merged = Row.merge(local: local, remote: remote) {
                    if let base = merged["base"]?.object {
                        let latest: Row = ["server": remote["note"] ?? "", "at": .int(remote.stamp("note"))]
                        if let before, before["base"] != nil {
                            // The note that has just been accepted is what the next edit started from.
                            merged["base"] = .object(["note": before["note"] ?? ""].merging(latest) { $1 })
                        } else if base["note"] != nil, base["lost"] == nil {
                            merged["base"] = .object(base.merging(latest) { $1 })
                        }
                    }
                    rows[t]![id] = merged
                } else {
                    dirty[t]?.remove(id)
                    rows[t, default: [:]][id] = remote
                }
            }
            for (id, r) in asked where reply.rejected.contains(id) || !answered.contains(id) { refused[id] = r.updated }
        }
        cursor = reply.cursor
    }

    /// Sets the clock by the server.
    mutating func setClock(server: Int64) {
        // A second of difference is the road, not the clock.
        let difference = server - time(), ahead = abs(difference) <= 1000 ? 0 : difference
        guard ahead / 1000 != clock / 1000 else { return }
        clock = ahead
        touched = true
    }

    /// Checksum of all rows, the same as on the server when both have the same data.
    func digest() -> String {
        var sum: UInt64 = 0
        for (t, table) in rows { for r in table.values where !r.isDeleted { sum &+= r.digest(t) } }
        let s = String(sum, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    /// Compares every row with the server anew.
    mutating func startOver() {
        compareAll()
        cursor = ""
        touched = true
    }

    private mutating func compareAll() { for t in DataTable.allCases { dirty[t, default: []].formUnion((rows[t] ?? [:]).keys) } }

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

    /// - Parameter more: what is stored in the row beside its fields
    private mutating func write(_ t: DataTable, _ id: String, _ fields: Row, more: Row = [:]) {
        let old = rows[t]?[id] ?? [:]
        // A new edit is always later than the previous one, even if the device clock is behind.
        var row = old.edited(fields, at: max(time() + clock, old.updated + 1)).merging(more) { $1 }
        row["id"] = .string(id)
        rows[t, default: [:]][id] = row
        dirty[t, default: []].insert(id)
        touched = true
    }

    @discardableResult
    mutating func add(_ t: DataTable, id: String = Identifiers.random(), _ fields: Row) -> String {
        write(t, id, ["created_at": .int(time()), "deleted": false].merging(fields) { $1 },
              // The first answer of the server may get lost, and then it has to be known that the task began without a note.
              more: t == .tasks ? ["base": .object(["note": ""])] : [:])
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

    /// [from] is the text that the user started from. The server uses it to join edits made on two devices at once.
    public mutating func setNote(_ id: String, _ text: String, from: String) {
        guard let old = task(id), old.note != text else { return }
        var base: Row = ["note": .string(from), "at": .int(old.row.stamp("note"))]
        if old.note != from { base["server"] = .string(old.note) }
        write(.tasks, id, ["note": .string(text)], more: old.row["base"] == nil ? ["base": .object(base)] : [:])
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
        ]) { $1 }, more: ["base": .object(["own": true])])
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
