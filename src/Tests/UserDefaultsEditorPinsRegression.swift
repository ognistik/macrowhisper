import Foundation

private func assertTrue(_ condition: Bool, _ label: String) {
    guard condition else {
        fputs("FAIL: \(label)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

private func fail(_ label: String) -> Never {
    fputs("FAIL: \(label)\n", stderr)
    exit(1)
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
    let (portDefaults, portSuite) = makeDefaults()
    defer { portDefaults.removePersistentDomain(forName: portSuite) }
    let portManager = UserDefaultsManager(userDefaults: portDefaults)
    assertTrue(portManager.getEditorPort() == 49172, "editor port defaults to 49172")
    assertTrue(portManager.getSavedEditorPort() == nil, "default editor port is not stored as a user preference")
    assertTrue(try EditorPortCLICommand.parse(arguments: ["--editor", "port", "52001"]) == .set(52001), "editor port set command parses a decimal port")
    assertTrue(try EditorPortCLICommand.parse(arguments: ["--verbose", "-ep"]) == .get, "editor port get command accepts verbose logging")
    assertTrue(try EditorPortCLICommand.parse(arguments: ["--editor", "port"]) == .get, "editor port subcommand defaults to get")
    assertTrue(try EditorPortCLICommand.parse(arguments: ["--editor", "port", "reset"]) == .reset, "editor port reset command parses")
    for oldFlag in ["--set-editor-port", "--get-editor-port", "--reset-editor-port"] {
        assertTrue(try EditorPortCLICommand.parse(arguments: [oldFlag]) == nil, "removed port flag \(oldFlag) is not recognized")
    }
    assertTrue(EditorPortCLICommand.parsePort("1024") == 1024, "lowest selectable editor port is accepted")
    assertTrue(EditorPortCLICommand.parsePort("65535") == 65535, "highest selectable editor port is accepted")
    assertTrue(EditorPortCLICommand.parsePort("1023") == nil, "privileged editor port is rejected")
    assertTrue(EditorPortCLICommand.parsePort("65536") == nil, "out-of-range editor port is rejected")
    assertTrue(EditorPortCLICommand.parsePort("+49172") == nil, "editor port parser rejects non-decimal syntax")
    assertTrue(EditorPortCLICommand.parsePort("٤٩١٧٢") == nil, "editor port parser rejects non-ASCII digits")
    do {
        _ = try EditorPortCLICommand.parse(arguments: ["--editor", "port", "not-a-port"])
        fail("editor port set command rejects an invalid value")
    } catch EditorPortCLICommand.ParseError.invalidPort {
        print("PASS: editor port set command rejects an invalid value")
    }
    do {
        _ = try EditorPortCLICommand.parse(arguments: ["--editor", "port", "reset", "extra"])
        fail("editor port reset rejects extra arguments")
    } catch EditorPortCLICommand.ParseError.unexpectedArguments {
        print("PASS: editor port reset rejects extra arguments")
    }
    do {
        _ = try EditorPortCLICommand.parse(arguments: ["--editor", "port", "52001", "--editor", "port"])
        fail("editor port parser rejects an ambiguous extra command")
    } catch EditorPortCLICommand.ParseError.unexpectedArguments {
        print("PASS: editor port parser rejects an ambiguous extra command")
    }
    assertTrue(portManager.setEditorPort(52001), "valid editor port preference can be saved")
    assertTrue(!portManager.setEditorPort(0), "port zero cannot be saved as a preference")
    assertTrue(portManager.getSavedEditorPort() == 52001, "saved editor port preference is reported separately")
    assertTrue(portManager.getEditorPort() == 52001, "saved editor port becomes the effective preference")
    portDefaults.set("/tmp/editor-port-regression.json", forKey: UserDefaultsManager.ConfigKeys.configPath)
    portManager.resetEditorPort()
    assertTrue(portManager.getSavedEditorPort() == nil, "reset removes the saved editor port")
    assertTrue(portManager.getEditorPort() == 49172, "reset restores the built-in editor port")
    assertTrue(portDefaults.string(forKey: UserDefaultsManager.ConfigKeys.configPath) == "/tmp/editor-port-regression.json", "editor port preference does not alter the config path")
    portDefaults.set(80, forKey: UserDefaultsManager.ConfigKeys.editorPort)
    assertTrue(portManager.getSavedEditorPort() == nil, "out-of-range stored editor port is ignored")
    assertTrue(portManager.isEditorEnabled(), "editor hosting is enabled when no opt-out is stored")
    portManager.setEditorEnabled(false)
    assertTrue(!portManager.isEditorEnabled(), "disabled editor preference is effective immediately")
    assertTrue(!UserDefaultsManager(userDefaults: portDefaults).isEditorEnabled(), "disabled editor preference survives manager recreation")
    portDefaults.set("/tmp/another-config.json", forKey: UserDefaultsManager.ConfigKeys.configPath)
    assertTrue(!portManager.isEditorEnabled(), "editor opt-out is independent of selected configuration")
    portManager.setEditorEnabled(true)
    assertTrue(portManager.isEditorEnabled(), "enabling restores the default editor availability")
    assertTrue(portDefaults.object(forKey: UserDefaultsManager.ConfigKeys.editorDisabled) == nil, "enabling clears the opt-out key")
    portDefaults.set("invalid", forKey: UserDefaultsManager.ConfigKeys.editorDisabled)
    assertTrue(!portManager.isEditorEnabled(), "malformed opt-out value does not silently open the listener")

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
