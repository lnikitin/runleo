import AsterleoCore
import SwiftUI
import UserNotifications

/// The same program is also the connector: Claude or ChatGPT starts it with --mcp and talks to it without a window.
@main
enum Main {
    @MainActor static func main() {
        guard CommandLine.arguments.contains("--mcp") else { return AsterleoMac.main() }
        let syncer = Syncer(storage: Shared.storage, tokens: Shared.tokens, makesKeys: false, server: Shared.server, service: Shared.service)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        Connector(storage: Shared.storage, folder: Shared.directory, version: version).serve(
            syncer, input: { readLine() }, output: { FileHandle.standardOutput.write($0) },
            changed: { DistributedNotificationCenter.default().postNotificationName(AppModel.changed, object: nil, userInfo: nil, deliverImmediately: true) })
    }
}

struct AsterleoMac: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Asterleo", id: "main") {
            MacRoot()
                .tint(.brand)
                .environment(delegate.model)
                .environment(delegate.router)
                .onOpenURL { delegate.router.open($0) }
                .onAppear { DispatchQueue.main.async { AppDelegate.ready() } }
                .frame(minWidth: 620, minHeight: 440)
                #if DEBUG
                .task { await delegate.model.signInForTests() }
                #endif
        }
        .defaultSize(width: 1080, height: 720)
        .commands { MacCommands(model: delegate.model, router: delegate.router) }
        Settings { MacSettings().tint(.brand).environment(delegate.model).environment(delegate.router) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    let router = Router()

    /// Milliseconds since the start of the process, for the measurements in the build
    private static var age: Int {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let start = info.kp_proc.p_starttime
        return Int(Date().timeIntervalSince1970 * 1000) - (Int(start.tv_sec) * 1000 + Int(start.tv_usec) / 1000)
    }

    static func ready() {
        if ProcessInfo.processInfo.environment["ASTERLEO_MEASURE"] != nil { NSLog("Asterleo: window after \(age) ms") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Reminders.registerActions()
        #if DEBUG
        if ProcessInfo.processInfo.environment["ASTERLEO_TEST_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        #endif
        model.becameActive()
    }

    /// Without a window the app goes on syncing, so that reminders from other devices arrive.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The last changes leave before the app does, if there is a connection.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.signedIn, model.syncError == nil, model.db.pending > 0 else { return .terminateNow }
        Task {
            let last = Task { await model.sync() }
            let limit = Task {
                try? await Task.sleep(for: .seconds(3))
                sender.reply(toApplicationShouldTerminate: true)
            }
            await last.value
            if !limit.isCancelled {
                limit.cancel()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        // The link also opens the window if it is closed.
        if let link = News.link(response.notification.request.content) { NSWorkspace.shared.open(link) }
        guard let id = response.notification.request.content.userInfo["task"] as? String else { return }
        let action = response.actionIdentifier
        await MainActor.run {
            if action == UNNotificationDefaultActionIdentifier {
                if let url = URL(string: "asterleo://task/\(id)") { NSWorkspace.shared.open(url) }
            } else {
                model.edit { Reminders.perform(action, on: id, in: &$0) }
            }
        }
        await model.sync()
    }
}

/// What is open.
@MainActor @Observable
final class Router {
    enum Sheet: Identifiable {
        case importing, share(String), join(Invitation)
        var id: String {
            switch self {
            case .importing: "importing"
            case .share(let list): list
            case .join(let invitation): invitation.id.uuidString
            }
        }
    }

    var view: ViewRef = .myDay {
        didSet {
            guard view != oldValue else { return }
            query = ""
            task = nil
        }
    }
    /// Ids of the chosen tasks: with ⌘ and ⇧ there may be several
    var chosen: Set<String> = []
    /// The only chosen task: its details are on the right side.
    var task: String? { get { chosen.count == 1 ? chosen.first : nil } set { chosen = newValue.map { [$0] } ?? [] } }
    var query = ""
    var sheet: Sheet?
    var naming: ListNaming.What?
    /// Grows when the field for a new task or the search should get the keyboard.
    var adding = 0
    var searching = false

    func show(task id: String) { task = id }

    /// asterleo://myday, planned, add, task/ID, list/ID, share/…
    func open(_ url: URL) {
        guard url.scheme == "asterleo" else { return }
        let path = url.pathComponents.filter { $0 != "/" }, id = path.last ?? ""
        switch url.host() {
        case "myday": view = .myDay
        case "planned": view = .planned
        case "list":
            view = .list(path.first ?? "")
            if path.count > 1 { show(task: id) }
        case "task": show(task: id)
        case "share": sheet = .join(Invitation(link: ListLink(in: url.absoluteString)))
        case "add":
            view = .myDay
            adding += 1
        default: break
        }
    }
}

struct MacRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        switch model.stage {
        case .signIn: SignInScreen().onAppear { router.view = .myDay }
        case .saveCode(let keys): panel { CodeScreen(keys: keys, first: true) }
        case .enterCode: panel { EnterCodeScreen() }
        case .firstSync: FirstSync().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready: MainWindow()
        }
    }

    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            Backdrop(theme: ListTheme.byID["philippines"]!)
            content().frame(width: 480).frame(maxHeight: 660).background(.background).clipShape(.rect(cornerRadius: 24)).padding(20)
        }
    }
}

/// Everything in the menu bar works with the keyboard.
struct MacCommands: Commands {
    let model: AppModel
    let router: Router
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let ready = if case .ready = model.stage { true } else { false }
        // In the order of the list
        let tasks = model.db.tasks.filter { router.chosen.contains($0.id) }
        CommandGroup(replacing: .newItem) {
            Group {
                Button(tr("Add a task"), systemImage: "plus") { show { router.adding += 1 } }.keyboardShortcut("n")
                Button(tr("Create list"), systemImage: "list.bullet") { show { router.naming = .newList(group: nil) } }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button(tr("Create group"), systemImage: "folder.badge.plus") { show { router.naming = .newGroup } }
                Divider()
                if let list = router.view.listID.flatMap(model.db.list), !list.isDefault {
                    ShareListButton(list: list.id) { show { router.sheet = .share(list.id) } }.environment(model)
                } else {
                    Button(tr("Share list"), systemImage: "person.crop.circle.badge.plus") {}.disabled(true)
                }
                Divider()
                Button(tr("Import from Microsoft To Do"), systemImage: "square.and.arrow.down") { show { router.sheet = .importing } }
            }
            .disabled(!ready)
        }
        CommandGroup(after: .textEditing) {
            Button(tr("Search"), systemImage: "magnifyingglass") { show { router.searching = true } }.keyboardShortcut("f").disabled(!ready)
        }
        CommandGroup(before: .sidebar) {
            Group {
                ForEach(Array(Sidebar.views(model.db).enumerated()), id: \.element.view) { i, item in
                    Button(item.view.title(model.db), systemImage: item.icon) { show { router.view = item.view } }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                }
                Divider()
                Button(tr("Sync now"), systemImage: "arrow.triangle.2.circlepath") { Task { await model.sync() } }.keyboardShortcut("r")
            }
            .disabled(!ready)
            Divider()
        }
        CommandMenu(tr("Task")) {
            if !tasks.isEmpty {
                let inMyDay = tasks.allSatisfy { model.db.isInMyDay($0, today: model.today) }, done = tasks.allSatisfy(\.isDone), important = tasks.allSatisfy(\.isImportant)
                Button(done ? tr("Mark as not completed") : tr("Mark as completed"), systemImage: "checkmark.circle") { edit(tasks) { $0.setDone($1.id, !done) } }
                    .keyboardShortcut(.return)
                Button(important ? tr("Remove importance") : tr("Mark as important"), systemImage: "star") { edit(tasks.reversed()) { $0.setImportant($1.id, !important) } }
                    .keyboardShortcut("i")
                Button(inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), systemImage: "sun.max") { edit(tasks) { $0.setMyDay($1.id, !inMyDay, today: model.today) } }.keyboardShortcut("t")
                Divider()
                Menu(tr("Due date"), systemImage: "calendar") {
                    Button(tr("Today")) { edit(tasks) { $0.setDue($1.id, model.today) } }
                    Button(tr("Tomorrow")) { edit(tasks) { $0.setDue($1.id, model.today + 1) } }
                    Button(tr("Next week")) { edit(tasks) { $0.setDue($1.id, model.today.nextMonday) } }
                    if tasks.contains(where: { $0.due != nil }) { Button(tr("Remove due date")) { edit(tasks) { $0.setDue($1.id, nil) } } }
                }
                Menu(tr("Move to…"), systemImage: "folder") {
                    MoveItems(tasks: tasks).environment(model)
                }
                Menu(tr("Categories"), systemImage: "tag") { CategoryChoices(tasks: tasks).environment(model) }
                Divider()
                Button(tasks.count > 1 ? tr("Delete") : tr("Delete task"), systemImage: "trash") { show { model.delete(tasks) } }
                    .keyboardShortcut(.delete)
            } else {
                Button(tr("Choose a task in the list")) {}.disabled(true)
            }
        }
        CommandGroup(replacing: .help) {
            Link(tr("Source code"), destination: URL(string: "https://github.com/lnikitin/runleo")!)
        }
    }

    private func edit(_ tasks: [TaskItem], _ body: (inout Database, TaskItem) -> Void) { withAnimation { model.edit { db in tasks.forEach { body(&db, $0) } } } }

    private func show(_ action: () -> Void) {
        openWindow(id: "main")
        action()
    }
}
