import Foundation

public enum DataTable: String, CaseIterable, Sendable { case groups, lists, tasks, steps, views }

/// Local copy of the data with the rules for editing and merging. The apps always work with it; the server is only
/// needed for syncing. The rules are the same as in client/lib/store.dart: change both together.
public struct Database: Sendable {
    public private(set) var rows: [DataTable: [String: Row]] = [:]
    public private(set) var dirty: [DataTable: Set<String>] = [:]
    public private(set) var revision: Int64 = 0
    public private(set) var server = ""
    public private(set) var username = ""
    /// Changes with every sign-in, so that a late answer to a previous user is not mixed in.
    public private(set) var session = ""
    /// Settings of this device only.
    public private(set) var settings: Row = [:]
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
        for t in DataTable.allCases {
            for case .object(let r) in tables[t.rawValue]?.array ?? [] {
                if let id = r["id"]?.string { rows[t, default: [:]][id] = r }
            }
            dirty[t] = Set((marks[t.rawValue]?.array ?? []).compactMap(\.string))
        }
        revision = o["rev"]?.int ?? 0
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
            "rows": .object(tables), "dirty": .object(marks), "rev": .int(revision), "server": .string(server),
            "username": .string(username), "session": .string(session), "settings": .object(settings),
        ]).data()
    }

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
        revision = 0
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

    public func outgoing() -> [DataTable: [Row]] {
        dirty.reduce(into: [:]) { out, e in out[e.key] = e.value.compactMap { rows[e.key]?[$0] } }
    }

    /// Takes in the server's answer to [sent].
    public mutating func merge(_ changes: Row, revision: Int64, reset: Bool, sent: [DataTable: [Row]]) {
        touched = true
        for t in DataTable.allCases {
            for s in sent[t] ?? [] {
                guard let id = s["id"]?.string else { continue }
                // Edited again while the request was on its way: it stays marked.
                if rows[t]?[id]?["updated_at"] == s["updated_at"] { dirty[t]?.remove(id) }
            }
            for case .object(let row) in changes[t.rawValue]?.array ?? [] {
                guard let id = row["id"]?.string else { continue }
                if dirty[t]?.contains(id) == true, let mine = rows[t]?[id]?["updated_at"]?.int,
                   mine > row["updated_at"]?.int ?? 0 { continue }
                dirty[t]?.remove(id)
                if row["deleted"]?.bool == true { rows[t]?[id] = nil } else { rows[t, default: [:]][id] = row }
            }
        }
        self.revision = revision
        // The server was restored from an old backup: send it everything this device has.
        if reset { for t in DataTable.allCases { dirty[t, default: []].formUnion((rows[t] ?? [:]).keys) } }
    }

    // MARK: Reading

    private func live(_ t: DataTable, _ id: String) -> Row? { rows[t]?[id].flatMap { $0["deleted"]?.bool == true ? nil : $0 } }
    private func all<E: Entity>(_ t: DataTable) -> [E] {
        (rows[t] ?? [:]).values.filter { $0["deleted"]?.bool != true }.map(E.init(row:)).sorted(by: E.byPosition)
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

    private mutating func write(_ t: DataTable, _ id: String, _ fields: Row, now: Date = Date()) {
        var row = rows[t]?[id] ?? [:]
        let before = row["updated_at"]?.int ?? 0
        row.merge(fields) { $1 }
        row["id"] = .string(id)
        // A new edit is always later than the previous one, even if the device clock is behind.
        row["updated_at"] = .int(max(now.milliseconds, before + 1))
        rows[t, default: [:]][id] = row
        dirty[t, default: []].insert(id)
        touched = true
    }

    private mutating func add(_ t: DataTable, _ fields: Row) -> String {
        let id = Identifiers.random()
        write(t, id, ["created_at": .int(Date().milliseconds), "deleted": false].merging(fields) { $1 })
        return id
    }

    public mutating func edit(_ t: DataTable, _ id: String, _ fields: Row) {
        guard let old = live(t, id), fields.contains(where: { old[$0.key] != $0.value }) else { return }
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

    public mutating func setDone(_ id: String, _ done: Bool, now: Date = Date()) {
        guard let t = task(id), t.isDone != done else { return }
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
        for s in steps(of: id) {
            write(.steps, Identifiers.named("\(nextID)/\(s.id)"), s.row.merging(["task_id": .string(nextID), "is_completed": false]) { $1 })
        }
    }

    public mutating func delete(_ t: DataTable, _ id: String) { edit(t, id, ["deleted": true]) }

    public mutating func restore(_ task: TaskItem) { write(.tasks, task.id, task.row.merging(["deleted": false]) { $1 }) }

    public mutating func deleteList(_ id: String) {
        for t in tasks where t.listID == id { write(.tasks, t.id, ["deleted": true]) }
        delete(.lists, id)
    }

    /// The lists of the group stay.
    public mutating func deleteGroup(_ id: String) {
        for l in lists where l.groupID == id { write(.lists, l.id, ["group_id": nil]) }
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
