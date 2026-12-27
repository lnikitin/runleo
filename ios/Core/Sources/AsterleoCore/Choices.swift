import Foundation

/// What the user has chosen in the settings. It is a row of the account, so that all devices do the same.
public enum Choice: String, CaseIterable, Sendable {
    /// New tasks go to the end of the list.
    case newBelow = "new_below"
    /// A task that becomes important goes to the top.
    case importantFirst = "important_first"
    case askBeforeDeleting = "ask_before_deleting"
    /// My Day has the tasks that are due today without being asked.
    case dueInMyDay = "due_in_my_day"
    case hideEmpty = "hide_empty"

    /// What holds until the user chooses, the same as in Microsoft To Do
    var normal: Bool { self == .importantFirst || self == .askBeforeDeleting }
}

private let habits = "settings"

extension Database {
    private func about(_ kind: String) -> Row? { main.live(.views, viewID(kind)) }
    private mutating func setAbout(_ kind: String, _ field: String, _ on: Bool) {
        write(nil, .views, viewID(kind), ["kind": .string(kind), field: .bool(on), "deleted": false])
    }

    public func chosen(_ what: Choice) -> Bool { about(habits)?[what.rawValue]?.bool ?? what.normal }
    public mutating func choose(_ what: Choice, _ on: Bool) { if chosen(what) != on { setAbout(habits, what.rawValue, on) } }

    /// Whether the user has taken this built-in view out of the menu
    public func hides(_ view: ViewRef) -> Bool { about(view.kind)?["hidden"]?.bool == true }
    public mutating func hide(_ view: ViewRef, _ on: Bool) { if hides(view) != on { setAbout(view.kind, "hidden", on) } }

    /// Whether the menu has this built-in view
    public func shows(_ view: ViewRef, today: Day = .today) -> Bool {
        view == .myDay || !hides(view) && (!chosen(.hideEmpty) || !(view == .completed ? done(in: view, today: today) : open(in: view, today: today)).isEmpty)
    }

    // MARK: Important, My Day

    public func isInMyDay(_ t: TaskItem, today: Day = .today) -> Bool { t.isInMyDay(today, due: chosen(.dueInMyDay)) }

    public mutating func setMyDay(_ id: String, _ on: Bool, today: Day = .today) {
        // A task that is there by itself can be sent away for this day.
        let away: String? = chosen(.dueInMyDay) && task(id)?.due == today ? "-" + today.iso : nil
        let day: String? = on ? today.iso : away
        edit(.tasks, id, ["my_day": .init(day)])
    }

    public mutating func setImportant(_ id: String, _ on: Bool) {
        guard let t = task(id), t.isImportant != on else { return }
        edit(.tasks, id, on && !t.isDone && chosen(.importantFirst) ? ["is_important": true, "position": top(tasks)] : ["is_important": .bool(on)])
    }

    // MARK: Categories

    /// All categories that tasks have, by name
    public var categories: [String] { Set(tasks.flatMap(\.categories)).sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) } }

    public mutating func setCategories(_ id: String, _ categories: [String]) {
        var new: [String] = []
        for c in categories.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !c.isEmpty && !new.contains(c) { new.append(c) }
        if let t = task(id), new != t.categories { edit(.tasks, id, ["categories": .array(new.map { .string($0) })]) }
    }
}

extension TaskItem {
    func isInMyDay(_ today: Day, due byItself: Bool) -> Bool { myDay == today || byItself && due == today && row["my_day"]?.string != "-" + today.iso }
    public var categories: [String] { (row["categories"]?.array ?? []).compactMap(\.string) }
}

/// The color of a category, from 0 to 7, the same on all devices
public func categoryTone(_ name: String) -> Int { (Int(Identifiers.named("category/\(name)").prefix(2), radix: 16) ?? 0) % 8 }
