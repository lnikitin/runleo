import Network
import Observation
import AsterleoCore
import SwiftUI
import WidgetKit
#if os(iOS)
import BackgroundTasks
#endif

/// The data on the screen. A change goes to the shared file at once and to the server right after that.
@MainActor @Observable
final class AppModel {
    private(set) var db: Database
    private(set) var steps: [String: [Step]] = [:]
    private(set) var today = Day.today
    private(set) var signedIn: Bool
    private(set) var syncError: APIError?
    /// Nil until the first sync has made the key or the user has entered the recovery code.
    private(set) var keys: Keys?
    /// The last deleted tasks, while they can be brought back
    var deleted: [TaskItem] = []
    /// The user is asked whether to delete them.
    var leaving: [TaskItem] = []
    /// The user is asked for the name of a new category for them.
    var sorting: [String] = []
    /// Something about a file that the user should know
    var said: String?
    /// How much of the files has been sent or fetched, by their ids
    private(set) var progress: [String: Double] = [:]
    #if os(iOS)
    /// The file that is on the screen
    var shown: URL?
    #endif

    @ObservationIgnored private var delayed: Task<Void, Never>?
    @ObservationIgnored private var failing: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var path: NWPath?
    @ObservationIgnored private var live: Live!
    #if os(iOS)
    nonisolated static let refreshTask = "io.github.lnikitin.asterleo.refresh"
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    #else
    /// The connector for Claude and ChatGPT runs in a process of its own and tells the app about its changes.
    nonisolated static let changed = Notification.Name("io.github.lnikitin.asterleo.changed")
    #endif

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
        // This version may know of a move that the previous one did not.
        if !Shared.service.moved.isEmpty { Task { [weak self] in if await Shared.syncer.follow(Shared.service.moved) { self?.becameActive() } } }
        Shared.syncer.progress.listen { [weak self] in Task { @MainActor in self?.progress = Shared.syncer.progress.all } }
        #if os(iOS)
        let others = true  // see PushService
        #else
        let others = false
        #endif
        Shared.syncer.listen(others: others) { [weak self] all in Task { await self?.tell(all) } }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        #if os(macOS)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        }
        DistributedNotificationCenter.default().addObserver(forName: Self.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                withAnimation { self.reload() }
                self.live.nudge()
                Task { await self.outside() }
            }
        }
        #endif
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

    /// Asks first, if the user wants to be asked.
    func delete(_ tasks: [TaskItem]) {
        if db.chosen(.askBeforeDeleting) { return leaving = tasks }
        remove(tasks)
        withAnimation { deleted = tasks }
    }

    func remove(_ tasks: [TaskItem]) { withAnimation { edit { db in tasks.forEach { db.delete(.tasks, $0.id) } } } }

    func set(category: String, _ on: Bool, for tasks: [String]) {
        edit { db in
            for t in tasks.compactMap(db.task) { db.setCategories(t.id, on ? t.categories + [category] : t.categories.filter { $0 != category }) }
        }
    }

    // MARK: Files of tasks

    /// Copies them first, which may take a moment. With [deletes] they were only made for this.
    func addFiles(_ files: [URL], to task: String, deletes: Bool = false) {
        Task {
            var problems: [String] = []
            for url in files {
                let isForeign = url.startAccessingSecurityScopedResource()
                do throws(NoRoom) { try await Shared.syncer.files.add(url, to: task) } catch {
                    let text = error.text(url.lastPathComponent, Shared.storage.read().room ?? Room())
                    if !problems.contains(text) { problems.append(text) }
                }
                if isForeign { url.stopAccessingSecurityScopedResource() }
                if deletes { try? FileManager.default.removeItem(at: url) }
                withAnimation { reload() }
                live.nudge()
            }
            if !problems.isEmpty { said = problems.joined(separator: " ") }
        }
    }

    /// Fetches the file if it is not here, and shows it.
    func open(_ file: Attachment) {
        guard progress[file.id] == nil else { return }
        Task {
            do {
                let url = try await Shared.syncer.files.fetch(file)
                #if os(macOS)
                if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                #else
                shown = url
                #endif
            } catch { said = (error as? APIError ?? .offline).fileText }
        }
    }

    func askRoom() async {
        try? await Shared.syncer.files.askRoom()
        reload()
    }

    #if os(iOS)
    /// Sends what it can before iOS stops the app. The rest goes on where it was.
    private func sendFiles() async {
        guard !Shared.storage.read().uploads.isEmpty else { return }
        try? await Shared.syncer.files.send()
        await sync()  // now the tasks have the files
    }
    #endif

    // MARK: Shared lists

    /// Whoever looks at the app sees there what the others have done.
    private func tell(_ all: [Activity]) async {
        #if os(iOS)
        let looking = UIApplication.shared.applicationState == .active
        #else
        let looking = NSApp.isActive
        #endif
        let db = Shared.storage.read()
        if !looking, db.settings[News.off] == nil { await News.show(News.contents(all, db)) }
    }

    var tellsActivity: Bool { db.settings[News.off] == nil }

    func tellActivity(_ on: Bool) {
        edit { $0.set(News.off, on ? .null : .bool(true)) }
        Task {
            if on { await Reminders.askPermission() }
            await listenForOthers()
        }
    }

    #if os(iOS)
    /// What the server knows of this iPhone: the address that Apple has given it, and for which sign-in
    @ObservationIgnored private var known: (address: String?, token: String?)?

    /// Apple gives this iPhone an address if there is something to hear. It comes to [found].
    func listenForOthers() async {
        let db = Shared.storage.read()
        if signedIn, db.settings[News.off] == nil, !db.shared.isEmpty, await Reminders.areAllowed() {
            UIApplication.shared.registerForRemoteNotifications()
        } else if known?.address != nil {
            await found(nil)
        }
    }

    func found(_ address: String?) async {
        let token = Shared.tokens.token()
        if let known, known.address == address, known.token == token { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        do {
            try await Shared.syncer.wake(at: address, sandbox: sandbox)
            known = (address, token)
        } catch {}  // the next time that the app is opened
    }
    #else
    func listenForOthers() async {}
    #endif

    /// Brings reminders and widgets up to date.
    private func outside() async {
        await Reminders.refresh(db)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Sync

    private func synced(_ error: APIError?) async {
        let before = db.version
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
        if db.version != before { await outside() }
    }

    /// Pulling down a list, a widget or the background refresh. An open app syncs by itself.
    func sync() async {
        guard signedIn else { return }
        do {
            try await Shared.syncer.sync()
            await synced(nil)
        } catch { await synced(error as? APIError ?? .offline) }
    }

    /// Something with shared lists. What it has changed is on the screen at once.
    func sharing<T: Sendable>(_ work: @escaping @Sendable (Sharing) async throws -> T) async throws -> T {
        defer {
            withAnimation { reload() }
            live.nudge()
            Task { await outside() }
        }
        return try await work(Shared.syncer.sharing)
    }

    private func connect() {
        running?.cancel()
        running = Task { await live.run() }
    }

    func becameActive() {
        reload()
        connect()
        Task {
            await outside()
            await listenForOthers()
        }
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

    #if os(iOS)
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
            await sendFiles()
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
        await sendFiles()
    }
    #endif

    // MARK: Import from Microsoft To Do

    /// [done] of [all] lists are read, or, with [files], the files of so many tasks are here.
    struct Reading { var done = 0, all = 0, tasks = 0, files = false }

    private(set) var reading: Reading?
    /// What Microsoft had and what has become of it.
    var brought: (TodoData, Brought)?
    var importError: ImportError?
    /// False when the user does not want to wait for the files
    private(set) var filesGoOn = true
    @ObservationIgnored private var importing: Task<Void, Never>?

    /// Automated tests ask a stand-in for Microsoft.
    static func microsoft(_ access: TodoAccess) -> MicrosoftToDo {
        #if DEBUG
        if let address = ProcessInfo.processInfo.environment["ASTERLEO_TEST_MICROSOFT"] { return MicrosoftToDo(access, login: address, graph: address + "/v1.0") }
        #endif
        return MicrosoftToDo(access)
    }

    /// It goes on when the user closes the screen.
    func importTasks(from microsoft: MicrosoftToDo, code: String, verifier: String) {
        guard reading == nil else { return }
        importError = nil
        reading = Reading()
        filesGoOn = true
        importing = Task {
            do {
                let token = try await microsoft.token(code: code, verifier: verifier)
                let lists = try await microsoft.read(token) { done, all, tasks in
                    await MainActor.run { if self.reading != nil { self.reading = Reading(done: done, all: all, tasks: tasks) } }
                }
                await sync()  // another device may have imported or changed something
                try Task.checkCancellation()
                if let home = db.defaultList?.id {
                    var data = await Task.detached { MicrosoftToDo.convert(lists, home: home) }.value, result = edit { $0.bring(data) }
                    if data.hasFiles {
                        result.files = await Shared.syncer.files.bring(microsoft, token: token, &data) { done, all in await self.copying(done, all) }
                        reload()
                        live.nudge()
                    }
                    brought = (data, result)
                }
            } catch {
                if Task.isCancelled { return }
                importError = error as? ImportError ?? .offline
            }
            reading = nil
        }
    }

    /// Returns whether it goes on.
    private func copying(_ done: Int, _ all: Int) -> Bool {
        reading = Reading(done: done, all: all, files: true)
        reload()
        live.nudge()
        return filesGoOn
    }

    /// The tasks are here already. The file that is on its way still comes.
    func skipFiles() { filesGoOn = false }

    func stopImport() {
        importing?.cancel()
        reading = nil
    }

    func bringBack() {
        guard let (data, before) = brought else { return }
        let now = edit { $0.bring(data, restore: true) }
        brought = (data, Brought(added: before.added + now.added, changed: before.changed, same: before.same, files: before.files))
    }

    // MARK: Account

    #if DEBUG
    /// Automated tests start with an account: ASTERLEO_TEST_ACCOUNT="server username password", or without one: ASTERLEO_TEST_SIGNED_OUT.
    func signInForTests() async {
        if ProcessInfo.processInfo.environment["ASTERLEO_TEST_SIGNED_OUT"] != nil, signedIn { return forget() }
        guard let account = ProcessInfo.processInfo.environment["ASTERLEO_TEST_ACCOUNT"]?.split(separator: " ").map(String.init), account.count == 3,
              !signedIn || db.server != account[0] || db.username != account[1] else { return }
        forget()
        if let s = try? await API(server: account[0]).login(username: account[1], password: account[2], device: "Test") {
            Shared.syncer.signIn(s)
            if let code = ProcessInfo.processInfo.environment["ASTERLEO_TEST_CODE"], let keys = Keys(code: code) { _ = try? await unlock(keys) } else { await signIn(s) }
        }
    }
    #endif

    func signIn(_ s: SignIn) async {
        Shared.syncer.signIn(s)
        reload()
        await sync()
        live.nudge()  // from now on it listens to the server
    }

    /// The user's own server has another address now, and the user knows about it.
    func move(to server: String) async {
        await Shared.syncer.move(to: server)
        syncError = nil
        reload()
        connect()
    }

    /// Returns false if it is the code of another account.
    func unlock(_ keys: Keys) async throws -> Bool {
        guard try await Shared.syncer.unlock(keys) else { return false }
        reload()
        await sync()
        live.nudge()
        return true
    }

    /// The recovery code is lost: a new key and an empty account.
    func replaceKey() async throws {
        try await Shared.syncer.replaceKey()
        await sync()
        live.nudge()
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
    /// The same for what the user does with a shared list
    var sharingText: String {
        switch self {
        case .server(403): tr("The link is switched off. Ask the owner of the list for a new one.")
        case .server(404), .server(410): tr("This list is not shared any more")
        case .server(507): tr("There is no more room: a list can have 50 members, and an account 200 shared lists.")
        default: text
        }
    }

    var text: String {
        switch self {
        case .offline: tr("Cannot reach the server")
        case .notAsterleo: tr("There is no Asterleo server at this address")
        case .notProtected: tr("Without https:// your password could be read on its way. Only a server in your own network may do without it.")
        case .oldServer: tr("The server needs an update to sync with this version of the app")
        case .oldApp: tr("Update the app to keep syncing")
        case .moved(let to): to.hasPrefix("http") ? tr("The server is now at another address: {0}", to) : tr("Update the app to keep syncing")
        case .needsKey: tr("The data is encrypted with a new key. Enter the recovery code.")
        case .wrongPassword: tr("Wrong username or password")
        case .unauthorized: tr("Sign-in required")
        case .signInFailed: tr("Sign-in failed. Please try again.")
        case .limitReached: tr("Your account has reached its limit. Delete tasks you no longer need.")
        case .tooManyAttempts: tr("Too many attempts, try again in 15 minutes")
        case .tooManyRequests: tr("Too many requests. Try again later.")
        case .damaged: tr("The file is damaged")
        case .diskFull: tr("There is not enough space on this device")
        case .server(let code): tr("Error {0}", code)
        case .refused("cancelled"): tr("Sign-in was cancelled")
        case .refused("not_allowed"): tr("This account has no access. Ask the server administrator to add it.")
        case .refused("no_email"): tr("The provider did not confirm the email address of this account")
        case .refused("disabled"): tr("Your access has been turned off by the server administrator")
        case .refused: tr("Sign-in failed. Please try again.")
        }
    }
}
