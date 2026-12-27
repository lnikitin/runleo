import Foundation

public struct Reminder: Equatable, Sendable {
    public let taskID: String, title: String, listID: String, date: Date
}

/// The colors of the members of a list, from 0 to 7. They follow from the ids, so that all devices show the same ones; up to
/// eight members have different ones.
public func tones(_ members: [String]) -> [Int] {
    var out: [Int] = [], found: [String: Int] = [:]
    for (i, m) in members.sorted().enumerated() {
        var tone = (Int(m.prefix(2), radix: 16) ?? 0) % 8
        while out[(i - i % 8)...].contains(tone) { tone = (tone + 1) % 8 }
        out.append(tone)
        found[m] = tone
    }
    return members.map { found[$0]! }
}

/// What a new task says about the member who should do it: “Buy paint @an” is “Buy paint” for Anna. The members that fit, in
/// their order, with the text without them; nil if nobody is meant.
public func mention(_ text: String, _ people: [Person]) -> (rest: String, found: [Person])? {
    guard let at = text.lastIndex(of: "@"), at == text.startIndex || text[text.index(before: at)].isWhitespace else { return nil }  // an address of a mail
    let wanted = text[text.index(after: at)...].lowercased()
    let found = people.filter { p in
        let name = p.name.lowercased()
        return wanted.isEmpty || name.hasPrefix(wanted) || name.contains(" " + wanted)
    }
    var rest = text[..<at]
    while rest.last?.isWhitespace == true { rest.removeLast() }
    return found.isEmpty ? nil : (String(rest), found)
}

extension Database {
    /// Unfinished tasks of a view in the order in which it shows them.
    public func open(in view: ViewRef, today: Day = .today) -> [TaskItem] {
        let open = tasks.filter { !$0.isDone }, due = chosen(.dueInMyDay)
        switch view {
        case .myDay: return open.filter { $0.isInMyDay(today, due: due) }
        case .important: return open.filter(\.isImportant)
        case .planned: return Self.sorted(open.filter { $0.due != nil }) { $0.due!.number - $1.due!.number }
        case .assigned: return open.filter(isMine)
        case .all:
            let order = Dictionary(uniqueKeysWithValues: lists.enumerated().map { ($1.id, $0) })
            return Self.sorted(open) { (order[$0.listID] ?? 0) - (order[$1.listID] ?? 0) }
        case .completed: return []
        case .list(let id): return Self.sorted(open.filter { $0.listID == id }, by: list(id)?.sort)
        }
    }

    /// Finished tasks of a view, the latest first.
    public func done(in view: ViewRef, today: Day = .today) -> [TaskItem] {
        let due = chosen(.dueInMyDay)
        let done = tasks.filter { t in
            guard t.isDone else { return false }
            return switch view {
            case .myDay: t.isInMyDay(today, due: due)
            case .important, .planned, .assigned: false
            case .all, .completed: true
            case .list(let id): t.listID == id
            }
        }
        return done.sorted { $0.completed != $1.completed ? $0.completed > $1.completed : $0.id < $1.id }
    }

    /// Who should do a task of a shared list. Nil also if they have gone.
    public func assignee(_ t: TaskItem) -> Person? { t.assignedTo.flatMap { knownMember(t, $0) } }
    public func completer(_ t: TaskItem) -> Person? { t.isDone ? t.completedBy.flatMap { knownMember(t, $0) } : nil }

    private func knownMember(_ t: TaskItem, _ member: String) -> Person? {
        sharedList(t.listID).flatMap { people($0).first { $0.id == member } }
    }

    /// Whether the user should do it
    public func isMine(_ t: TaskItem) -> Bool { t.assignedTo != nil && sharedList(t.listID).map(member) == t.assignedTo }

    /// [tasks] come in their own order, which decides between equals.
    private static func sorted(_ tasks: [TaskItem], _ compare: (TaskItem, TaskItem) -> Int) -> [TaskItem] {
        tasks.enumerated().sorted { a, b in
            let c = compare(a.element, b.element)
            return c != 0 ? c < 0 : a.offset < b.offset
        }.map(\.element)
    }

    static func sorted(_ tasks: [TaskItem], by order: TaskSort?) -> [TaskItem] {
        func last<T: Comparable>(_ a: T?, _ b: T?) -> Int {
            switch (a, b) {
            case (nil, nil): 0
            case (nil, _): 1
            case (_, nil): -1
            case (let a?, let b?): a == b ? 0 : a < b ? -1 : 1
            }
        }
        return sorted(tasks) { a, b in
            switch order {
            case .important: (b.isImportant ? 1 : 0) - (a.isImportant ? 1 : 0)
            case .due: last(a.due, b.due)
            case .my_day: last(b.myDay, a.myDay)
            case .title: last(a.title.lowercased(), b.title.lowercased())
            case .created: last(b.created, a.created)
            case nil: 0
            }
        }
    }

    public struct Suggestions: Sendable {
        public var due: [TaskItem] = [], earlier: [TaskItem] = [], recent: [TaskItem] = []
        public var isEmpty: Bool { due.isEmpty && earlier.isEmpty && recent.isEmpty }
    }

    /// Tasks that may be worth adding to My Day.
    public func suggestions(today: Day = .today) -> Suggestions {
        var s = Suggestions()
        let byItself = chosen(.dueInMyDay)
        for t in tasks where !t.isDone && !t.isInMyDay(today, due: byItself) {
            if let due = t.due, due <= today { s.due.append(t) } else if t.myDay != nil { s.earlier.append(t) } else { s.recent.append(t) }
        }
        s.earlier = Array(s.earlier.sorted { $0.myDay! > $1.myDay! }.prefix(10))
        s.recent = Array(s.recent.sorted { $0.created > $1.created }.prefix(10))
        return s
    }

    public struct Found: Sendable {
        public var tasks: [TaskItem] = []
        /// Tasks where only a step or the note matches, with the matching text.
        public var inside: [(task: TaskItem, text: String)] = []
    }

    public func search(_ query: String) -> Found {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = Found()
        guard !needle.isEmpty else { return out }
        let steps = stepsByTask
        for t in tasks.sorted(by: { !$0.isDone && $1.isDone }) {
            if t.title.lowercased().contains(needle) {
                out.tasks.append(t)
            } else if let text = ((steps[t.id] ?? []).map(\.title) + plainNote(t.note).components(separatedBy: .newlines) + t.categories)
                .first(where: { $0.lowercased().contains(needle) }) {
                out.inside.append((t, text.trimmingCharacters(in: .whitespaces)))
            }
        }
        return out
    }

    /// The nearest reminders. iOS keeps at most 64 of them for an app.
    public func reminders(after now: Date = Date(), limit: Int = 60) -> [Reminder] {
        tasks.compactMap { t in
            guard !t.isDone, let at = t.reminder, at > now else { return nil }
            return Reminder(taskID: t.id, title: t.title, listID: t.listID, date: at)
        }.sorted { $0.date != $1.date ? $0.date < $1.date : $0.taskID < $1.taskID }.prefix(limit).map { $0 }
    }
}
