import AsterleoCore
import SwiftUI

enum AppTab: Hashable { case myDay, plans, lists, search }

/// What is open.
@MainActor @Observable
final class Router {
    var tab = AppTab.myDay { didSet { if tab != oldValue { selection = nil } } }
    var lists: [ViewRef] = [] { didSet { if lists != oldValue { selection = nil } } }
    /// Ids of the chosen tasks, while the user chooses several
    var selection: Set<String>?
    var task: OpenTask?
    var draft: Draft?
    var invitation: Invitation?
    /// What the user wants to do with the chosen tasks, while the possibilities are shown
    var choice: SelectionSheet.What?
    /// Day chosen in Plans: a new task gets it as its due date.
    var plansDay = Day.today

    struct OpenTask: Identifiable, Hashable { let id: String }

    /// A new task takes its first settings from the screen the user is on.
    struct Draft: Identifiable {
        let id = UUID()
        var list: String?
        var myDay = false
        var important = false
        var due: Day?
    }

    /// What a list needs to let the user choose
    var chosen: Binding<Set<String>>? { selection == nil ? nil : Binding { self.selection ?? [] } set: { if self.selection != nil { self.selection = $0 } } }

    /// The list that is open
    var view: ViewRef? {
        switch tab {
        case .myDay: .myDay
        case .plans: .planned
        case .lists: lists.last
        case .search: nil
        }
    }

    /// The tasks on the screen, in their order
    func tasks(_ db: Database, today: Day) -> [TaskItem] {
        guard let view else { return [] }
        let showsDone = view == .completed || view != .planned && view.listID.flatMap(db.list)?.showCompleted != false && db.settings["done_open"]?.bool != false
        return db.open(in: view, today: today) + (showsDone ? db.done(in: view, today: today) : [])
    }

    /// In the order in which they are on the screen
    func chosenTasks(_ model: AppModel) -> [TaskItem] {
        guard let selection, !selection.isEmpty else { return [] }
        return tasks(model.db, today: model.today).filter { selection.contains($0.id) }
    }

    func add() {
        switch tab {
        case .myDay: draft = Draft(myDay: true)
        case .plans: draft = Draft(due: max(plansDay, .today))
        case .search: draft = Draft()
        case .lists: draft = Draft(list: lists.last?.listID, important: lists.last == .important)
        }
    }

    func show(task id: String) {
        draft = nil
        task = OpenTask(id: id)
    }

    /// asterleo://myday, planned, add, task/ID, list/ID, share/…
    func open(_ url: URL) {
        guard url.scheme == "asterleo" else { return }
        let path = url.pathComponents.filter { $0 != "/" }, id = path.last ?? ""
        switch url.host() {
        case "myday": (tab, task) = (.myDay, nil)
        case "planned": (tab, task) = (.plans, nil)
        case "list":
            (tab, task, lists) = (.lists, nil, [.list(path.first ?? "")])
            if path.count > 1 { show(task: id) }
        case "task": show(task: id)
        case "share": (task, draft, invitation) = (nil, nil, Invitation(link: ListLink(in: url.absoluteString)))
        case "add":
            (tab, task) = (.myDay, nil)
            add()
        default: break
        }
    }
}
