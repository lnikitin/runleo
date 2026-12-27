import Foundation

// Two versions of a row become one: every field has its own time of the last change, a stamp, and the later value wins; a
// note is joined line by line. The rules are the same as in server/tools/asterleo.py, where the fields of a row are described,
// and tests/rules.json checks that they agree.

/// They stay on this device.
private let local: Set<String> = ["rev", "base"]
private let service = local.union(["id", "updated_at", "stamps", "was"])

/// Moving a task in its list does not bring it back after it was deleted on another device.
private let silent: Set<String> = ["deleted", "position", "created_at"]

/// Deleted means deleted: nothing of this is kept.
private let texts: Set<String> = ["title", "name", "note", "was", "secret", "private"]
let maxNote = 100_000
private let maxWas = 100

private struct Note { var text: String, at: Int64, was: [String] }

extension Row {
    var id: String { self["id"]?.string ?? "" }
    var updated: Int64 { self["updated_at"]?.int ?? 0 }
    var rev: Int64 { self["rev"]?.int ?? 0 }
    var isDeleted: Bool { self["deleted"]?.bool == true }
    func stamp(_ field: String) -> Int64 { self["stamps"]?.object?[field]?.int ?? updated }
    var was: [String] { (self["was"]?.array ?? []).compactMap(\.string) }

    /// The mark of the note in this row. Two edits never have the same one, even if the text is the same.
    var version: String { Self.version(self["note"]?.string ?? "", stamp("note")) }

    private static func version(_ note: String, _ at: Int64) -> String {
        Data(sha256("\(at)/\(note)").prefix(6)).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    /// The row as the others get it.
    var wire: Row { filter { !local.contains($0.key) && !(isDeleted && (texts.contains($0.key) || $0.key.hasPrefix(filePrefix))) } }

    /// What an edit of this note starts from.
    var noteBase: JSONValue { .object(["note": .string(self["note"]?.string ?? ""), "at": .int(stamp("note"))]) }

    var fields: Row { filter { !service.contains($0.key) } }
    var stamps: [String: Int64] { [String: Int64](uniqueKeysWithValues: fields.keys.map { ($0, stamp($0)) }) }
    var kept: Row { filter { local.contains($0.key) } }

    static func pack(_ id: String, _ values: Row, _ stamps: [String: Int64], was: [String]) -> Row {
        let updated = stamps.values.max() ?? 0
        let older = stamps.filter { $0.value != updated }.mapValues { JSONValue.int($0) }
        var row = values
        row["id"] = .string(id)
        row["updated_at"] = .int(updated)
        if !older.isEmpty { row["stamps"] = .object(older) }
        if !was.isEmpty { row["was"] = .array(was.map { .string($0) }) }
        return row
    }

    func with(_ field: String, _ value: JSONValue, at: Int64) -> Row {
        Self.pack(self["id"]?.string ?? "", fields.merging([field: value]) { $1 }, stamps.merging([field: at]) { $1 }, was: was).merging(kept) { $1 }
    }

    func adding(_ new: Row) -> Row { merging(new) { $1 } }

    /// The row with the stamps that it had, but not with these fields and not with what is only known on this device
    func without(_ names: Set<String>) -> Row {
        var row = filter { !local.contains($0.key) && !names.contains($0.key) }
        let stamps = (self["stamps"]?.object ?? [:]).filter { !names.contains($0.key) }
        row["stamps"] = stamps.isEmpty ? nil : .object(stamps)
        return row
    }

    func only(_ names: Set<String>) -> Row {
        let known = filter { names.contains($0.key) }
        return .pack(id, known, [String: Int64](uniqueKeysWithValues: known.keys.map { ($0, stamp($0)) }), was: [])
    }

    /// The fields with these names, and the others
    func split(_ names: Set<String>) -> (Row, Row) { (filter { names.contains($0.key) }, filter { !names.contains($0.key) }) }

    private static func newest(_ marks: [String]) -> [String] {
        var seen: Set<String> = []
        return marks.reversed().filter { seen.insert($0).inserted }.prefix(maxWas).reversed()
    }

    /// The row after an edit made at [time], which is later than all its stamps. [new] may be a copy of a whole row.
    func edited(_ id: String, _ new: Row, at time: Int64) -> Row {
        let fresh = new.fields, changed = fresh["note"] != nil && self["note"] != nil
        let row = Self.pack(id, fields.merging(fresh) { $1 }, stamps.merging(fresh.keys.map { ($0, time) }) { $1 }, was: changed ? Self.newest(was + [version]) : was)
        return row.merging(changed ? ["base": noteBase] : [:]) { $1 }.merging(kept) { $1 }
    }

    private var noteParts: Note? { self["note"]?.string.map { Note(text: $0, at: stamp("note"), was: was) } }

    /// For [linear] and [copied] see merge.
    private static func mergeNote(_ local: Row, _ remote: Row, linear: Bool, copied: Bool) -> Note? {
        guard let ours = local.noteParts else { return remote.noteParts }
        guard let theirs = remote.noteParts else { return ours }
        let later = ours.at > theirs.at ? ours : theirs
        if ours.text == theirs.text { return later }
        if ours.was.contains(remote.version) { return ours }
        if theirs.was.contains(local.version) { return theirs }
        var text: String
        if let base = local["base"]?.object, case let (start, at) = (base["note"]?.string ?? "", base["at"]?.int ?? 0),
           linear || theirs.was.contains(version(start, at)) || copied && at < theirs.at {
            text = mergeText(base: start, ours: theirs.text, theirs: ours.text)
        } else if linear {
            return theirs  // it has not been edited here
        } else if copied {
            return later
        } else {
            text = joinText(theirs.text, ours.text)
        }
        text = String(text.prefix(maxNote))
        var at = later.at
        if text != ours.text && text != theirs.text || text == ours.text && at == theirs.at { at += 1 }  // a new text is a new version
        if text == theirs.text, at == theirs.at { return theirs }
        return Note(text: text, at: at, was: newest(theirs.was + ours.was + [remote.version, local.version]))
    }

    /// Adds unsent local edits to the version of the server.
    /// - Parameter linear: the version of the server comes after the one that this device started from
    /// - Parameter copied: the server was restored from a copy, and the row has not changed there since then. The device has
    ///   seen a later version of it or an earlier one. If neither is true, nobody knows what the two have in common.
    static func merge(local: Row, remote: Row, linear: Bool, copied: Bool) -> Row {
        var values: Row = [:], stamps: [String: Int64] = [:]
        for f in Set(local.fields.keys).union(remote.fields.keys) where f != "note" {
            let source = local[f] != nil && (remote[f] == nil || local.stamp(f) > remote.stamp(f)) ? local : remote
            values[f] = source[f]
            stamps[f] = source.stamp(f)
        }
        let note = mergeNote(local, remote, linear: linear, copied: copied)
        if let note {
            values["note"] = .string(note.text)
            stamps["note"] = note.at
        }
        let last = stamps.filter { !silent.contains($0.key) }.values.max() ?? 0, deleted = stamps["deleted"] ?? 0
        // An edit brings a task back, but a shared list that the user has left stays away until they join it again.
        if values.isDeleted, last > deleted && values["done"] == nil || values["is_default"]?.bool == true {
            values["deleted"] = false
            stamps["deleted"] = Swift.max(last, deleted)
        }
        var row = pack(remote["id"]?.string ?? "", values, stamps, was: note?.was ?? [])
        row["rev"] = remote["rev"]
        if let note, note.text != remote["note"]?.string || note.at != remote.stamp("note") { row["base"] = remote.noteBase }
        return row
    }
}
