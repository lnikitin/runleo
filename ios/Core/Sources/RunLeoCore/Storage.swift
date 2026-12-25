import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The data file. The app, its widgets and its notification actions run in separate processes and all of them edit
/// the file, so every change is made on the latest version of it under a lock.
public final class Storage: @unchecked Sendable {
    private let url: URL, spare: URL, lock: URL
    private let mutex = NSRecursiveLock()
    private let time: (@Sendable () -> Int64)?
    private var cached = Database()
    private var stamp: Stamp?

    private struct Stamp: Equatable { var inode: UInt64, size: Int64, time: Double }

    public convenience init(directory: URL) { self.init(directory: directory, time: nil) }

    /// - Parameter time: the clock of the device in tests
    init(directory: URL, time: (@Sendable () -> Int64)?) {
        self.time = time
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("runleo.json")
        spare = directory.appendingPathComponent("runleo.json.bak")
        lock = directory.appendingPathComponent("runleo.lock")
    }

    public func read() -> Database { locked { load() } }

    /// Runs [body] on the latest data and saves the result if it has changed.
    @discardableResult
    public func edit<T>(_ body: (inout Database) throws -> T) rethrows -> T {
        try locked {
            var db = load()
            db.touched = false
            let result = try body(&db)
            if db.touched { save(db) }
            return result
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        mutex.lock()
        defer { mutex.unlock() }
        let file = open(lock.path, O_CREAT | O_RDWR, 0o600)
        if file >= 0 { _ = flock(file, LOCK_EX) }
        defer { if file >= 0 { _ = flock(file, LOCK_UN); _ = close(file) } }
        return try body()
    }

    private func currentStamp() -> Stamp? {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        #if canImport(Darwin)
        let t = s.st_mtimespec
        #else
        let t = s.st_mtim
        #endif
        return Stamp(inode: UInt64(s.st_ino), size: Int64(s.st_size), time: Double(t.tv_sec) + Double(t.tv_nsec) / 1e9)
    }

    private func load() -> Database {
        let now = currentStamp()
        if now == stamp, now != nil { return cached }
        defer { if let time { cached.time = time } }
        // If the file is damaged (the battery ran out, for example), the previous copy is used.
        for file in [url, spare] {
            if let data = try? Data(contentsOf: file), let db = try? Database(data: data) {
                cached = db
                stamp = now
                return db
            }
        }
        cached = Database()
        stamp = now
        return cached
    }

    private func save(_ db: Database) {
        let temporary = url.appendingPathExtension("tmp")
        do {
            try db.data().write(to: temporary)
            // Without this the file may be empty after the battery has run out.
            let file = open(temporary.path, O_RDONLY)
            if file >= 0 { _ = fsync(file); _ = close(file) }
            try? FileManager.default.removeItem(at: spare)
            try? FileManager.default.linkItem(at: url, to: spare)
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            // The disk is full: keep the change in memory, the next one tries again.
            cached = db
            return
        }
        cached = db
        stamp = currentStamp()
    }
}
