import Foundation

/// Local copy of the data with the rules for editing and merging. The apps always work with it; the server is only
/// needed for syncing. server/tools/asterleo.py and the Android app have the same rules: change them together,
/// tests/rules.json checks that they agree.
public struct Database: Sendable {
    /// The rows of the account
    var main = RowStore(DataTable.ofAccount) { didSet { touched = true } }
    /// Shared lists by their ids, see SharedLists.swift
    public internal(set) var shared: [String: SharedList] = [:] { didSet { touched = true } }
    /// Edits of rows that have moved into a shared list on another device in the meantime. They follow the row.
    var moving: [RowID: Row] = [:] { didSet { touched = true } }
    /// Files that are not on the server yet, see Files.swift
    public internal(set) var uploads: [Upload] = [] { didSet { touched = true } }
    /// Room for files on the server, as far as it is known
    public internal(set) var room: Room? { didSet { touched = true } }
    /// How far the clock of the server is ahead of this device, in milliseconds.
    public private(set) var clock: Int64 = 0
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
    /// Edits that the server does not have yet
    public var pending: Int { shared.values.reduce(main.pending) { $0 + $1.store.pending } + uploads.count { $0.state == .waiting && $0.problem == nil } }
    /// It changes when something has come from the server.
    public var version: [String] { [main.cursor] + sharedIDs.map { shared[$0]!.store.cursor } }

    // MARK: File

    public init(data: Data) throws {
        guard let o = try JSONValue.parse(data).object, let main = RowStore(o, DataTable.ofAccount, current: o["format"]?.int == Self.format) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.main = main
        shared = (o["shared"]?.object ?? [:]).compactMapValues { $0.object.flatMap(SharedList.init) }
        for x in (o["moving"]?.array ?? []).compactMap(\.array) where x.count == 2 {
            if let t = x[0].string.flatMap(DataTable.init(rawValue:)), let r = x[1].object { moving[RowID(table: t, id: r.id)] = r }
        }
        clock = o["clock"]?.int ?? 0
        server = o["server"]?.string ?? ""
        username = o["username"]?.string ?? ""
        session = o["session"]?.string ?? ""
        settings = o["settings"]?.object ?? [:]
        uploads = (o["uploads"]?.array ?? []).compactMap { $0.object.flatMap(Upload.init) }
        room = o["room"]?.object.map(Room.init)
        touched = false
    }

    public func data() throws -> Data {
        try JSONValue.object(main.encoded.adding([
            "shared": .object(shared.mapValues { .object($0.encoded) }), "moving": .array(moving.map { .array([.string($0.table.rawValue), .object($1)]) }),
            "format": .int(Self.format), "clock": .int(clock), "server": .string(server),
            "username": .string(username), "session": .string(session), "settings": .object(settings),
            "uploads": .array(uploads.map { .object($0.row) }), "room": room.map { .object($0.row) } ?? .null,
        ])).data()
    }

    /// The latest time that a server may name, the year 2100: the stamps stay numbers that every app can count with.
    private static let latestStamp: Int64 = 4_102_444_800_000
    private static let format: Int64 = 3

    // MARK: Account

    public mutating func signedIn(server: String, username: String) {
        if hasAccount, server != self.server || username != self.username { signOut() }
        self.server = server
        self.username = username
        session = Identifiers.random()
        touched = true
    }

    /// The account is at another address from now on. What the old server still answers does not count.
    mutating func move(to server: String) {
        self.server = server
        if hasAccount { session = Identifiers.random() }
        touched = true
    }

    /// Forgets the user but keeps the server address and the settings of the device.
    public mutating func signOut() {
        main = RowStore(DataTable.ofAccount)
        shared = [:]
        moving = [:]
        uploads = []
        room = nil
        username = ""
        session = ""
    }

    public mutating func set(_ key: String, _ value: JSONValue?) {
        guard settings[key] != value else { return }
        settings[key] = value
        touched = true
    }

    // MARK: Sync. A nil place is the account.

    /// Whether there is something to send or to read.
    func isWaiting(_ place: String? = nil) -> Bool { store(place)?.isWaiting { isHeld(place, $0, $1) } == true }
    func outgoing(_ place: String? = nil) -> Changes { store(place)?.outgoing { isHeld(place, $0, $1) } ?? [:] }

    /// Takes in the answer of the server to [sent].
    mutating func merge(_ place: String? = nil, _ reply: Reply, sent: Changes, keys: Keys) {
        let late = place == nil ? late(reply) : [:]
        change(place) { $0.merge(reply, sent: sent, keys: keys) }
        if place == nil { set("ends", reply.ends.isEmpty ? nil : .string(reply.ends)) }
        followMoves(late)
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
        joinLate()
        let home = defaultList?.id ?? Identifiers.named("default list")
        if defaultList == nil {
            write(nil, .lists, home, ["name": "Tasks", "is_default": true, "deleted": false, "position": 0, "show_completed": true, "created_at": 0])
        }
        for t in main.allLive(.tasks) {
            let old = main.row(.lists, t["list_id"]?.string ?? "")
            // Or the list is shared, and the task follows it as soon as it is here.
            if let old, !old.isDeleted || main.live(.spaces, old["moved"]?.string ?? "") != nil { continue }
            // The list was deleted on one device while another one added or edited a task in it.
            main.put(.tasks, t.with("list_id", .string(home), at: max(t.stamp("list_id"), old?.updated ?? 0) + 1))
        }
    }

    // MARK: Reading

    private func all<E: Entity>(_ t: DataTable) -> [E] { (main.allLive(t) + sharedRows(t)).map(E.init(row:)).sorted(by: E.byPosition) }

    public var groups: [ListGroup] { all(.groups) }
    public var lists: [TaskList] { all(.lists) }
    public var tasks: [TaskItem] { all(.tasks) }
    public var stepsByTask: [String: [Step]] { Dictionary(grouping: all(.steps), by: \Step.taskID) }
    public func steps(of task: String) -> [Step] { (all(.steps) as [Step]).filter { $0.taskID == task } }
    public func task(_ id: String) -> TaskItem? { seen(.tasks, id).map(TaskItem.init(row:)) }
    public func list(_ id: String) -> TaskList? { seen(.lists, id).map(TaskList.init(row:)) }
    public func group(_ id: String) -> ListGroup? { seen(.groups, id).map(ListGroup.init(row:)) }
    public var defaultList: TaskList? { (main.allLive(.lists).map(TaskList.init(row:)).sorted(by: TaskList.byPosition)).first(where: \.isDefault) }

    /// Built-in views get the same id on every device.
    func viewID(_ kind: String) -> String { Identifiers.named("\(defaultList?.id ?? "null")/\(kind)") }

    /// Key of the theme, the same as in the other apps.
    public func theme(of view: ViewRef) -> String? {
        if let id = view.listID { return list(id)?.color }
        return main.live(.views, viewID(view.kind))?["color"]?.string
    }

    // MARK: Editing

    @discardableResult
    mutating func add(_ t: DataTable, id: String = Identifiers.random(), in place: String? = nil, _ fields: Row) -> String {
        write(place, t, id, ["created_at": .int(time()), "deleted": false].adding(fields))
        return id
    }

    /// A new task in the list [list], which may be a shared one
    @discardableResult
    mutating func putTask(_ id: String, in list: String, _ fields: Row) -> String {
        let place = sharedList(list)
        let (personal, common) = (["title": "", "note": "", "position": 0, "is_completed": false] as Row).adding(fields).split(place == nil ? [] : personalFields)
        add(.tasks, id: id, in: place, common.adding(["list_id": .string(list)]))
        if personal.values.contains(where: \.isSet) { write(nil, .own, id, personal.adding(["deleted": false])) }
        return id
    }

    @discardableResult
    mutating func putStep(_ id: String, in task: String, _ fields: Row) -> String { add(.steps, id: id, in: place(.tasks, task), fields.adding(["task_id": .string(task)])) }

    /// Fields that belong together are given together, even if some of them stay the same.
    public mutating func edit(_ t: DataTable, _ id: String, _ fields: Row) {
        guard let old = seen(t, id), fields.contains(where: { old[$0.key] ?? .null != $0.value }) else { return }
        apply(t, id, fields)
    }

    public mutating func setTheme(of view: ViewRef, _ key: String?) {
        if let id = view.listID { return edit(.lists, id, ["color": .init(key)]) }
        write(nil, .views, viewID(view.kind), ["kind": .string(view.kind), "color": .init(key), "deleted": false])
    }

    func top<E: Entity>(_ xs: [E]) -> JSONValue { .double(xs.reduce(1) { min($0, $1.position) } - 1) }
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
                                 reminder: Date? = nil, recurrence: Recurrence? = nil, assignee: String? = nil, today: Day = .today) -> String? {
        guard let list = list ?? defaultList?.id else { return nil }
        let due = due ?? (recurrence == nil ? nil : today)
        var row: Row = [
            "title": .string(title), "note": "", "is_completed": false,
            "is_important": .bool(important), "my_day": .init(myDay ? today.iso : nil), "due_date": .init(due?.iso),
            "reminder_at": reminder.map { .int($0.milliseconds) } ?? .null,
            "recurrence": .init(recurrence?.anchored(to: due!).encoded), "position": chosen(.newBelow) ? bottom(tasks) : top(tasks),
        ]
        if let place = sharedList(list) {
            let me = JSONValue.string(member(place))
            if let assignee { row["assigned_to"] = .string(assignee); row["assigned_by"] = me }
            row["created_by"] = me
        }
        return putTask(Identifiers.random(), in: list, row)
    }

    /// Only for a task in a shared list
    public mutating func assign(_ id: String, to member: String?) {
        edit(.tasks, id, ["assigned_to": .init(member), "assigned_by": .init(place(.tasks, id).map { self.member($0) })])
    }

    @discardableResult
    public mutating func addStep(_ title: String, to task: String) -> String {
        putStep(Identifiers.random(), in: task, ["title": .string(title), "is_completed": false, "position": bottom(steps(of: task))])
    }

    /// [from] is the text that the user started from. Another one may have come since then.
    public mutating func setNote(_ id: String, _ text: String, from: String) {
        guard let old = task(id)?.note else { return }
        let new = String(mergeText(base: from, ours: old, theirs: text).prefix(maxNote))
        if new != old { write(place(.tasks, id), .tasks, id, ["note": .string(new)]) }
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
        guard done, let rule = t.recurrence else { return finish(id, done, at: now.milliseconds) }
        let today = Day(now), due = t.due ?? today, next = rule.next(after: due, today: today)
        // Same id on every device: completing the task twice offline creates no duplicate.
        finish(id, done, at: now.milliseconds, next: Identifiers.named("\(id)/\(next.iso)"), [
            "is_completed": false, "completed_at": nil, "my_day": nil, "due_date": .string(next.iso),
            "reminder_at": t.reminder.map { .int($0.adding(days: next - due).milliseconds) } ?? .null,
            "recurrence": .string(rule.anchored(to: due).encoded), "created_at": .int(now.milliseconds),
        ])
    }

    /// Ticks a task off. If it repeats, the next one is [next] with these [fields].
    mutating func finish(_ id: String, _ done: Bool, at now: Int64, next: String? = nil, _ fields: Row = [:]) {
        let place = place(.tasks, id)
        guard let old = store(place)?.live(.tasks, id) else { return }
        var new: Row = ["is_completed": .bool(done), "completed_at": done ? .int(now) : .null]
        if next != nil { new["recurrence"] = .null }
        if let place { new["completed_by"] = done ? .string(member(place)) : .null }
        write(place, .tasks, id, new)
        guard let next else { return }
        if store(place)!.row(.tasks, next) == nil {
            // The reminder and the star of a shared task are a matter of each member, see [follow].
            write(place, .tasks, next, old.adding(place == nil ? fields : fields.split(personalFields).1.adding(["from": .string(id), "completed_by": nil])))
            // The note goes on from here: if another device has made the same task, the two notes have a common past.
            let new = store(place)!.row(.tasks, next)!
            put(place, .tasks, .pack(next, new.fields, new.stamps.merging(["note": old.stamp("note")]) { $1 }, was: old.was))
            for s in store(place)!.allLive(.steps) where s["task_id"]?.string == id {
                write(place, .steps, Identifiers.named("\(next)/\(s.id)"), s.adding(["task_id": .string(next), "is_completed": false]))
            }
        }
        if let place { follow(place) }
    }

    public mutating func delete(_ t: DataTable, _ id: String) { edit(t, id, ["deleted": true]) }

    public mutating func restore(_ task: TaskItem) {
        let place = sharedList(task.listID)
        write(place, .tasks, task.id, (place == nil ? task.row : task.row.split(personalFields).1).adding(["deleted": false]))
    }

    /// A list of the account. A shared one is left instead, see [Sharing].
    public mutating func deleteList(_ id: String) {
        if sharedList(id) != nil { return }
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
                let id = new.id, count = t == .tasks ? 1 : 0
                let whole = (["deleted": false, "todo": .string(new.importMarks(t))] as Row).adding(new)
                if place(t, id) != nil {
                    result.same += count  // it is in a shared list now, and what happens to it there is up to the members
                    continue
                }
                guard let old = main.row(t, id) else {
                    main.put(t, whole)
                    result.added += count
                    continue
                }
                if old.isDeleted {
                    if restore { write(nil, t, id, whole) }
                    if restore { result.added += count } else { result.deleted += count }
                } else {
                    let fields = old.imported(t, new)
                    if !fields.isEmpty { write(nil, t, id, fields) }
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
            for (i, x) in order.enumerated() { apply(t, x.id, ["position": .double(Double(i))]) }
            return
        }
        let p = previous.map { a in next.map { (a + $0) / 2 } ?? a + 1 } ?? (next ?? 0) - 1
        apply(t, item.id, ["position": .double(p)])
    }
}
