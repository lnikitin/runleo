import Foundation

public enum DataTable: String, CaseIterable, Sendable {
    case groups, lists, tasks, steps, views
    /// Shared lists with their secrets, and what the user alone decides about tasks in them
    case spaces, own
    /// Members of a shared list
    case people

    static let ofAccount: [DataTable] = [.groups, .lists, .tasks, .steps, .views, .spaces, .own]
    static let ofSharedList: [DataTable] = [.lists, .tasks, .steps, .people]
}

/// Names a row on this device.
struct RowID: Hashable, Sendable { var table: DataTable, id: String }

typealias Changes = [DataTable: [Row]]

/// An answer of the server, see rust/server/src/sync.rs.
struct Reply {
    var cursor: String, more = false, reset = false, now: Int64 = 0
    /// The last revision that the device may have seen before the server was restored from a copy.
    var copy: Int64 = 0
    /// Revisions of the rows that are stored now.
    var accepted: [RowID: Int64] = [:]
    /// Rows with their revision in `rev`.
    var items: [(DataTable, Row)] = []
    var rejected: Set<RowID> = []
    /// Names and revisions of rows that cannot be read.
    var damaged: [String: Int64] = [:]
    /// The same for rows that only a newer app can read.
    var newer: [String: Int64] = [:]
    var digest: String?
    /// The last day on which the server speaks this protocol, or nothing
    var ends = ""
}

/// The rows that are encrypted with one key, and what a device has to know about them for the sync: those of the account or
/// those of a shared list.
struct RowStore: Sendable {
    let kinds: [DataTable]
    private(set) var rows: [DataTable: [String: Row]] = [:]
    /// Rows to be sent
    private(set) var dirty: [DataTable: Set<String>] = [:]
    /// How far this device has read the changes on the server.
    private(set) var cursor = ""
    /// It reads from the beginning: first it finds out what the server has, then it sends only what the server lacks.
    private var reading = true
    /// Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit or start.
    private var refused: [RowID: Int64] = [:]
    /// Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read.
    private var others: [String: Int64] = [:]
    /// Names of rows that a newer app has written, and which of the rows here they are. Nothing is sent over them: what is here is
    /// older, and nobody knows what would be lost.
    private var newer: [String: RowID?] = [:]

    private static let keepDeleted: Int64 = 60 * 24 * 3_600_000

    init(_ kinds: [DataTable]) { self.kinds = kinds }

    var revision: Int64 { Int64(cursor.prefix { $0 != "." }) ?? 0 }
    var pending: Int { dirty.values.reduce(0) { $0 + $1.count } }
    /// Another device has a newer app.
    var isBehind: Bool { !newer.isEmpty }
    /// Everything has been read at least once.
    var isReady: Bool { !cursor.isEmpty && !reading }

    func row(_ t: DataTable, _ id: String) -> Row? { rows[t]?[id] }
    func live(_ t: DataTable, _ id: String) -> Row? { row(t, id).flatMap { $0.isDeleted ? nil : $0 } }
    func all(_ t: DataTable) -> [Row] { rows[t].map { Array($0.values) } ?? [] }
    func allLive(_ t: DataTable) -> [Row] { all(t).filter { !$0.isDeleted } }
    func marked(_ t: DataTable) -> Set<String> { dirty[t] ?? [] }

    /// As it is, without sending it
    mutating func keep(_ t: DataTable, _ row: Row) { rows[t, default: [:]][row.id] = row }

    /// As it is, to be sent
    mutating func put(_ t: DataTable, _ row: Row) {
        keep(t, row)
        dirty[t, default: []].insert(row.id)
    }

    /// - Parameter now: by the clock of the server
    mutating func write(_ t: DataTable, _ id: String, _ fields: Row, now: Int64) {
        let old = row(t, id) ?? [:]
        // A new edit is always later than the previous one, even if the device clock is behind.
        put(t, old.edited(id, fields, at: max(now, old.updated + 1)))
    }

    // MARK: File

    /// - Parameter current: written by a version that encrypts
    init?(_ o: Row, _ kinds: [DataTable], current: Bool = true) {
        guard let tables = o["rows"]?.object, let marks = o["dirty"]?.object else { return nil }
        self.kinds = kinds
        for t in kinds {
            dirty[t] = Set((marks[t.rawValue]?.array ?? []).compactMap(\.string))
            for case .object(var r) in tables[t.rawValue]?.array ?? [] where !r.id.isEmpty {
                if !current { r["base"] = nil }
                rows[t, default: [:]][r.id] = r
            }
        }
        cursor = o["cursor"]?.string ?? ""
        reading = o["reading"]?.bool ?? cursor.isEmpty
        others = (o["others"]?.object ?? [:]).compactMapValues(\.int)
        newer = (o["newer"]?.object ?? [:]).mapValues { row in
            guard let row = row.array, row.count == 2, let t = row[0].string.flatMap(DataTable.init(rawValue:)), let id = row[1].string else { return nil }
            return RowID(table: t, id: id)
        }
        // The versions before the encryption counted the changes in another way.
        if !current { startOver() }
    }

    var encoded: Row {
        var tables: Row = [:], marks: Row = [:]
        for t in kinds {
            tables[t.rawValue] = .array(all(t).map { .object($0) })
            marks[t.rawValue] = .array(marked(t).map { .string($0) })
        }
        return [
            "rows": .object(tables), "dirty": .object(marks), "cursor": .string(cursor), "reading": .bool(reading), "others": .object(others.mapValues { .int($0) }),
            "newer": .object(newer.mapValues { row in row.map { .array([.string($0.table.rawValue), .string($0.id)]) } ?? .null }),
        ]
    }

    // MARK: Sync. [held] are rows that have to wait.

    private func isNewer(_ row: RowID) -> Bool { !newer.isEmpty && newer.values.contains(row) }
    private func mayGo(_ t: DataTable, _ r: Row) -> Bool {
        let name = RowID(table: t, id: r.id)
        return refused[name] != r.updated && !isNewer(name)
    }

    /// Whether there is something to send or to read.
    func isWaiting(held: (DataTable, String) -> Bool) -> Bool {
        cursor.isEmpty || dirty.contains { t, ids in ids.contains { id in row(t, id).map { mayGo(t, $0) && !held(t, id) } ?? false } }
    }

    /// Rows to send, at most [limit]. A list goes after its tasks: otherwise the other devices would think that they are to
    /// be kept.
    func outgoing(limit: Int = 300, size: Int = 1_000_000, held: (DataTable, String) -> Bool) -> Changes {
        if reading || cursor.isEmpty { return [:] }
        var out: Changes = [:], last: [Row] = [], count = 0, room = size
        func take(_ t: DataTable, _ r: Row) {
            guard count < limit, room > 0 else { return }
            out[t, default: []].append(r)
            count += 1
            room -= 300 + (r["note"]?.string?.utf8.count ?? 0) * 3 / 2
        }
        for t in kinds {
            for id in marked(t) {
                guard let r = row(t, id), mayGo(t, r), !held(t, id) else { continue }
                if t == .lists, r.isDeleted { last.append(r) } else { take(t, r) }
            }
        }
        for r in last { take(.lists, r) }
        return out
    }

    /// Takes in the answer of the server to [sent].
    private mutating func merge(_ reply: Reply, sent: Changes) {
        // The server was restored from a copy: every row is compared anew, and what it lacks is sent again.
        if reply.reset { startOver() }
        for (t, table) in sent {
            for before in table {
                let id = before.id, name = RowID(table: t, id: id)
                if reply.rejected.contains(name) { refused[name] = before.updated }
                guard let rev = reply.accepted[name], var now = row(t, id) else { continue }
                refused[name] = nil
                now["base"] = nil
                if now.updated == before.updated {
                    dirty[t]?.remove(id)
                    now = now.wire
                } else if now["note"] != nil, now.version != before.version {
                    // The note that has just been accepted is what the next edit started from.
                    now["base"] = before.noteBase
                }
                now["rev"] = .int(rev)
                keep(t, now)
            }
        }
        for (t, remote) in reply.items {
            let id = remote.id, local = row(t, id)
            if let local, local.rev >= remote.rev { continue }
            refused[RowID(table: t, id: id)] = nil
            let edited = marked(t).contains(id)  // here and not sent yet, or not compared yet
            // Later versions never have earlier stamps. If this one has, the server has given out an old version as a new one.
            let old = !edited && local.map { remote.updated < $0.updated } == true
            if let local, edited || old {
                let merged = Row.merge(local: local, remote: remote, linear: !old && local.rev > 0, copied: old || (local.rev < 0 && remote.rev <= reply.copy))
                if merged.wire != remote.wire {
                    put(t, merged)
                    continue
                }
            }
            dirty[t]?.remove(id)
            keep(t, remote)
        }
        cursor = reply.cursor
        reading = reply.more && (reading || reply.reset)
    }

    /// Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again.
    mutating func merge(_ reply: Reply, sent: Changes, keys: Keys) {
        merge(reply, sent: sent)
        if !others.isEmpty {
            for name in reply.items.map({ keys.name($0, $1.id) }) + reply.damaged.keys {
                others[name] = nil
                newer.removeValue(forKey: name)
            }
        }
        guard !reply.damaged.isEmpty || !reply.newer.isEmpty else { return }
        var here: [String: RowID] = [:]
        for (t, table) in rows { for id in table.keys { here[keys.name(t, id)] = RowID(table: t, id: id) } }
        for (name, rev) in reply.newer {
            others[name] = rev
            newer.updateValue(here[name], forKey: name)
        }
        for (name, rev) in reply.damaged {
            if let at = here[name] { put(at.table, row(at.table, at.id)!.adding(["rev": .int(rev)])) } else { others[name] = rev }
        }
    }

    /// Checksum of the names and revisions, the same as on the server when both have the same data.
    func digest(_ keys: Keys) -> String {
        var sum: UInt64 = 0
        func add(_ name: String, _ rev: Int64) { sum &+= sha256("\(name)/\(rev)").prefix(8).reduce(0) { $0 << 8 | UInt64($1) } }
        for (name, rev) in others { add(name, rev) }
        for (t, table) in rows {
            for (id, r) in table where r.rev > 0 {
                let name = keys.name(t, id)
                if newer.isEmpty || !newer.keys.contains(name) { add(name, r.rev) }
            }
        }
        let s = String(sum, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    /// Compares every row with the server anew.
    mutating func startOver() {
        for (t, table) in rows {
            dirty[t, default: []].formUnion(table.keys)
            rows[t] = table.mapValues { $0.adding(["rev": $0.rev == 0 ? 0 : -1]) }
        }
        others = [:]
        newer = [:]
        cursor = ""
        reading = true
    }

    /// Old deletions do not have to take up space on every device.
    mutating func forgetDeletions(_ keys: Keys, now: Int64) {
        let oldest = now - Self.keepDeleted
        for (t, table) in rows {
            for (id, r) in table where r.isDeleted && r.updated < oldest && !marked(t).contains(id) && !isNewer(RowID(table: t, id: id)) {
                others[keys.name(t, id)] = r.rev
                rows[t]![id] = nil
            }
        }
    }
}
