import Foundation
import SQLite3

private func require(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else {
        fputs("FAIL: \(label)\n", stderr)
        exit(1)
    }
}

private func execute(_ sql: String, on db: OpaquePointer) {
    require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "fixture SQL: \(sql)")
}

private func isUnavailable(_ outcome: SuperwhisperImportLookup.Outcome) -> Bool {
    if case .unavailable = outcome { return true }
    return false
}

@main
struct SuperwhisperImportLookupRegression {
    static func main() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("import-lookup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("100", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        require(SuperwhisperImportLookup.matchesRoot(recordingPath: folder.path, recordings: root), "actual root matches")
        require(!SuperwhisperImportLookup.matchesRoot(recordingPath: folder.path, recordings: root.appendingPathComponent("other")), "same name in a different root is excluded")
        let path = root.appendingPathComponent("fixture.sqlite").path
        func lookup(_ folder: String) -> SuperwhisperImportLookup.Outcome {
            SuperwhisperImportLookup.lookup(recordingPath: "/recordings/\(folder)", databasePath: path)
        }
        require(isUnavailable(lookup("missing")), "missing database is unavailable")
        require(!FileManager.default.fileExists(atPath: path), "lookup never creates database")
        require(isUnavailable(SuperwhisperImportLookup.lookup(recordingPath: "", databasePath: path)), "empty path")

        var handle: OpaquePointer?
        require(sqlite3_open(path, &handle) == SQLITE_OK, "open fixture")
        guard let db = handle else { fatalError("missing fixture handle") }
        defer { sqlite3_close(db) }
        require(isUnavailable(lookup("missing")), "missing schema is unavailable")
        // No affinity on fromFile lets the fixture exercise invalid SQLite types.
        execute("CREATE TABLE recording (folderName TEXT COLLATE NOCASE, kind TEXT, fromFile)", on: db)
        execute("CREATE INDEX idx_folder ON recording(folderName)", on: db)
        execute("""
            INSERT INTO recording VALUES
              ('100', 'dictation', 1), ('101', 'dictation', 0),
              ('quote''name', 'dictation', 1), ('Case', 'dictation', 1),
              ('meeting', 'meeting', 1), ('null', 'dictation', NULL),
              ('text', 'dictation', '1'), ('real', 'dictation', 1.5),
              ('invalid', 'dictation', 2), ('duplicate', 'dictation', 1),
              ('duplicate', 'dictation', 0)
            """, on: db)
        require(lookup("100") == .imported, "integer one is imported")
        require(lookup("101") == .live, "integer zero is live")
        require(lookup("quote'name") == .imported, "bound quote in folder name")
        require(lookup("x' OR 1=1 --") == .missing, "folder name cannot change query")
        require(lookup("case") == .missing, "folder matching is case sensitive")
        require(lookup("Case") == .imported, "exact case matches")
        require(lookup("absent") == .missing, "no matching recording")
        for folder in ["meeting", "null", "text", "real", "invalid", "duplicate"] {
            require(isUnavailable(lookup(folder)), "reject \(folder)")
        }
        execute("BEGIN EXCLUSIVE", on: db)
        require(isUnavailable(lookup("100")), "locked database returns promptly")
        execute("ROLLBACK", on: db)
        require(lookup("100") == .imported, "lookup recovers after lock")
        print("PASS: Superwhisper import lookup")
    }
}
