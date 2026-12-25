import BackgroundTasks
import Observation
import RunLeoCore
import SwiftUI
import WidgetKit

/// The data on the screen. Changes go to the shared file at once and to the server a moment later.
@MainActor @Observable
final class AppModel {
    nonisolated static let refreshTask = "io.github.lnikitin.runleo.refresh"

    private(set) var db: Database
    private(set) var steps: [String: [Step]] = [:]
    private(set) var today = Day.today
    private(set) var signedIn: Bool
    private(set) var syncError: APIError?
    /// The last deleted task, while it can be brought back.
    var deleted: TaskItem?

    @ObservationIgnored private var delayed: Task<Void, Never>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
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
        delayed?.cancel()
        delayed = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await outside()
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            await sync()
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

    func sync() async {
        while let running { await running.value }
        guard signedIn else { return }
        let task = Task {
            do {
                try await Shared.syncer.sync()
                syncError = nil
            } catch { syncError = error as? APIError ?? .offline }
            let before = db.revision
            withAnimation { reload() }
            running = nil
            if db.revision != before { await outside() }
        }
        running = task
        await task.value
    }

    func becameActive() {
        reload()
        polling?.cancel()
        polling = Task {
            await outside()
            while !Task.isCancelled {
                await sync()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func wentToBackground() {
        polling?.cancel()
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

    // MARK: Account

    #if DEBUG
    /// Automated tests start with an account: RUNLEO_TEST_ACCOUNT="server username password".
    func signInForTests() async {
        guard let account = ProcessInfo.processInfo.environment["RUNLEO_TEST_ACCOUNT"]?.split(separator: " ").map(String.init), account.count == 3,
              !signedIn || db.server != account[0] || db.username != account[1] else { return }
        forget()
        if let s = try? await API(server: account[0]).login(username: account[1], password: account[2], device: "Test") { await signIn(s) }
    }
    #endif

    func signIn(_ s: SignIn) async {
        Shared.syncer.signIn(s)
        reload()
        await sync()
    }

    private func forget() {
        Shared.tokens.setToken(nil)
        edit { $0.signOut() }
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
        forget()
    }
}

extension APIError {
    var text: String {
        switch self {
        case .offline: tr("Cannot reach the server")
        case .notRunLeo: tr("There is no RunLeo server at this address")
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
