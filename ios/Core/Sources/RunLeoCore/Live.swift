import Foundation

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
        }
    }

    private func exchange() async {
        let clock = ContinuousClock()
        var pause = 0.0, lastCheck: ContinuousClock.Instant?
        while !Task.isCancelled {
            let time = clock.now, check = lastCheck.map { time - $0 > .seconds(6 * 3600) } ?? true
            var error: APIError?
            do {
                try await syncer.sync(check: check)
                if check { lastCheck = time }
            } catch let e { error = e as? APIError ?? .offline }
            if Task.isCancelled { return }
            await report(error)
            switch error {
            case nil:
                pause = 0
                await connected.ring()
                await work.wait()
            case .tooManyRequests: pause = 20
            case .needsKey, .oldApp: pause = 30  // only the user can help
            default: pause = min(30, max(0.3, pause * 2))
            }
            // Without a connection it is tried again and again. An edit does not have to wait for the next attempt.
            if pause > 0 { await work.wait(atMost: .seconds(pause * .random(in: 1...1.5))) }
        }
    }

    private func listen() async {
        var failures = 0
        while !Task.isCancelled {
            await connected.wait()
            var quiet = true
            while quiet, !Task.isCancelled {
                let db = syncer.storage.read()
                guard db.hasAccount, let token = syncer.tokens.token(), let keys = syncer.keys else { break }  // until the round after the next sign-in
                do {
                    let latest = try await API(server: db.server, session: syncer.session).waitForChange(after: db.revision, keys: keys, token: token)
                    failures = 0
                    quiet = latest <= syncer.storage.read().revision  // our own change or half a minute of silence
                } catch {
                    // If only this request does not work, a sync at growing intervals takes its place.
                    if failures > 0 { try? await Task.sleep(for: .milliseconds(min(30_000, 125 << min(failures, 8)))) }
                    failures += 1
                    quiet = false
                }
            }
            if quiet { continue }
            await connected.reset()
            await work.ring()
        }
    }
}
