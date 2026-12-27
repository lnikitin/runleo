import Foundation

public protocol Entity: Identifiable, Hashable, Sendable {
    var row: Row { get }
    init(row: Row)
}

extension Entity {
    public var id: String { row["id"]?.string ?? "" }
    public var position: Double { row["position"]?.double ?? 0 }
    public var created: Date { Date(milliseconds: row["created_at"]?.int ?? 0) }
    func text(_ key: String) -> String { row[key]?.string ?? "" }
    func flag(_ key: String) -> Bool { row[key]?.bool == true }
    static func byPosition(_ a: Self, _ b: Self) -> Bool { a.position != b.position ? a.position < b.position : a.id < b.id }
}

public struct ListGroup: Entity {
    public let row: Row
    public init(row: Row) { self.row = row }
    public var name: String { text("name") }
}

public enum TaskSort: String, CaseIterable, Sendable { case important, due, my_day, title, created }

public struct TaskList: Entity {
    public let row: Row
    public init(row: Row) { self.row = row }
    /// The apps show the default list under a translated name.
    public var name: String { text("name") }
    public var groupID: String? { row["group_id"]?.string }
    public var color: String? { row["color"]?.string }
    public var sort: TaskSort? { row["sort_by"]?.string.flatMap(TaskSort.init(rawValue:)) }
    public var showCompleted: Bool { row["show_completed"]?.bool != false }
    public var isDefault: Bool { flag("is_default") }
}

public struct TaskItem: Entity {
    public let row: Row
    public init(row: Row) { self.row = row }
    public var listID: String { text("list_id") }
    public var title: String { text("title") }
    public var note: String { text("note") }
    public var isDone: Bool { flag("is_completed") }
    public var completed: Date { Date(milliseconds: row["completed_at"]?.int ?? 0) }
    public var isImportant: Bool { flag("is_important") }
    public var myDay: Day? { row["my_day"]?.string.flatMap(Day.init(iso:)) }
    public var due: Day? { row["due_date"]?.string.flatMap(Day.init(iso:)) }
    public var reminder: Date? { row["reminder_at"]?.int.map(Date.init(milliseconds:)) }
    public var recurrence: Recurrence? { Recurrence(row["recurrence"]?.string) }
    /// The member of the shared list who should do it. They may have gone, see `Database.assignee`.
    public var assignedTo: String? { row["assigned_to"]?.string }
    public var completedBy: String? { row["completed_by"]?.string }
}

public struct Step: Entity {
    public let row: Row
    public init(row: Row) { self.row = row }
    public var taskID: String { text("task_id") }
    public var title: String { text("title") }
    public var isDone: Bool { flag("is_completed") }
}

/// What a screen shows: a built-in view or a list.
public enum ViewRef: Hashable, Sendable {
    /// assigned: tasks of shared lists that the user should do
    case myDay, important, planned, assigned, all, completed, list(String)

    /// Name of the view in the shared data.
    public var kind: String {
        switch self {
        case .myDay: "myday"
        case .important: "important"
        case .planned: "planned"
        case .assigned: "assigned"
        case .all: "all"
        case .completed: "completed"
        case .list: "list"
        }
    }

    public var listID: String? { if case .list(let id) = self { id } else { nil } }
}
