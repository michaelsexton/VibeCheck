import Foundation
import SQLite3

public struct StoreError: LocalizedError {
    let message: String
    public var errorDescription: String? { "Library database: \(message)" }
}

/// SQLite persistence. The app holds the library in memory, so rows are plain JSON, except for the
/// much larger vibe vectors, which are kept apart as raw bytes.
public actor LibraryStore {
    private nonisolated(unsafe) let db: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let status = sqlite3_open(url.path, &handle)
        guard status == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open"
            sqlite3_close(handle)
            throw StoreError(message: message)
        }
        db = handle
        let schema = """
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS folders (path TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS tracks (path TEXT PRIMARY KEY, data BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS vectors (path TEXT PRIMARY KEY, version INTEGER NOT NULL, data BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS vibes (id TEXT PRIMARY KEY, data BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS wanted (id TEXT PRIMARY KEY, data BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, data BLOB NOT NULL, saved REAL NOT NULL);
            """
        guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_close(handle)
            throw StoreError(message: message)
        }
    }

    deinit { sqlite3_close(db) }

    /// Copies a library to where there is none yet, even while another app has it open. Does nothing if
    /// there is nothing to copy, and leaves the original as it is.
    public static func copy(from old: URL, to new: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: new.path) else { return }
        try files.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only a finished copy gets the real name.
        let part = new.appendingPathExtension("part")
        try? files.removeItem(at: part)
        var source: OpaquePointer?
        defer { sqlite3_close(source) }
        guard sqlite3_open(old.path, &source) == SQLITE_OK, sqlite3_busy_timeout(source, 5000) == SQLITE_OK,
              sqlite3_exec(source, "VACUUM INTO '\(part.path.replacingOccurrences(of: "'", with: "''"))'", nil, nil, nil) == SQLITE_OK else {
            throw StoreError(message: source.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open")
        }
        try files.moveItem(at: part, to: new)
    }

    public func folders() throws -> [String] {
        try query("SELECT path FROM folders ORDER BY path") { Self.text($0, 0) }
    }

    public func addFolder(_ path: String) throws { try run("INSERT OR IGNORE INTO folders VALUES (?)", [.text(path)]) }
    public func removeFolder(_ path: String) throws { try run("DELETE FROM folders WHERE path = ?", [.text(path)]) }

    public func tracks() throws -> [Track] {
        try separateVectors()
        let decoder = JSONDecoder()
        // A row that no longer decodes is skipped, and the next scan rebuilds it.
        return try query("SELECT data FROM tracks") { try? decoder.decode(Track.self, from: Self.blob($0, 0)) }
            .compactMap { $0 }
    }

    /// Earlier versions kept each song's vector inside its row.
    private func separateVectors() throws {
        struct Embedded: Decodable { var vibeData: Data?; var vibeVersion: Int? }
        guard try query("PRAGMA user_version", row: { sqlite3_column_int($0, 0) }).first == 0 else { return }
        try transaction {
            // One row at a time: together the vectors could take a lot of memory.
            for path in try query("SELECT path FROM tracks WHERE instr(data, '\"vibeData\"') > 0", row: { Self.text($0, 0) }) {
                guard let row = try query("SELECT data FROM tracks WHERE path = ?", [.text(path)], row: { Self.blob($0, 0) }).first,
                      let old = try? JSONDecoder().decode(Embedded.self, from: row), let vector = old.vibeData, let version = old.vibeVersion,
                      let track = try? JSONDecoder().decode(Track.self, from: row) else { continue }
                try run("INSERT OR REPLACE INTO vectors VALUES (?, ?, ?)", [.text(path), .integer(version), .blob(vector)])
                try run("UPDATE tracks SET data = ? WHERE path = ?", [.blob(JSONEncoder().encode(track)), .text(path)])
            }
            try run("PRAGMA user_version = 1")
        }
    }

    /// Everything the current listener has heard.
    public func vectors(version: Int = VibeListener.version) throws -> VibeVectors {
        var result = VibeVectors()
        let count = try query("SELECT count(*) FROM vectors WHERE version = ?", [.integer(version)]) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        _ = try query("SELECT path, data FROM vectors WHERE version = ? ORDER BY path", [.integer(version)]) { row in
            guard let bytes = sqlite3_column_blob(row, 1) else { return }
            let vector = UnsafeRawBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(row, 1)))
            if result.ids.isEmpty { result.reserve(count, size: vector.count / 4) }
            vector.withMemoryRebound(to: Float.self) { result.append(Self.text(row, 0), $0) }
        }
        return result
    }

    public func save(_ tracks: [Track], vectors: [Track.ID: [Float]] = [:]) throws {
        let encoder = JSONEncoder()
        try transaction {
            for (path, vector) in vectors {
                try run("INSERT OR REPLACE INTO vectors VALUES (?, ?, ?)",
                        [.text(path), .integer(VibeListener.version), .blob(vector.withUnsafeBytes { Data($0) })])
            }
            for track in tracks {
                try run("INSERT OR REPLACE INTO tracks VALUES (?, ?)", [.text(track.path), .blob(encoder.encode(track))])
            }
        }
    }

    /// For tests: stores a song exactly as an earlier version of the app would have.
    func saveRow(path: String, _ data: Data) throws {
        try run("INSERT OR REPLACE INTO tracks VALUES (?, ?)", [.text(path), .blob(data)])
    }

    public func deleteTracks(_ paths: [String]) throws {
        try transaction {
            for path in paths {
                try run("DELETE FROM tracks WHERE path = ?", [.text(path)])
                try run("DELETE FROM vectors WHERE path = ?", [.text(path)])
            }
        }
    }

    public func vibes() throws -> [CustomVibe] {
        try query("SELECT data FROM vibes") { try? JSONDecoder().decode(CustomVibe.self, from: Self.blob($0, 0)) }.compactMap { $0 }
    }

    public func save(_ vibe: CustomVibe) throws {
        try run("INSERT OR REPLACE INTO vibes VALUES (?, ?)", [.text(vibe.id.uuidString), .blob(JSONEncoder().encode(vibe))])
    }

    public func deleteVibe(_ id: CustomVibe.ID) throws { try run("DELETE FROM vibes WHERE id = ?", [.text(id.uuidString)]) }

    /// Newest first.
    public func wanted() throws -> [Wanted] {
        try query("SELECT data FROM wanted") { try? JSONDecoder().decode(Wanted.self, from: Self.blob($0, 0)) }
            .compactMap { $0 }.sorted { $0.added > $1.added }
    }

    public func save(_ wanted: Wanted) throws {
        try run("INSERT OR REPLACE INTO wanted VALUES (?, ?)", [.text(wanted.id), .blob(JSONEncoder().encode(wanted))])
    }

    public func deleteWanted(_ id: Wanted.ID) throws { try run("DELETE FROM wanted WHERE id = ?", [.text(id)]) }

    public func cached<T: Decodable & Sendable>(_ type: T.Type, key: String, maxAge: TimeInterval) throws -> T? {
        try query("SELECT data FROM cache WHERE key = ? AND saved > ?",
                  [.text(key), .real(Date().timeIntervalSince1970 - maxAge)]) {
            try? JSONDecoder().decode(T.self, from: Self.blob($0, 0))
        }.first ?? nil
    }

    public func cache<T: Encodable & Sendable>(_ value: T, key: String) throws {
        try run("INSERT OR REPLACE INTO cache VALUES (?, ?, ?)",
                [.text(key), .blob(JSONEncoder().encode(value)), .real(Date().timeIntervalSince1970)])
    }

    // MARK: - SQLite plumbing

    private enum Value { case text(String), blob(Data), real(Double), integer(Int) }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String { String(cString: sqlite3_column_text(row, column)) }

    private static func blob(_ row: OpaquePointer, _ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(row, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, column)))
    }

    private func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN")
        do {
            try body()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ values: [Value] = []) throws {
        _ = try query(sql, values) { _ in () }
    }

    private func query<T>(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw lastError() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let status = switch value {
            case .text(let s): sqlite3_bind_text(statement, index, s, -1, Self.transient)
            case .real(let d): sqlite3_bind_double(statement, index, d)
            case .integer(let i): sqlite3_bind_int64(statement, index, Int64(i))
            case .blob(let d): d.withUnsafeBytes {
                sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), Self.transient)
            }
            }
            guard status == SQLITE_OK else { throw lastError() }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(row(statement))
            case SQLITE_DONE: return rows
            default: throw lastError()
            }
        }
    }

    private func lastError() -> StoreError { StoreError(message: String(cString: sqlite3_errmsg(db))) }
}
