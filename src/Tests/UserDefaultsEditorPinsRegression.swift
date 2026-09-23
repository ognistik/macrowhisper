import Foundation

private func assertTrue(_ condition: Bool, _ label: String) {
    guard condition else {
        fputs("FAIL: \(label)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

private func makeDefaults() -> (UserDefaults, String) {
    let suiteName = "com.macrowhisper.editor-pins-regression.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        fputs("FAIL: create isolated UserDefaults suite\n", stderr)
        exit(1)
    }
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

private func savedPinPaths(in defaults: UserDefaults) -> Set<String> {
    Set((defaults.dictionary(forKey: UserDefaultsManager.ConfigKeys.editorPinnedActionsByConfigPath) ?? [:]).keys)
}

private func runUserDefaultsEditorPinsRegression() throws {
    let (emptyDefaults, emptySuite) = makeDefaults()
    defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
    let emptyManager = UserDefaultsManager(userDefaults: emptyDefaults)
    emptyManager.setEditorPinnedActions([], for: "/tmp/macrowhisper-empty-config.json")
    assertTrue(savedPinPaths(in: emptyDefaults).isEmpty, "setting an empty list for a new config does not create a preference entry")
    assertTrue(emptyManager.getEditorPinnedActions(for: "/tmp/macrowhisper-empty-config.json").isEmpty, "reading an empty config returns no pins")
    assertTrue(savedPinPaths(in: emptyDefaults).isEmpty, "reading an empty config does not create a preference entry")
    emptyManager.setEditorPinnedActions([EditorPinnedActionRef(group: .inserts, name: "ignored")], for: "")
    assertTrue(savedPinPaths(in: emptyDefaults).isEmpty, "an empty config path cannot create a preference entry")

    let canonicalRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("macrowhisper-pins-canonical-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: canonicalRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: canonicalRoot) }
    let realConfig = canonicalRoot.appendingPathComponent("real-config.json")
    try Data("{}".utf8).write(to: realConfig)
    let configAlias = canonicalRoot.appendingPathComponent("alias-config.json")
    try FileManager.default.createSymbolicLink(at: configAlias, withDestinationURL: realConfig)

    let (canonicalDefaults, canonicalSuite) = makeDefaults()
    defer { canonicalDefaults.removePersistentDomain(forName: canonicalSuite) }
    let canonicalManager = UserDefaultsManager(userDefaults: canonicalDefaults)
    let canonicalPins = [EditorPinnedActionRef(group: .inserts, name: "canonical")]
    canonicalManager.setEditorPinnedActions(canonicalPins, for: realConfig.path)
    assertTrue(canonicalManager.getEditorPinnedActions(for: configAlias.path) == canonicalPins, "symlink and real paths share canonical pin identity")
    canonicalManager.setEditorPinnedActions([], for: configAlias.path)
    assertTrue(canonicalManager.getEditorPinnedActions(for: realConfig.path).isEmpty, "removing the last pin through an alias clears the canonical entry")
    assertTrue(savedPinPaths(in: canonicalDefaults).isEmpty, "removing the last pin removes the stored path entry")

    let (lruDefaults, lruSuite) = makeDefaults()
    defer { lruDefaults.removePersistentDomain(forName: lruSuite) }
    let lruManager = UserDefaultsManager(userDefaults: lruDefaults)
    let lruRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("macrowhisper-pins-lru-\(UUID().uuidString)", isDirectory: true)
    let paths = (0..<11).map { lruRoot.appendingPathComponent("config-\($0).json").path }
    for index in 0..<10 {
        lruManager.setEditorPinnedActions(
            [EditorPinnedActionRef(group: .inserts, name: "pin-\(index)")],
            for: paths[index]
        )
    }
    // These config files intentionally do not exist; their user preferences
    // remain eligible for LRU retention without filesystem-based cleanup.
    assertTrue(!FileManager.default.fileExists(atPath: paths[0]), "LRU fixture config paths are unavailable")
    _ = lruManager.getEditorPinnedActions(for: paths[0])
    lruManager.setEditorPinnedActions(
        [EditorPinnedActionRef(group: .inserts, name: "pin-10")],
        for: paths[10]
    )
    let lruStoredPaths = savedPinPaths(in: lruDefaults)
    assertTrue(lruStoredPaths.count == 10, "the pin store retains at most ten nonempty config lists")
    assertTrue(lruStoredPaths.contains(UserDefaultsManager.canonicalConfigPath(paths[0])), "reading a config updates its recency")
    assertTrue(!lruStoredPaths.contains(UserDefaultsManager.canonicalConfigPath(paths[1])), "the least recently used config is evicted when an eleventh is added")
    assertTrue(lruStoredPaths.contains(UserDefaultsManager.canonicalConfigPath(paths[10])), "the newly used config is retained")
    assertTrue(lruManager.getEditorPinnedActions(for: paths[0]).first?.name == "pin-0", "unavailable configs retain their pin lists")
    lruManager.setEditorPinnedActions([], for: paths[10])
    assertTrue(!savedPinPaths(in: lruDefaults).contains(UserDefaultsManager.canonicalConfigPath(paths[10])), "clearing a config's last pin removes its entry")

    let (migrationDefaults, migrationSuite) = makeDefaults()
    defer { migrationDefaults.removePersistentDomain(forName: migrationSuite) }
    let migrationRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("macrowhisper-pins-migration-\(UUID().uuidString)", isDirectory: true)
    let activePath = migrationRoot.appendingPathComponent("config-11.json").path
    migrationDefaults.set(activePath, forKey: UserDefaultsManager.ConfigKeys.configPath)
    var legacyValues: [String: Data] = [:]
    for index in 0..<12 {
        let path = migrationRoot.appendingPathComponent("config-\(index).json").path
        let pins = [EditorPinnedActionRef(group: .inserts, name: "legacy-\(index)")]
        legacyValues[path] = try JSONEncoder().encode(pins)
    }
    migrationDefaults.set(legacyValues, forKey: UserDefaultsManager.ConfigKeys.editorPinnedActionsByConfigPath)
    let migrationManager = UserDefaultsManager(userDefaults: migrationDefaults)
    let activePins = migrationManager.getEditorPinnedActions(for: activePath)
    assertTrue(activePins == [EditorPinnedActionRef(group: .inserts, name: "legacy-11")], "legacy migration prioritizes pins for the active configuration")
    let migratedPaths = savedPinPaths(in: migrationDefaults)
    assertTrue(migratedPaths.count == 10, "legacy migration trims the preference store to ten nonempty configs")
    assertTrue(migratedPaths.contains(UserDefaultsManager.canonicalConfigPath(activePath)), "active legacy config survives capacity trimming")
    assertTrue(migratedPaths.allSatisfy { $0.hasPrefix(migrationRoot.path + "/") }, "legacy path keys migrate to canonical identities")
}

@main
struct UserDefaultsEditorPinsRegressionRunner {
    static func main() {
        do {
            try runUserDefaultsEditorPinsRegression()
        } catch {
            fputs("FAIL: editor pin preference regression: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

func logDebug(_ message: String) { _ = message }
func logInfo(_ message: String) { _ = message }
func logWarning(_ message: String) { _ = message }
