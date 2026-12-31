import Foundation

/// Something that another member has done in a shared list. The rules are in server/tools/asterleo.py, see happened() and worth_telling().
public struct Activity: Equatable, Sendable {
    public enum Deed: String, Sendable { case assigned, completed, added }

    public let deed: Deed
    /// Empty if nobody knows the member any more
    public let who: String
    public let list: String, task: String, title: String
    let at: Int64
}

/// The tasks of the shared lists as they were before a sync: what of them makes news. Only lists that have been read to the end are here,
/// so that joining a list is not a hundred news.
typealias Known = [String: [String: Before]]
struct Before: Sendable { var done: Bool, assignee: String? }

private extension Row {
    func text(_ field: String) -> String? { self[field]?.string.flatMap { $0.isEmpty ? nil : $0 } }
}

extension Row {
    /// What has happened to this task after [since]. [old] is nil if there was no such task.
    func happened(after old: Before?, me: String, since: Int64) -> (deed: Activity.Deed, who: String, at: Int64)? {
        if isDeleted { return nil }
        let done = self["is_completed"]?.bool == true, made = old == nil && text("from") == nil
        func news(_ deed: Activity.Deed, _ by: String, _ on: String) -> (Activity.Deed, String, Int64)? {
            guard let who = text(by), who != me, stamp(on) > since else { return nil }
            return (deed, who, stamp(on))
        }
        if text("assigned_to") == me, !done, made || old.map({ $0.assignee != me }) == true, let found = news(.assigned, "assigned_by", "assigned_to") { return found }
        if done, old?.done != true, let found = news(.completed, "completed_by", "is_completed") { return found }
        return made && !done ? news(.added, "created_by", "created_at") : nil
    }

    /// Whether the change that this device sends is one that others want to hear of
    func isWorthTelling(me: String, told: Int64) -> Bool {
        if isDeleted { return false }
        let made = text("from") == nil, assignee = text("assigned_to")
        return made && text("created_by") == me && stamp("created_at") > told
            || self["is_completed"]?.bool == true && text("completed_by") == me && stamp("is_completed") > told
            || made && text("assigned_by") == me && assignee != nil && assignee != me && stamp("assigned_to") > told
    }
}

extension Database {
    var known: Known {
        shared.filter { $0.value.store.isReady }.mapValues { s in
            Dictionary(uniqueKeysWithValues: s.store.allLive(.tasks).map { ($0.id, Before(done: $0["is_completed"]?.bool == true, assignee: $0["assigned_to"]?.string)) })
        }
    }

    /// What has happened since [before], the oldest first. After a day it is no news any more.
    func activity(since before: Known, after moment: Int64? = nil) -> [Activity] {
        let moment = moment ?? time() + clock - 86_400_000
        var found: [Activity] = []
        for (list, old) in before {
            guard let s = shared[list] else { continue }
            let me = member(list), people = people(list)
            for r in s.store.allLive(.tasks) {
                guard let news = r.happened(after: old[r.id], me: me, since: moment) else { continue }
                found.append(Activity(deed: news.deed, who: people.first { $0.id == news.who }?.name ?? "", list: list, task: r.id, title: r["title"]?.string ?? "", at: news.at))
            }
        }
        return found.sorted { ($0.at, $0.task) < ($1.at, $1.task) }
    }

    /// The latest that is there, for a phone that has been woken up and finds nothing new: another part of the app was faster.
    public func latestActivity(after moment: Date) -> Activity? { activity(since: shared.mapValues { _ in [:] }, after: moment.milliseconds).last }

    /// Whether the phones of the other members should hear of the rows that go to this list
    func isWorthTelling(_ list: String, _ sent: Changes) -> Bool {
        let me = member(list), told = settings["told"]?.object?[list]?.int ?? 0
        return (sent[.tasks] ?? []).contains { $0.isWorthTelling(me: me, told: told) }
    }

    mutating func setTold(_ list: String, _ at: Int64) {
        var all = settings["told"]?.object ?? [:]
        all[list] = .int(at)
        set("told", .object(all))
    }
}

/// Every change is told once, also if two syncs run at the same time.
final class Ears: @unchecked Sendable {
    private let lock = NSLock()
    private var listener: (@Sendable ([Activity]) -> Void)?, before: Known?, running = 0, others = false

    func listen(others: Bool, _ body: (@Sendable ([Activity]) -> Void)?) { lock.withLock { (self.others, listener) = (others, body) } }

    func begin(_ db: Database) {
        lock.withLock {
            if listener != nil, before == nil || (others && running == 0) { before = db.known }
            running += 1
        }
    }

    func end(_ db: Database) {
        let (news, told) = lock.withLock { () -> ([Activity], (@Sendable ([Activity]) -> Void)?) in
            running -= 1
            guard let listener, let known = before else { return ([], nil) }
            before = db.known
            return (db.activity(since: known), listener)
        }
        if !news.isEmpty { told?(news) }
    }
}
