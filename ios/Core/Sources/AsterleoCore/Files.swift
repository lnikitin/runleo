import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Files of tasks: how they are sealed and named, which of them a row has, and how they get to the server and back.
// server/tools/asterleo.py explains the fields, rust/server/src/files.rs the requests.
//
// A file that the user adds is copied to the folder `files` next to the data file, so it can be sent later and opened at any time.
// The field of the task is written when all of it has arrived: whoever sees the name can also get the file.

/// The fields of a task with its files
let filePrefix = "file/"
/// Bytes in one part
private let partSize: Int64 = 1 << 20
/// The server sees the length of a file rounded up to this.
private let grain: Int64 = 1 << 14
/// Files of one task
private let manyFiles = 100
/// Parts that are on their way at the same time
private let atOnce = 3
/// What this device keeps to open it again
private let kept: Int64 = 300 << 20

public struct Attachment: Identifiable, Hashable, Sendable {
    public let id: String
    /// Every system can store it, and it does not pretend to be of another kind.
    public let name: String
    public let size: Int64
    let key: Data
    public let at: Int64

    init(id: String, name: String, size: Int64, key: Data, at: Int64) { (self.id, self.name, self.size, self.key, self.at) = (id, name, size, key, at) }

    /// Members of a shared list may write what they like, so only what can be a file counts.
    init?(_ id: String, _ v: Row) {
        guard id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }), let name = v["name"]?.string, let size = v["size"]?.int, (0..<(1 << 40)).contains(size),
              let text = v["key"]?.string, text.utf8.count == 43, let key = Data(urlSafe: text), key.count == 32 else { return nil }
        self.init(id: id, name: fileName(name), size: size, key: key, at: v["at"]?.int ?? 0)
    }

    var row: Row { ["name": .string(name), "size": .int(size), "key": .string(key.urlSafe), "at": .int(at)] }

    /// How much room it takes on the server
    var length: Int64 { max((size + grain - 1) / grain, 1) * grain }
    var parts: Int { Int((length + partSize - 1) / partSize) }

    private func purpose(_ n: Int) -> Data { Data("asterleo/file/1/\(id)/\(n)/\(length)".utf8) }

    /// Part [n], of which [text] is the content. Nobody can put it in another place or into another file, or cut the file off.
    func seal(_ n: Int, _ text: Data, nonce: Data? = nil) throws -> Data {
        let missing = min(length - Int64(n) * partSize, partSize) - Int64(text.count)
        let nonce = try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let box = try AES.GCM.seal(text + Data(count: Int(missing)), using: SymmetricKey(data: key), nonce: nonce, authenticating: purpose(n))
        return Data([1]) + Data(nonce) + box.ciphertext + box.tag
    }

    /// Nil if this is not part [n] of the file.
    func open(_ n: Int, _ sealed: Data) -> Data? {
        guard sealed.count >= 29, sealed.first == 1, let box = try? AES.GCM.SealedBox(combined: sealed.dropFirst()), let text = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: purpose(n)) else { return nil }
        return text.prefix(Int(max(0, min(size - Int64(n) * partSize, Int64(text.count)))))
    }
}

/// A name that every system can store and that does not pretend to be of another kind.
public func fileName(_ given: String) -> String {
    func hidden(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0..<0x20, 0x7f...0x9f, 0x200b...0x200f, 0x2028...0x202e, 0x2060, 0x2066...0x2069, 0xfeff: true
        default: false
        }
    }
    let edge: Set<Unicode.Scalar> = [" ", "."], forbidden = Set("/\\:*?\"<>|".unicodeScalars)
    var name = given.unicodeScalars.filter { !hidden($0) }.map { forbidden.contains($0) ? "_" : $0 }[...]
    while let c = name.first, edge.contains(c) { name.removeFirst() }
    while let c = name.last, edge.contains(c) { name.removeLast() }
    let dot = name.lastIndex(of: ".").flatMap { name.endIndex - $0 - 1 <= 16 ? $0 : nil } ?? name.endIndex
    var base = name[..<dot]
    func text(_ x: ArraySlice<Unicode.Scalar>) -> String { String(String.UnicodeScalarView(x)) }
    while text(base).utf8.count > 180 { base.removeLast() }  // systems count bytes
    while let c = base.last, edge.contains(c) { base.removeLast() }
    let short = text(base) + text(name[dot...])
    if short.isEmpty { return "file" }
    let first = short.prefix { $0 != "." }.lowercased(), numbered = first.utf8.count == 4 && (first.hasPrefix("com") || first.hasPrefix("lpt")) && ("1"..."9").contains(first.last!)
    return ["con", "prn", "aux", "nul"].contains(first) || numbered ? "_" + short : short
}

/// What people read: "1.2" and true for MB, or false for KB
public func sizeText(_ size: Int64) -> (String, isMB: Bool) {
    if size <= 999 * 1024 { return ("\(max((size + 1023) / 1024, 1))", false) }
    let tenths = (size * 10 + (1 << 19)) >> 20
    return (tenths < 100 ? "\(tenths / 10).\(tenths % 10)" : "\((size + (1 << 19)) >> 20)", true)
}

extension Data {
    var urlSafe: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    init?(urlSafe text: String) {
        self.init(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    }
}

extension Row {
    var files: [Attachment] {
        let found = compactMap { f, v in f.hasPrefix(filePrefix) ? v.object.flatMap { Attachment(String(f.dropFirst(filePrefix.count)), $0) } : nil }
        return Array(found.sorted { ($0.at, $0.id) < ($1.at, $1.id) }.prefix(manyFiles))
    }

    /// What the server is told: the files that this row needs.
    var neededFiles: [String] { isDeleted ? [] : files.map(\.id) }
}

extension TaskItem {
    public var files: [Attachment] { row.files }
    public var hasFiles: Bool { row.contains { $0.key.hasPrefix(filePrefix) && $0.value.object != nil } }
}

/// Why a file is not sent: it is larger than the server allows, the files of the task are, the user has no room for more, or it cannot be read
public enum NoRoom: String, Error, Sendable { case large, task, full, unreadable }

/// A file that is not on the server yet
public struct Upload: Hashable, Sendable {
    /// sent: the task has the file, and the server hears of it with the next sync; cancelled: the server has to hear of it
    enum State: String, Sendable { case waiting, sent, cancelled }

    public let task: String
    public let file: Attachment
    public internal(set) var problem: NoRoom?
    var state = State.waiting

    init(task: String, file: Attachment) { (self.task, self.file) = (task, file) }
    init?(_ v: Row) {
        guard let file = Attachment(v["id"]?.string ?? "", v) else { return nil }
        self.init(task: v["task"]?.string ?? "", file: file)
        problem = v["problem"]?.string.flatMap(NoRoom.init(rawValue:))
        state = v["state"]?.string.flatMap(State.init(rawValue:)) ?? .waiting
    }
    var row: Row { file.row.adding(["id": .string(file.id), "task": .string(task), "state": .string(state.rawValue), "problem": .init(problem?.rawValue)]) }
}

/// What the server allows for all files of the user, for one file and for the files of one task, and what is taken, in bytes
public struct Room: Equatable, Sendable {
    public var used: Int64 = 0, limit: Int64 = 0, file: Int64 = 0, task: Int64 = 0

    public init() {}
    init(_ v: Row) { (used, limit, file, task) = (max(0, v["used"]?.int ?? 0), max(0, v["limit"]?.int ?? 0), max(0, v["file"]?.int ?? 0), max(0, v["task"]?.int ?? 0)) }
    var row: Row { ["used": .int(used), "limit": .int(limit), "file": .int(file), "task": .int(task)] }
}

extension Database {
    /// Whether the server keeps files. Until it has said so, nobody knows.
    public var allowsFiles: Bool { (room?.limit ?? 0) > 0 }

    mutating func setRoom(_ new: Room) {
        if let old = room, new.used < old.used || new.limit > old.limit { for i in uploads.indices where uploads[i].problem == .full { uploads[i].problem = nil } }
        room = new
    }

    /// Files of this task that are still on their way
    public func uploads(of task: String) -> [Upload] { uploads.filter { $0.task == task && $0.state == .waiting } }

    /// Why a file of this size may not be added to the task
    public func checkFile(_ task: String, size: Int64) -> NoRoom? {
        guard let room else { return nil }
        let own = (self.task(task)?.files ?? []).map(\.size) + uploads(of: task).map(\.file.size), waiting = uploads.filter { $0.state == .waiting }.reduce(0) { $0 + $1.file.length }
        if size > room.file { return .large }
        if own.reduce(size, +) > room.task || own.count >= manyFiles { return .task }
        return room.used + waiting + size > room.limit ? .full : nil
    }

    /// The task has this file, or has had it, or it is on its way.
    func knowsFile(_ task: String, _ id: String) -> Bool { uploads.contains { $0.file.id == id } || main.row(.tasks, task)?[filePrefix + id] != nil }

    mutating func addUpload(_ task: String, _ f: Attachment) {
        let last = ((self.task(task)?.files ?? []) + uploads(of: task).map(\.file)).map(\.at).max() ?? 0
        uploads.append(Upload(task: task, file: Attachment(id: f.id, name: f.name, size: f.size, key: f.key, at: max(time(), last + 1))))
    }

    mutating func setUpload(_ id: String, _ change: (inout Upload) -> Void) {
        for i in uploads.indices where uploads[i].file.id == id { change(&uploads[i]) }
    }

    /// Everything of the file is on the server.
    mutating func fileArrived(_ id: String) {
        guard let u = uploads.first(where: { $0.file.id == id && $0.state == .waiting }) else { return }
        let there = task(u.task) != nil
        setUpload(id) { $0.state = there ? .sent : .cancelled }
        if there { apply(.tasks, u.task, [filePrefix + id: .object(u.file.row)]) }
    }

    /// The user wants to try again to send it.
    public mutating func retryFile(_ id: String) { setUpload(id) { $0.problem = nil } }

    public mutating func removeFile(_ id: String, from task: String) {
        if uploads.contains(where: { $0.file.id == id && $0.state == .waiting }) {
            setUpload(id) { $0.state = .cancelled }
        } else if self.task(task)?.files.contains(where: { $0.id == id }) == true {
            apply(.tasks, task, [filePrefix + id: .null])
        }
    }

    /// The next one that something can be done about
    var nextUpload: Upload? {
        uploads.first { u in
            switch u.state {
            case .waiting: u.problem == nil || task(u.task) == nil
            case .sent: store(place(.tasks, u.task))?.marked(.tasks).contains(u.task) != true
            case .cancelled: true
            }
        }
    }
}

/// How much of the files has been sent or fetched
public final class FileProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String: Double] = [:], heard: (@Sendable () -> Void)?

    /// By the id of the file, from 0 to 1
    public var all: [String: Double] { lock.withLock { parts } }
    /// [body] is called when something has changed.
    public func listen(_ body: @escaping @Sendable () -> Void) { lock.withLock { heard = body } }

    func show(_ id: String, _ part: Double?) {
        let heard = lock.withLock {
            parts[id] = part
            return self.heard
        }
        heard?()
    }
}

/// Sends and gets the files.
public struct Files: Sendable {
    let syncer: Syncer
    private var storage: Storage { syncer.storage }
    private var folder: URL { storage.directory.appendingPathComponent("files", isDirectory: true) }

    /// Nil for a folder: some programs save their documents as one.
    private func size(_ url: URL) -> Int64? {
        guard let about = try? FileManager.default.attributesOfItem(atPath: url.path), about[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (about[.size] as? NSNumber)?.int64Value
    }

    /// Where a file is on this device, if it is
    public func local(_ f: Attachment) -> URL? {
        let url = folder.appendingPathComponent(f.id, isDirectory: true).appendingPathComponent(f.name, isDirectory: false)
        return size(url) == f.size ? url : nil
    }

    /// The user may have deleted files in the meantime, here or on another device: only the server knows how much room there is now.
    private func check(_ task: String, _ size: Int64) async throws(NoRoom) {
        if storage.read().checkFile(task, size: size) == .full { try? await askRoom() }
        if let problem = storage.read().checkFile(task, size: size) { throw problem }
    }

    /// Adds a file to a task. It is sent by [send]. The file at [url] stays where it is.
    public func add(_ url: URL, as name: String? = nil, to task: String) async throws(NoRoom) {
        guard let size = size(url) else { throw .unreadable }
        try await check(task, size)
        let partial = folder.appendingPathComponent("\(Identifiers.random()).tmp")
        defer { try? FileManager.default.removeItem(at: partial) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: partial)
        } catch { throw .unreadable }
        try await take(partial, name ?? url.lastPathComponent, task)
    }

    public func add(_ content: Data, as name: String, to task: String) async throws(NoRoom) { try await add(content, name, task, nil) }

    /// Brings the files of the tasks in [data], which are here already, and returns how many. They are sent like any other file.
    /// [data].attachments keeps the tasks whose files have not all come. [progress] is asked before each file: it gets the number of
    /// tasks and returns false if the user does not want to go on.
    public func bring(_ microsoft: MicrosoftToDo, token: String, _ data: inout TodoData, progress: @Sendable (Int, Int) async -> Bool) async -> Int {
        try? await askRoom()
        guard let keys = syncer.keys, storage.read().allowsFiles else { return 0 }
        var added = 0, left: [String] = [], goesOn = true
        for (i, (task, place)) in data.files.enumerated() {
            let db = storage.read()
            if db.main.live(.tasks, task) == nil {
                // A deleted one has no files if the user brings it back. What happens to a task in a shared list is up to its members.
                if db.task(task) == nil, db.main.row(.tasks, task)?.files.isEmpty == true { left.append(task) }
                continue
            }
            var all = false
            if goesOn, await progress(i, data.files.count) {
                do {
                    all = true
                    for f in try await microsoft.files(token, place) {
                        let own = keys.file(f.id)
                        if storage.read().knowsFile(task, own.id) { continue }  // here already, or the user has removed it here
                        guard await progress(i, data.files.count) else {
                            all = false
                            break
                        }
                        do {
                            try await check(task, f.size)
                            try await add(microsoft.content(token, place, f.id), f.name, task, own)
                            added += 1
                        } catch is NoRoom { all = false }
                    }
                } catch {
                    goesOn = error as? ImportError != .offline && !Task.isCancelled
                    all = false
                }
            }
            if !all { left.append(task) }
        }
        data.attachments = left
        return added
    }

    private func add(_ content: Data, _ name: String, _ task: String, _ own: (id: String, key: Data)?) async throws(NoRoom) {
        try await check(task, Int64(content.count))
        let partial = folder.appendingPathComponent("\(Identifiers.random()).tmp")
        defer { try? FileManager.default.removeItem(at: partial) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try content.write(to: partial)
        } catch { throw .unreadable }
        try await take(partial, name, task, own)
    }

    private func take(_ partial: URL, _ name: String, _ task: String, _ own: (id: String, key: Data)? = nil) async throws(NoRoom) {
        guard let size = size(partial) else { throw .unreadable }
        try await check(task, size)
        let file = Attachment(id: own?.id ?? Keys.random().hex, name: fileName(name), size: size, key: own?.key ?? Keys.random() + Keys.random(), at: 0)
        do { _ = try keep(partial, file) } catch { throw .unreadable }
        storage.edit { $0.addUpload(task, file) }
    }

    /// Puts the complete content where it belongs. It cannot be changed there by mistake: nobody would send the changes.
    private func keep(_ partial: URL, _ f: Attachment) throws -> URL {
        let own = folder.appendingPathComponent(f.id, isDirectory: true), url = own.appendingPathComponent(f.name, isDirectory: false)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: partial.path)
        try FileManager.default.moveItem(at: partial, to: url)
        return url
    }

    private func forget(_ id: String) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true)) }

    /// Sends what is waiting, one file after the other. An upload that has been broken off goes on where it was. [arrived] is called
    /// when there is something for the next sync.
    public func send(arrived: @escaping @Sendable () async -> Void = {}) async throws {
        try await syncer.sending.run {
            var changed = false
            while let u = storage.read().nextUpload {
                guard let token = syncer.tokens.token() else { return }
                let id = u.file.id, api = syncer.api()
                var needed: Bool { storage.read().task(u.task)?.files.contains { $0.id == id } == true }
                if u.state == .waiting, storage.read().task(u.task) != nil {
                    defer { syncer.progress.show(id, nil) }
                    var problem: NoRoom?
                    do {
                        if try await sendFile(api, token, u.file) {
                            storage.edit { $0.fileArrived(id) }
                            await arrived()
                        }
                    } catch APIError.limitReached { problem = .large } catch APIError.server(507) { problem = .full } catch APIError.damaged { problem = .unreadable }
                    if let problem { storage.edit { $0.setUpload(id) { $0.problem = problem } } }
                } else {
                    // Cancelled, or somebody has deleted the task in the meantime.
                    if u.state != .sent || !needed {
                        do { _ = try await api.call("files/\(id)/delete", body: [:], who: .token(token)) } catch APIError.server(_) {}
                    }
                    storage.edit { db in db.uploads.removeAll { $0.file.id == id } }
                    if !needed { forget(id) }
                }
                changed = true
            }
            if changed { try await askRoom() }
        }
    }

    /// False if the user has cancelled it.
    private func sendFile(_ api: API, _ token: String, _ f: Attachment) async throws -> Bool {
        guard let url = local(f) else { throw APIError.damaged }
        guard let have = try await api.call("files/\(f.id)", body: ["size": .int(f.length)], who: .token(token))["have"]?.string.map({ Array($0.utf8) }), have.count == f.parts else { throw APIError.notAsterleo }
        @Sendable func waits() -> Bool { storage.read().uploads.contains { $0.file.id == f.id && $0.state == .waiting } }
        try await eachPart(f, have.indices.filter { have[$0] != 49 }) { n in
            guard waits() else { return }
            let from = Int64(n) * partSize, count = Int(max(0, min(f.size - from, partSize)))
            guard let file = try? FileHandle(forReadingFrom: url) else { throw APIError.damaged }
            defer { try? file.close() }
            guard (try? file.seek(toOffset: UInt64(from))) != nil, let text = count == 0 ? Data() : (try? file.read(upToCount: count)) ?? nil, text.count == count else { throw APIError.damaged }
            _ = try await api.part(f.id, n, token: token, try f.seal(n, text))
        }
        return waits()
    }

    /// Runs [body] for each of the parts, a few of them at once, until one fails for good.
    private func eachPart(_ f: Attachment, _ parts: [Int], _ body: @escaping @Sendable (Int) async throws -> Void) async throws {
        @Sendable func one(_ n: Int) async throws {
            var pause = 1.0
            while true {
                do { return try await body(n) } catch let e as APIError where (e == .offline || e == .tooManyRequests) && pause <= 4 {
                    try await Task.sleep(for: .seconds(pause))
                    pause *= 2
                }
            }
        }
        var done = f.parts - parts.count, waiting = parts[...]
        syncer.progress.show(f.id, Double(done) / Double(f.parts))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<min(atOnce, parts.count) { if let n = waiting.popFirst() { group.addTask { try await one(n) } } }
            while try await group.next() != nil {
                done += 1
                syncer.progress.show(f.id, Double(done) / Double(f.parts))
                if let n = waiting.popFirst() { group.addTask { try await one(n) } }
            }
        }
    }

    /// Gets a file from the server if it is not here yet.
    public func fetch(_ f: Attachment) async throws -> URL {
        if let url = local(f) { return url }
        guard let token = syncer.tokens.token() else { throw APIError.unauthorized }
        let api = syncer.api(), partial = folder.appendingPathComponent("\(Identifiers.random()).tmp")
        defer {
            try? FileManager.default.removeItem(at: partial)
            syncer.progress.show(f.id, nil)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw APIError.diskFull }
            try await eachPart(f, Array(0..<f.parts)) { n in
                let part = try await api.part(f.id, n, token: token)
                guard let text = f.open(n, part) else { throw part.first.map { $0 != 1 } ?? false ? APIError.oldApp : .damaged }
                let out = try FileHandle(forWritingTo: partial)
                defer { try? out.close() }
                try out.seek(toOffset: UInt64(Int64(n) * partSize))
                try out.write(contentsOf: text)
            }
            return try keep(partial, f)
        } catch let e as APIError { throw e } catch is CancellationError { throw APIError.offline } catch { throw APIError.diskFull }
    }

    /// Asks the server how much room there is.
    public func askRoom() async throws {
        guard let token = syncer.tokens.token() else { return }
        let db = storage.read(), room: Room
        do { room = Room(try await syncer.api().call("files", who: .token(token))) } catch APIError.server(404) { room = Room() }  // an older server
        if db.room != room { storage.edit { if $0.session == db.session { $0.setRoom(room) } } }
    }

    /// Deletes the copies of files that no task has any more, and the oldest ones if they take up much space.
    public func tidy() {
        let db = storage.read(), waiting = Set(db.uploads.map(\.file.id)), known = Set(db.tasks.flatMap(\.files).map(\.id)), manager = FileManager.default
        let all = ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).map { ($0, ((try? manager.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date) ?? .distantPast) }
        var sum: Int64 = 0
        for (url, changed) in all.sorted(by: { $0.1 > $1.1 }) {
            let id = url.lastPathComponent
            if url.pathExtension == "tmp" {
                if changed.timeIntervalSinceNow < -24 * 3600 { try? manager.removeItem(at: url) }  // the app was stopped in the middle
            } else if waiting.contains(id) {
                continue
            } else if known.contains(id) {
                sum += ((try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []).reduce(0) { $0 + (size($1) ?? 0) }
                if sum > kept { forget(id) }
            } else {
                forget(id)
            }
        }
    }

    func forgetAll() { try? FileManager.default.removeItem(at: folder) }
}
