import Foundation
import SQLite3

/// Small values by kind and name, each on disk before `set` returns: what is still to send must outlive the app being ended at
/// any moment. SQLite is part of the system.
nonisolated final class SyncStore: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?

    init(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(file.path(percentEncoded: false), &db, flags, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(db, 5000)
        // (readable while the iPad is locked: uploads end then too)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path(percentEncoded: false))
        try run("PRAGMA journal_mode = DELETE", [])
        try run("CREATE TABLE IF NOT EXISTS items (kind TEXT NOT NULL, name TEXT NOT NULL, value BLOB NOT NULL, PRIMARY KEY (kind, name)) WITHOUT ROWID", [])
    }

    deinit { sqlite3_close_v2(db) }

    /// `nil` takes it out.
    func set(_ kind: String, _ name: String, _ value: (some Encodable)?) throws {
        guard let value else { return try run("DELETE FROM items WHERE kind = ? AND name = ?", [.text(kind), .text(name)]) }
        try run("INSERT OR REPLACE INTO items VALUES (?, ?, ?)", [.text(kind), .text(name), .bytes(try JSONEncoder().encode(value))])
    }

    func remove(_ kind: String, _ name: String) throws { try set(kind, name, String?.none) }
    func removeAll(_ kind: String) throws { try run("DELETE FROM items WHERE kind = ?", [.text(kind)]) }

    func get<T: Decodable>(_ kind: String, _ name: String, as type: T.Type = T.self) -> T? {
        var found: T?
        try? run("SELECT name, value FROM items WHERE kind = ? AND name = ?", [.text(kind), .text(name)]) { found = try? JSONDecoder().decode(type, from: $1) }
        return found
    }

    /// Values of an older version of the app that cannot be read are left out.
    func all<T: Decodable>(_ kind: String, as type: T.Type = T.self) -> [String: T] {
        var found: [String: T] = [:]
        try? run("SELECT name, value FROM items WHERE kind = ?", [.text(kind)]) { name, value in found[name] = try? JSONDecoder().decode(type, from: value) }
        return found
    }

    /// All of it as it is now, also when its own file was moved away: SQLite then still reads it, but writes nothing more.
    func copy(to file: URL) throws {
        var all: [(kind: String, name: String, value: Data)] = []
        for kind in try kinds() { try run("SELECT name, value FROM items WHERE kind = ?", [.text(kind)]) { all.append((kind, $0, $1)) } }
        let new = try SyncStore(file)
        try new.together { for item in all { try new.run("INSERT OR REPLACE INTO items VALUES (?, ?, ?)", [.text(item.kind), .text(item.name), .bytes(item.value)]) } }
    }

    private func kinds() throws -> [String] {
        var all: [String] = []
        try run("SELECT DISTINCT kind, kind FROM items", []) { kind, _ in all.append(kind) }
        return all
    }

    /// Several changes at once, all of them or none.
    func together(_ work: () throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        try run("SAVEPOINT together", [])
        do { try work() } catch {
            try? run("ROLLBACK TO together", [])
            try? run("RELEASE together", [])
            throw error
        }
        try run("RELEASE together", [])
    }

    private enum Bound { case text(String), bytes(Data) }

    private func run(_ sql: String, _ values: [Bound], each: ((String, Data) -> Void)? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let bound = switch value {
            case .text(let text): sqlite3_bind_text(statement, Int32(i + 1), text, -1, copied)
            case .bytes(let data): data.withUnsafeBytes { sqlite3_bind_blob64(statement, Int32(i + 1), $0.baseAddress, UInt64($0.count), copied) }
            }
            guard bound == SQLITE_OK else { throw failure() }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return
            case SQLITE_ROW:
                guard let each, let name = sqlite3_column_text(statement, 0) else { continue }
                let count = Int(sqlite3_column_bytes(statement, 1))
                each(String(cString: name), sqlite3_column_blob(statement, 1).map { Data(bytes: $0, count: count) } ?? Data())
            default: throw failure()
            }
        }
    }

    private func failure() -> NSError {
        let why = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "?"
        return NSError(domain: "SyncStore", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: String(localized: "The list of what is to be sent can't be written: \(why)")])
    }
}
