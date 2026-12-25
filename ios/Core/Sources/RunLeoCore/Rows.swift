import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// Two versions of a row become one: every field has its own time of the last change, a stamp, and the later value wins.
// The rules are the same as in server/app/merge.py, and tests/rules.json checks that they agree.
//
// `updated_at` is the time of the last change of a row, `stamps` holds the times of the fields that were changed earlier,
// and `base` tells what an edited note, which has not been sent yet, started from; see server/app/sync.py.

private let service: Set<String> = ["id", "updated_at", "stamps", "base"]

/// Moving a task in its list does not bring it back after it was deleted on another device.
private let silent = service.union(["deleted", "position", "created_at"])

/// The texts of deleted rows do not stay on the server: a row that comes back takes them from the other version.
private let texts = ["title", "name", "note"]

extension Row {
    var updated: Int64 { self["updated_at"]?.int ?? 0 }
    var isDeleted: Bool { self["deleted"]?.bool == true }
    func stamp(_ field: String) -> Int64 { self["stamps"]?.object?[field]?.int ?? updated }

    /// The row after an edit made at [time], which is later than all its stamps. [fields] may be a copy of a whole row.
    func edited(_ fields: Row, at time: Int64) -> Row {
        let new = fields.filter { !service.contains($0.key) }
        var older: Row = [:]
        for f in keys where !service.contains(f) && new[f] == nil { older[f] = .int(stamp(f)) }
        var row = merging(new) { $1 }
        row["updated_at"] = .int(time)
        row["stamps"] = older.isEmpty ? nil : .object(older)
        return row
    }

    /// The note comes from a server that has been restored from a copy since then.
    static let lost = JSONValue.object(["lost": true])

    /// Adds unsent local edits to the version of the server. Returns nil if nothing has to be sent.
    static func merge(local unsent: Row, remote: Row) -> Row? {
        var local = unsent
        if local["base"] == lost, local["note"] == remote["note"] {
            // Now it is known what both have in common.
            local["base"] = local.stamp("note") > remote.stamp("note") ? .object(["note": remote["note"] ?? "", "at": .int(remote.stamp("note"))]) : nil
        }
        let fields = Set(remote.keys).union(local.keys).subtracting(service)
        let mine = fields.filter { f in
            guard let value = local[f] else { return false }
            let (a, b) = (local.stamp(f), remote.stamp(f))
            return a > b || a == b && remote[f]?.string == "" && value.string != ""
                // A note that has not been sent is joined with the one of the server by the server, whichever is later.
                || f == "note" && local["base"] != nil
        }
        guard !mine.isEmpty else { return nil }
        var row: Row = [:], stamps: [String: Int64] = [:]
        for f in fields {
            let source = mine.contains(f) ? local : remote
            row[f] = source[f] ?? .null
            stamps[f] = source.stamp(f)
        }
        let edited = stamps.filter { !silent.contains($0.key) }.values.max() ?? 0
        if row.isDeleted, edited > stamps["deleted"] ?? 0 {
            row["deleted"] = false
            stamps["deleted"] = edited
        }
        if !row.isDeleted {
            for (gone, there) in [(remote, local), (local, remote)] where gone.isDeleted {
                for f in texts where gone[f]?.string ?? "" == "" && row[f]?.string ?? "" == "" {
                    guard let text = there[f], text.string ?? "" != "" else { continue }
                    row[f] = text
                    if stamps[f]! > there.stamp(f) { stamps[f]! += 1 }
                }
            }
        }
        let updated = stamps.values.max() ?? 0
        let older = stamps.filter { $0.value != updated }.mapValues { JSONValue.int($0) }
        row["id"] = remote["id"]
        row["updated_at"] = .int(updated)
        row["stamps"] = older.isEmpty ? nil : .object(older)
        row["base"] = local["base"]
        return row
    }

    /// The part of a row in the checksum that is compared with the server.
    func digest(_ table: DataTable) -> UInt64 {
        let older = (self["stamps"]?.object ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.int ?? 0)" }.joined(separator: ",")
        let line = Array("\(table.rawValue)/\(self["id"]?.string ?? "")/\(updated)/\(older)".utf8)
        #if canImport(CryptoKit)
        let hash = Array(SHA256.hash(data: line).prefix(8))
        #else
        let hash = Array(sha256(line).prefix(8))
        #endif
        return hash.reduce(0) { $0 << 8 | UInt64($1) }
    }
}

#if !canImport(CryptoKit)
/// For the tests on Linux.
private func sha256(_ message: [UInt8]) -> [UInt8] {
    func fraction(_ x: Double) -> UInt32 { UInt32(truncatingIfNeeded: UInt64((x - x.rounded(.down)) * 4_294_967_296)) }
    let primes = (2...311).filter { n in !(2..<n).contains { n % $0 == 0 } }
    let k = primes.prefix(64).map { fraction(cbrt(Double($0))) }
    var h = primes.prefix(8).map { fraction(Double($0).squareRoot()) }
    var m = message + [0x80]
    while m.count % 64 != 56 { m.append(0) }
    m += (0..<8).map { UInt8(truncatingIfNeeded: (UInt64(message.count) * 8) >> (56 - 8 * $0)) }
    func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
    for start in stride(from: 0, to: m.count, by: 64) {
        var w = (0..<16).map { i in (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(m[start + i * 4 + $1]) } }
        for i in 16..<64 {
            let a = rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ w[i - 15] >> 3
            let b = rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ w[i - 2] >> 10
            w.append(w[i - 16] &+ a &+ w[i - 7] &+ b)
        }
        var v = h
        for i in 0..<64 {
            let e = rotate(v[4], 6) ^ rotate(v[4], 11) ^ rotate(v[4], 25), choice = v[4] & v[5] ^ ~v[4] & v[6]
            let t = v[7] &+ e &+ choice &+ k[i] &+ w[i]
            let a = rotate(v[0], 2) ^ rotate(v[0], 13) ^ rotate(v[0], 22), majority = v[0] & v[1] ^ v[0] & v[2] ^ v[1] & v[2]
            v = [t &+ a &+ majority, v[0], v[1], v[2], v[3] &+ t, v[4], v[5], v[6]]
        }
        for i in 0..<8 { h[i] = h[i] &+ v[i] }
    }
    return h.flatMap { x in (0..<4).map { UInt8(truncatingIfNeeded: x >> (24 - 8 * $0)) } }
}
#endif
