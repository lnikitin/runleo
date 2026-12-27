import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Whoever waits for the bell wakes up when it rings. A ring while nobody waits is not lost.
actor Bell {
    private var rung = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var turn = 0

    func ring() {
        if let w = waiting {
            waiting = nil
            w.resume()
        } else { rung = true }
    }

    func reset() { rung = false }

    /// Returns after a ring, after [limit] or when the task is cancelled.
    func wait(atMost limit: Duration? = nil) async {
        if rung {
            rung = false
            return
        }
        turn += 1
        let mine = turn
        let alarm = limit.map { d in
            Task {
                try? await Task.sleep(for: d)
                if !Task.isCancelled { self.stop(mine) }
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled { c.resume() } else { waiting = c }
            }
        } onCancel: { Task { await self.stop(mine) } }
        alarm?.cancel()
    }

    private func stop(_ which: Int) {
        guard which == turn, let w = waiting else { return }
        waiting = nil
        w.resume()
    }
}

/// Lets in one at a time, in the order in which they came.
actor Gate {
    private var last: Task<Void, Never>?

    func run<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = last
        let turn = Task {
            await before?.value
            try Task.checkCancellation()
            return try await body()
        }
        last = Task { _ = try? await turn.value }
        return try await withTaskCancellationHandler { try await turn.value } onCancel: { turn.cancel() }
    }
}

/// Keeps the data of an open app up to date: sends every edit at once and hears from the server about those of others.
public final class Live: Sendable {
    private let syncer: Syncer
    private let report: @Sendable (APIError?) async -> Void
    /// There is something to send or to fetch.
    private let work = Bell()
    /// A sync has succeeded.
    private let connected = Bell()
    /// The same for the files
    private let synced = Bell()

    public init(syncer: Syncer, report: @escaping @Sendable (APIError?) async -> Void) {
        (self.syncer, self.report) = (syncer, report)
    }

    public func nudge() { Task { await work.ring() } }

    /// Runs until it is cancelled, for example because the phone has moved to another network: old connections may be dead
    /// without anyone noticing.
    public func run() async {
        await connected.reset()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.exchange() }
            group.addTask { await self.listen() }
            group.addTask { await self.files() }
        }
    }

    /// Files are sent beside the changes: a large one does not hold them up.
    private func files() async {
        let clock = ContinuousClock()
        var asked: ContinuousClock.Instant?
        while !Task.isCancelled {
            await synced.wait()
            if syncer.storage.read().uploads.contains(where: { $0.problem == .full }) { asked = nil }  // the user may have deleted something
            var pause = 0.5
            while !Task.isCancelled {
                do {
                    if syncer.storage.read().room == nil || asked.map({ clock.now - $0 > .seconds(6 * 3600) }) ?? true {
                        try await syncer.files.askRoom()
                        syncer.files.tidy()
                        asked = clock.now
                    }
                    try await syncer.files.send { await self.work.ring() }
                    break
                } catch APIError.unauthorized, APIError.oldApp, APIError.moved { break } catch {
                    try? await Task.sleep(for: .seconds(pause))
                    pause = min(30, pause * 2)
                }
            }
        }
    }

    private func exchange() async {
        let clock = ContinuousClock()
        var pause = 0.0, lastCheck: ContinuousClock.Instant?, failures = 0, looked: ContinuousClock.Instant?
        while !Task.isCancelled {
            let time = clock.now, check = lastCheck.map { time - $0 > .seconds(6 * 3600) } ?? true
            var error: APIError?
            do {
                try await syncer.sync(check: check)
                if check { lastCheck = time }
            } catch let e { error = e as? APIError ?? .offline }
            if Task.isCancelled { return }
            await report(error)
            // If only the server of the service does not answer, while others do, it may have another address.
            failures = error == .offline || error == .notAsterleo ? failures + 1 : 0
            if failures >= 3, looked.map({ clock.now - $0 > .seconds(3600) }) ?? true {
                let found = await syncer.lookForServer()
                if found != nil { looked = clock.now }
                if found == true {
                    (pause, lastCheck) = (0, nil)
                    continue
                }
            }
            switch error {
            case nil:
                pause = 0
                await connected.ring()
                await synced.ring()
                await work.wait()
            case .tooManyRequests: pause = 20
            case .needsKey, .oldApp, .moved: pause = 30  // only the user can help
            default: pause = min(30, max(0.3, pause * 2))
            }
            // Without a connection it is tried again and again. An edit does not have to wait for the next attempt.
            if pause > 0 { await work.wait(atMost: .seconds(pause * .random(in: 1...1.5))) }
        }
    }

    /// Keeps a connection open over which the server tells about changes of other devices.
    private func listen() async {
        var failures = 0
        while !Task.isCancelled {
            await connected.wait()
            let db = syncer.storage.read()
            // Without an account it waits for the next sync, which comes after signing in.
            guard db.hasAccount, let token = syncer.tokens.token(), let keys = syncer.keys, let line = Line(server: db.server, keys: keys, token: token, session: syncer.session) else { continue }
            let heard = await line.listen { latest in
                if self.syncer.storage.read().isNews(latest) { await self.work.ring() }
            }
            // If only this connection does not work, a sync at growing intervals takes its place.
            if heard { failures = 0 }
            if failures > 0 { try? await Task.sleep(for: .milliseconds(min(30_000, 125 << min(failures, 8)))) }
            failures += 1
            await connected.reset()
            await work.ring()
        }
    }
}

/// An open connection to the server, a WebSocket. The server sends the revisions of the last changes over it, of the account
/// and of the shared lists, right away and after every change.
private struct Line: Sendable {
    /// Counts the messages of the server.
    private actor Pulse {
        private(set) var beats = 0
        func beat() { beats += 1 }
    }

    private let task: URLSessionWebSocketTask
    private let pulse = Pulse()

    init?(server: String, keys: Keys, token: String, session: URLSession) {
        guard server.hasPrefix("http"), let url = URL(string: "ws\(server.dropFirst(4))/api/live?key=\(keys.check)") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        task = session.webSocketTask(with: request)
    }

    /// Returns when the connection has ended, and whether the server has said anything.
    func listen(_ report: @escaping @Sendable (Row) async -> Void) async -> Bool {
        task.resume()
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    while let message = try? await task.receive() {
                        await pulse.beat()
                        if case .string(let text) = message, let news = try? JSONValue.parse(Data(text.utf8)).object, news["rev"] != nil { await report(news) }
                    }
                }
                group.addTask {
                    // The first message comes right away. Later the server answers a ping from time to time: phone networks forget
                    // a silent connection, some of them after half a minute.
                    var before = 0
                    while (try? await Task.sleep(for: .seconds(12))) != nil, await pulse.beats > before {
                        guard (try? await Task.sleep(for: .seconds(13))) != nil else { return }
                        before = await pulse.beats
                        guard (try? await task.send(.string("ping"))) != nil else { return }
                    }
                }
                await group.next()
                task.cancel(with: .goingAway, reason: nil)
                group.cancelAll()
            }
        } onCancel: { task.cancel(with: .goingAway, reason: nil) }
        return await pulse.beats > 0
    }
}
