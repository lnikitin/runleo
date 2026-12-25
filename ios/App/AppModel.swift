import BackgroundTasks
import Network
import Observation
import RunLeoCore
import SwiftUI
import WidgetKit

/// The data on the screen. A change goes to the shared file at once and to the server right after that.
@MainActor @Observable
final class AppModel {
    nonisolated static let refreshTask = "io.github.lnikitin.runleo.refresh"

    private(set) var db: Database
    private(set) var steps: [String: [Step]] = [:]
    private(set) var today = Day.today
    private(set) var signedIn: Bool
    private(set) var syncError: APIError?
    /// Nil until the first sync has made the key or the user has entered the recovery code.
    private(set) var keys: Keys?
    /// The last deleted task, while it can be brought back.
    var deleted: TaskItem?

    @ObservationIgnored private var delayed: Task<Void, Never>?
    @ObservationIgnored private var failing: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var path: NWPath?
    @ObservationIgnored private var live: Live!
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    init() {
        db = Shared.storage.read()
        signedIn = Shared.tokens.token() != nil
        // The keychain outlives a deleted app, the data does not.
        if !db.hasAccount, signedIn {
            Shared.tokens.setToken(nil)
            signedIn = false
        }
        steps = db.stepsByTask
        keys = Shared.syncer.keys
        live = Live(syncer: Shared.syncer) { [weak self] error in await self?.synced(error) }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    // MARK: Data

    private func reload() {
        db = Shared.storage.read()
        steps = db.stepsByTask
        today = .today
        signedIn = Shared.tokens.token() != nil
    }

    @discardableResult
    func edit<T>(_ body: (inout Database) -> T) -> T {
        let result = Shared.storage.edit(body)
        reload()
        live.nudge()
        // Once for several quick changes
        delayed?.cancel()
        delayed = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { await outside() }
        }
        return result
    }

    func delete(_ task: TaskItem) {
        withAnimation {
            edit { $0.delete(.tasks, task.id) }
            deleted = task
        }
    }

    /// Brings reminders and widgets up to date.
    private func outside() async {
        await Reminders.refresh(db)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Sync

    private func synced(_ error: APIError?) async {
        let before = db.cursor
        withAnimation {
            reload()
            keys = Shared.syncer.keys
        }
        failing?.cancel()
        if error == nil || error != .offline || syncError != nil {
            syncError = error
        } else {
            // A connection that comes back within seconds is not worth a message.
            failing = Task {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { syncError = error }
            }
        }
        if db.cursor != before { await outside() }
    }

    /// Pulling down a list, a widget or the background refresh. An open app syncs by itself.
    func sync() async {
        guard signedIn else { return }
        do {
            try await Shared.syncer.sync()
            await synced(nil)
        } catch { await synced(error as? APIError ?? .offline) }
    }

    private func connect() {
        running?.cancel()
        running = Task { await live.run() }
    }

    func becameActive() {
        reload()
        connect()
        Task { await outside() }
        // Old connections may be dead after a change of the network.
        network?.cancel()
        path = nil
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] new in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let path = self.path, path != new, new.status == .satisfied { self.connect() }
                self.path = new
            }
        }
        monitor.start(queue: .main)
        network = monitor
    }

    func wentToBackground() {
        running?.cancel()
        network?.cancel()
        network = nil
        delayed?.cancel()
        Self.planRefresh()
        // iOS gives a few seconds to send the last changes.
        finish()
        background = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        Task {
            await outside()
            await sync()
            finish()
        }
    }

    private func finish() {
        if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        background = .invalid
    }

    nonisolated static func planRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func backgroundRefresh() async {
        Self.planRefresh()
        await sync()
        await outside()
    }

    // MARK: Import from Microsoft To Do

    /// [done] of [all] lists are read.
    struct Reading { var done = 0, all = 0, tasks = 0 }

    private(set) var reading: Reading?
    /// What Microsoft had and what has become of it.
    var brought: (TodoData, Brought)?
    var importError: ImportError?
    @ObservationIgnored private var importing: Task<Void, Never>?

    /// Automated tests ask a stand-in for Microsoft.
    static func microsoft(_ access: TodoAccess) -> MicrosoftToDo {
        #if DEBUG
        if let address = ProcessInfo.processInfo.environment["RUNLEO_TEST_MICROSOFT"] { return MicrosoftToDo(access, login: address, graph: address + "/v1.0") }
        #endif
        return MicrosoftToDo(access)
    }

    /// It goes on when the user closes the screen.
    func importTasks(from microsoft: MicrosoftToDo, code: String, verifier: String) {
        guard reading == nil else { return }
        importError = nil
        reading = Reading()
        importing = Task {
            do {
                let lists = try await microsoft.read(microsoft.token(code: code, verifier: verifier)) { done, all, tasks in
                    await MainActor.run { if self.reading != nil { self.reading = Reading(done: done, all: all, tasks: tasks) } }
                }
                await sync()  // another device may have imported or changed something
                try Task.checkCancellation()
                if let home = db.defaultList?.id {
                    let data = await Task.detached { MicrosoftToDo.convert(lists, home: home) }.value
                    brought = (data, edit { $0.bring(data) })
                }
            } catch {
                if Task.isCancelled { return }
                importError = error as? ImportError ?? .offline
            }
            reading = nil
        }
    }

    func stopImport() {
        importing?.cancel()
        reading = nil
    }

    func bringBack() {
        guard let (data, before) = brought else { return }
        let now = edit { $0.bring(data, restore: true) }
        brought = (data, Brought(added: before.added + now.added, changed: before.changed, same: before.same))
    }

    // MARK: Account

    #if DEBUG
    /// Automated tests start with an account: RUNLEO_TEST_ACCOUNT="server username password".
    func signInForTests() async {
        guard let account = ProcessInfo.processInfo.environment["RUNLEO_TEST_ACCOUNT"]?.split(separator: " ").map(String.init), account.count == 3,
              !signedIn || db.server != account[0] || db.username != account[1] else { return }
        forget()
        if let s = try? await API(server: account[0]).login(username: account[1], password: account[2], device: "Test") {
            Shared.syncer.signIn(s)
            if let code = ProcessInfo.processInfo.environment["RUNLEO_TEST_CODE"], let keys = Keys(code: code) { _ = try? await unlock(keys) } else { await signIn(s) }
        }
    }
    #endif

    func signIn(_ s: SignIn) async {
        Shared.syncer.signIn(s)
        reload()
        await sync()
    }

    /// Returns false if it is the code of another account.
    func unlock(_ keys: Keys) async throws -> Bool {
        guard try await Shared.syncer.unlock(keys) else { return false }
        reload()
        await sync()
        return true
    }

    /// The recovery code is lost: a new key and an empty account.
    func replaceKey() async throws {
        try await Shared.syncer.replaceKey()
        await sync()
    }

    private func forget(key: Bool = false) {
        Shared.syncer.signOut(forgetKey: key)
        edit { _ in }
        keys = nil
        syncError = nil
    }

    func signOut() async {
        let api = API(server: db.server), token = Shared.tokens.token()
        forget()
        if let token { try? await api.signOut(token: token) }
    }

    func signOutEverywhere() async throws {
        guard let token = Shared.tokens.token() else { return }
        try await API(server: db.server).signOut(token: token, everywhere: true)
        forget()
    }

    func deleteAccount() async throws {
        guard let token = Shared.tokens.token() else { return }
        try await API(server: db.server).deleteAccount(token: token)
        forget(key: true)
    }
}

extension APIError {
    var text: String {
        switch self {
        case .offline: tr("Cannot reach the server")
        case .notRunLeo: tr("There is no RunLeo server at this address")
        case .oldServer: tr("The server needs an update to sync with this version of the app")
        case .oldApp: tr("Update the app to keep syncing")
        case .needsKey: tr("The data is encrypted with a new key. Enter the recovery code.")
        case .wrongPassword: tr("Wrong username or password")
        case .unauthorized: tr("Sign-in required")
        case .signInFailed: tr("Sign-in failed. Please try again.")
        case .limitReached: tr("Your account has reached its limit. Delete tasks you no longer need.")
        case .tooManyAttempts: tr("Too many attempts, try again in 15 minutes")
        case .tooManyRequests: tr("Too many requests. Try again later.")
        case .server(let code): tr("Error {0}", code)
        case .refused("cancelled"): tr("Sign-in was cancelled")
        case .refused("not_allowed"): tr("This account has no access. Ask the server administrator to add it.")
        case .refused("no_email"): tr("The provider did not confirm the email address of this account")
        case .refused("disabled"): tr("Your access has been turned off by the server administrator")
        case .refused: tr("Sign-in failed. Please try again.")
        }
    }
}

enum AppTab: Hashable { case myDay, plans, lists, search }

/// What is open.
@MainActor @Observable
final class Router {
    var tab = AppTab.myDay
    var lists: [ViewRef] = []
    var task: OpenTask?
    var draft: Draft?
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

    /// runleo://myday, planned, add, task/ID, list/ID
    func open(_ url: URL) {
        guard url.scheme == "runleo" else { return }
        let id = url.pathComponents.last ?? ""
        switch url.host() {
        case "myday": (tab, task) = (.myDay, nil)
        case "planned": (tab, task) = (.plans, nil)
        case "list": (tab, task, lists) = (.lists, nil, [.list(id)])
        case "task": show(task: id)
        case "add":
            (tab, task) = (.myDay, nil)
            add()
        default: break
        }
    }
}
