import AsterleoCore
import SwiftUI

enum AppTab: Hashable { case myDay, plans, lists, search }

/// What is open.
@MainActor @Observable
final class Router {
    var tab = AppTab.myDay
    var lists: [ViewRef] = []
    var task: OpenTask?
    var draft: Draft?
    var invitation: Invitation?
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
        let id = url.pathComponents.last ?? ""
        switch url.host() {
        case "myday": (tab, task) = (.myDay, nil)
        case "planned": (tab, task) = (.plans, nil)
        case "list": (tab, task, lists) = (.lists, nil, [.list(id)])
        case "task": show(task: id)
        case "share": (task, draft, invitation) = (nil, nil, Invitation(link: ListLink(in: url.absoluteString)))
        case "add":
            (tab, task) = (.myDay, nil)
            add()
        default: break
        }
    }
}
