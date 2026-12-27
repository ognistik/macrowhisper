import Foundation
import SQLite3

/// Reads Superwhisper's recording index without creating or modifying it.
enum SuperwhisperImportLookup {
    enum Outcome: Equatable {
        case imported
        case live
        case missing
        case unavailable(String)
    }

    static func lookup(recordingPath: String) -> Outcome {
        let databasePath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/superwhisper/database/superwhisper.sqlite")
            .path
        let outcome = lookup(recordingPath: recordingPath, databasePath: databasePath)
        guard outcome == .imported else { return outcome }

        // History identifies recordings by basename only. A separate watch root
        // can contain an unrelated session with the very same folder name.
        let appFolder = (AppConfiguration.resolvedWatchPathForNewConfiguration() as NSString).expandingTildeInPath
        let recordings = URL(fileURLWithPath: appFolder, isDirectory: true)
            .appendingPathComponent("recordings", isDirectory: true)
        guard matchesRoot(recordingPath: recordingPath, recordings: recordings) else {
            return .unavailable("watch folder differs from Superwhisper history location")
        }
        return .imported
    }

    static func matchesRoot(recordingPath: String, recordings: URL) -> Bool {
        let folder = URL(fileURLWithPath: recordingPath, isDirectory: true)
        let expected = recordings.resolvingSymlinksInPath().appendingPathComponent(folder.lastPathComponent)
        return folder.resolvingSymlinksInPath().path == expected.path
    }

    /// The database path is injectable for isolated fixtures.
    static func lookup(recordingPath: String, databasePath: String) -> Outcome {
        guard !recordingPath.isEmpty, !recordingPath.contains("\0"), !databasePath.contains("\0") else {
            return .unavailable("invalid path")
        }
        let folderName = (recordingPath as NSString).lastPathComponent
        guard !folderName.isEmpty, folderName != "/", folderName != ".", folderName != ".." else {
            return .unavailable("invalid recording folder")
        }
        guard FileManager.default.fileExists(atPath: databasePath) else {
            return .unavailable("database missing")
        }

        var database: OpaquePointer?
        let openResult = sqlite3_open_v2(databasePath, &database, SQLITE_OPEN_READONLY, nil)
        defer { if let database { sqlite3_close(database) } }
        guard openResult == SQLITE_OK, let database else {
            return .unavailable("database open failed (SQLite \(openResult))")
        }
        sqlite3_busy_timeout(database, 0)

        var statement: OpaquePointer?
        let sql = "SELECT kind, fromFile FROM recording WHERE folderName = ? COLLATE BINARY LIMIT 2"
        let prepareResult = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        defer { if let statement { sqlite3_finalize(statement) } }
        guard prepareResult == SQLITE_OK, let statement else {
            return .unavailable("database query or schema unavailable (SQLite \(prepareResult))")
        }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let bindResult = sqlite3_bind_text(statement, 1, folderName, -1, transient)
        guard bindResult == SQLITE_OK else {
            return .unavailable("database parameter binding failed (SQLite \(bindResult))")
        }
        let first = sqlite3_step(statement)
        if first == SQLITE_DONE { return .missing }
        guard first == SQLITE_ROW else {
            return .unavailable("database read failed (SQLite \(first))")
        }

        // Copy values before stepping: SQLite invalidates column pointers on the next step.
        let kind: String?
        if sqlite3_column_type(statement, 0) == SQLITE_TEXT,
           let bytes = sqlite3_column_text(statement, 0) {
            let length = Int(sqlite3_column_bytes(statement, 0))
            kind = String(bytes: UnsafeBufferPointer(start: bytes, count: length), encoding: .utf8)
        } else {
            kind = nil
        }
        let flagType = sqlite3_column_type(statement, 1)
        let flag = sqlite3_column_int64(statement, 1)
        let second = sqlite3_step(statement)
        guard second != SQLITE_ROW else { return .unavailable("multiple matching recordings") }
        guard second == SQLITE_DONE else {
            return .unavailable("database read failed (SQLite \(second))")
        }
        guard kind == "dictation" else { return .unavailable("recording is not a dictation") }
        guard flagType == SQLITE_INTEGER else { return .unavailable("invalid import flag") }
        switch flag {
        case 0: return .live
        case 1: return .imported
        default: return .unavailable("invalid import flag")
        }
    }
}
