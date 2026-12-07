import Foundation
import SQLite3

/// Read-only access to other apps' SQLite databases (Journal, Messages, Mail, Call History).
/// We never open the apps' own files: each read works on a private snapshot copy (database + WAL + SHM),
/// refreshed only when the app's files change. The folders are protected, so MacBridge needs Full Disk Access.
final class SnapshotStore {
    static let shared = SnapshotStore()

    private struct Snap { let dir: URL; let stamp: String }
    private var snaps: [String: Snap] = [:]
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("mac-bridge-\(getpid())", isDirectory: true)

    func open(_ path: String, what: String) throws -> SQLiteDB {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        guard fm.fileExists(atPath: path) else {
            // Inside a protected folder a missing file and a missing permission look alike: tell them apart.
            var dir = url.deletingLastPathComponent()
            while dir.path != "/" && !fm.fileExists(atPath: dir.path) { dir.deleteLastPathComponent() }
            if (try? fm.contentsOfDirectory(atPath: dir.path)) == nil {
                throw BridgeError("\(what) data is in a protected folder that MacBridge cannot read. \(PermissionHint.fullDisk)")
            }
            throw BridgeError("\(what) has no local database on this Mac (\(path)).")
        }
        let parts = ["", "-wal", "-shm"].map { URL(fileURLWithPath: path + $0) }
        let stamp = parts.map { p -> String in
            let a = try? fm.attributesOfItem(atPath: p.path)
            return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0):\(a?[.size] ?? 0)"
        }.joined(separator: "|")
        if let s = snaps[path], s.stamp == stamp, fm.fileExists(atPath: s.dir.appendingPathComponent(url.lastPathComponent).path) {
            return try SQLiteDB(path: s.dir.appendingPathComponent(url.lastPathComponent).path)
        }
        if let old = snaps[path] { try? fm.removeItem(at: old.dir) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for p in parts where fm.fileExists(atPath: p.path) {
            do { try fm.copyItem(at: p, to: dir.appendingPathComponent(p.lastPathComponent)) }
            catch {
                try? fm.removeItem(at: dir)
                throw BridgeError("Could not read \(what)'s database (\(error.localizedDescription)). \(PermissionHint.fullDisk)")
            }
        }
        snaps[path] = Snap(dir: dir, stamp: stamp)
        return try SQLiteDB(path: dir.appendingPathComponent(url.lastPathComponent).path)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
    deinit { cleanUp() }
}

/// Journal's local Core Data store.
final class JournalStore {
    static let shared = JournalStore()
    static let entryTable = "ZJOURNALENTRYMO"

    static let roots = [
        "~/Library/Group Containers/group.com.apple.moments",
        "~/Library/Group Containers/group.com.apple.Journal",
        "~/Library/Containers/com.apple.journal/Data",
    ].map { NSString(string: $0).expandingTildeInPath }

    private var located: String?

    /// All SQLite files under Journal's containers (for diagnostics).
    func allStores() throws -> [URL] {
        var found: [URL] = []
        var anyReadable = false
        for root in Self.roots {
            guard FileManager.default.fileExists(atPath: root), (try? FileManager.default.contentsOfDirectory(atPath: root)) != nil else { continue }
            anyReadable = true
            let en = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true })
            while let u = en?.nextObject() as? URL {
                if u.pathExtension == "sqlite" { found.append(u) }
            }
        }
        if !anyReadable {
            throw BridgeError("Journal's data is in a protected folder that MacBridge cannot read yet. \(PermissionHint.fullDisk)")
        }
        return found.sorted { $0.lastPathComponent == "moments.sqlite" && $1.lastPathComponent != "moments.sqlite" }
    }

    func locate() throws -> URL {
        if let located, FileManager.default.fileExists(atPath: located) { return URL(fileURLWithPath: located) }
        let stores = try allStores()
        for u in stores {
            if let db = try? SnapshotStore.shared.open(u.path, what: "Journal"), (try? db.tableNames().contains(Self.entryTable)) == true {
                located = u.path
                return u
            }
        }
        if stores.isEmpty { throw BridgeError("Journal has no local database on this Mac. Open the Journal app once (and sign in to iCloud if you sync entries).") }
        throw BridgeError("Found Journal databases (\(stores.map(\.lastPathComponent).joined(separator: ", "))) but none has journal entries in a format mac-bridge knows.")
    }

    func database() throws -> SQLiteDB { try SnapshotStore.shared.open(locate().path, what: "Journal") }
    func openSnapshot(of url: URL) throws -> SQLiteDB { try SnapshotStore.shared.open(url.path, what: "Journal") }
}

final class SQLiteDB {
    private var db: OpaquePointer?

    init(path: String) throws {
        // Read-write on our own private copy so SQLite can replay the copied WAL; the app's files are never touched.
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw BridgeError("Could not open the database: \(msg)")
        }
    }
    deinit { sqlite3_close(db) }

    func query(_ sql: String, _ params: [Any] = []) throws -> [JSON] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw BridgeError("Database query failed: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case let s as String: sqlite3_bind_text(stmt, idx, s, -1, transient)
            case let d as Double: sqlite3_bind_double(stmt, idx, d)
            case let n as Int: sqlite3_bind_int64(stmt, idx, Int64(n))
            case let n as Int64: sqlite3_bind_int64(stmt, idx, n)
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        var rows: [JSON] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: JSON = [:]
            for c in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, c))
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(stmt, c))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, c)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(stmt, c))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, c))
                    row[name] = n > 0 ? Data(bytes: sqlite3_column_blob(stmt, c), count: n) : Data()
                default: row[name] = NSNull()
                }
            }
            rows.append(row)
        }
        return rows
    }

    func tableNames() throws -> [String] {
        try query("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").compactMap { $0["name"] as? String }
    }
}
