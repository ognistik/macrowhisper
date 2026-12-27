import Foundation

private func fail(_ label: String, details: String = "") -> Never {
    let suffix = details.isEmpty ? "" : "\n\(details)"
    fputs("FAIL: \(label)\(suffix)\n", stderr)
    exit(1)
}

private func assertTrue(_ condition: Bool, _ label: String, details: String = "") {
    guard condition else { fail(label, details: details) }
    print("PASS: \(label)")
}

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    guard actual == expected else {
        fail(label, details: "expected: \(expected)\nactual:   \(actual)")
    }
    print("PASS: \(label)")
}

private func makeTemporaryRoot() throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("macrowhisper-configuration-transaction-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private let validConfigurationJSON = """
{
  "configVersion": 3,
  "defaults": {
    "activeAction": "autoPaste",
    "clipboardAttachmentMarkers": false,
    "clipboardAttachmentsPaste": false,
    "clipboardAttachmentsPasteDelay": 0.3,
    "clipboardContextMarkers": false,
    "watch": "/tmp/macrowhisper-transaction-watch"
  },
  "inserts": {
    "autoPaste": {
      "action": "Value 1.23456",
      "clipboardAttachmentMarkers": null,
      "clipboardAttachmentsPaste": null,
      "clipboardAttachmentsPasteDelay": null,
      "clipboardContextMarkers": null,
      "triggerLogic": "or"
    }
  }
}
"""

private func write(_ json: String, to path: URL) throws {
    try Data(json.utf8).write(to: path, options: .atomic)
}

private func write(_ config: AppConfiguration, to path: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(config).write(to: path, options: .atomic)
}

private func encoded(_ config: AppConfiguration) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(config)
}

private func readConfig(at path: URL) throws -> AppConfiguration {
    try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: path))
}

private func pumpMainQueue(for seconds: TimeInterval = 0.12) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

private func rejectionCode(_ result: ConfigurationTransactionResult) -> ConfigurationTransactionErrorCode? {
    guard case .rejected(let error) = result else { return nil }
    return error.code
}

private struct InjectedWriteFailure: Error, LocalizedError {
    var errorDescription: String? { "injected temporary write failure" }
}

private func testMigrationBackupSafety(in root: URL) throws {
    let files = FileManager.default
    let legacy = #"{"configVersion":1,"defaults":{"watch":"/tmp/test-watch","activeAction":"paste","icon":".none"},"inserts":{"paste":{"action":"first\nsecond"}}}"#
    let original = Data(legacy.utf8)

    let linkedTarget = root.appendingPathComponent("migration-target.json")
    let linkedConfig = root.appendingPathComponent("migration-link.json")
    try original.write(to: linkedTarget)
    try files.createSymbolicLink(atPath: linkedConfig.path, withDestinationPath: linkedTarget.path)
    let linkedManager = ConfigurationManager(configPath: linkedConfig.path)
    assertEqual(linkedManager.migrateConfigurationIfNeeded(), .migrated, "migration follows a config symlink")
    assertEqual(try files.destinationOfSymbolicLink(atPath: linkedConfig.path), linkedTarget.path, "migration retains the config symlink")
    assertEqual(try Data(contentsOf: URL(fileURLWithPath: linkedTarget.path + ".backup.pre-v2")), original, "pre-v2 backup preserves original target bytes")
    let intermediate = try readConfig(at: URL(fileURLWithPath: linkedTarget.path + ".backup.pre-v3"))
    assertEqual(intermediate.configVersion, 2, "intermediate snapshot has version 2")
    assertEqual(intermediate.defaults.icon, "", "intermediate snapshot applies v2 sentinel normalization")
    assertEqual(intermediate.inserts["paste"]?.action, "first\nsecond", "intermediate snapshot preserves raw v2 newlines")
    assertTrue(!files.fileExists(atPath: linkedConfig.path + ".backup.pre-v2"), "backups are beside the resolved target")
    let migratedBytes = try Data(contentsOf: linkedTarget)
    assertEqual(linkedManager.migrateConfigurationIfNeeded(), .alreadyCurrent, "repeat migration is a no-op")
    assertEqual(try Data(contentsOf: linkedTarget), migratedBytes, "repeat migration does not rewrite the configuration")

    let v2Path = root.appendingPathComponent("backup-v2.json")
    let v2Data = Data(#"{"configVersion":2,"defaults":{"watch":"/tmp/test-watch","activeAction":"paste"},"inserts":{"paste":{"action":"hello"}}}"#.utf8)
    try v2Data.write(to: v2Path)
    let v2Manager = ConfigurationManager(configPath: v2Path.path)
    assertEqual(v2Manager.migrateConfigurationIfNeeded(), .migrated, "v2 migration succeeds")
    assertEqual(try Data(contentsOf: URL(fileURLWithPath: v2Path.path + ".backup.pre-v3")), v2Data, "v2 migration backs up the original bytes")
    assertTrue(!files.fileExists(atPath: v2Path.path + ".backup.pre-v2"), "v2 migration creates no pre-v2 backup")

    let retryPath = root.appendingPathComponent("backup-retry.json")
    try original.write(to: retryPath)
    let existingBackup = URL(fileURLWithPath: retryPath.path + ".backup.pre-v2")
    try original.write(to: existingBackup)
    let retryManager = ConfigurationManager(configPath: retryPath.path)
    assertEqual(retryManager.migrateConfigurationIfNeeded(), .migrated, "matching immutable backup can be reused")
    assertEqual(try Data(contentsOf: existingBackup), original, "matching backup remains intact")

    for kind in ["different", "symlink", "dangling", "directory"] {
        let path = root.appendingPathComponent("blocked-\(kind).json")
        let backup = path.path + ".backup.pre-v2"
        let sentinel = root.appendingPathComponent("sentinel-\(kind)")
        let sentinelData = Data("keep existing backup target".utf8)
        try original.write(to: path)
        switch kind {
        case "different":
            try sentinelData.write(to: URL(fileURLWithPath: backup))
        case "symlink":
            try sentinelData.write(to: sentinel)
            try files.createSymbolicLink(atPath: backup, withDestinationPath: sentinel.path)
        case "dangling":
            try files.createSymbolicLink(atPath: backup, withDestinationPath: sentinel.path)
        default:
            try files.createDirectory(atPath: backup, withIntermediateDirectories: false)
        }
        let blocked = ConfigurationManager(configPath: path.path)
        assertEqual(blocked.migrateConfigurationIfNeeded(), .failed, "\(kind) backup target prevents migration")
        assertEqual(try Data(contentsOf: path), original, "\(kind) backup target leaves the source intact")
        if kind == "different" {
            assertEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), sentinelData, "existing backup is never overwritten")
        } else if kind == "symlink" || kind == "dangling" {
            assertEqual(try files.destinationOfSymbolicLink(atPath: backup), sentinel.path, "\(kind) backup link is retained")
            if kind == "symlink" {
                assertEqual(try Data(contentsOf: sentinel), sentinelData, "backup link destination is untouched")
            } else {
                assertTrue(!files.fileExists(atPath: sentinel.path), "dangling backup destination remains absent")
            }
        }
    }

#if CONFIGURATION_TRANSACTION_TESTING
    let racingPath = root.appendingPathComponent("migration-race.json")
    let external = Data("external update".utf8)
    try original.write(to: racingPath)
    let racingManager = ConfigurationManager(configPath: racingPath.path)
    ConfigurationManager.migrationAfterBackupHook = {
        try? external.write(to: racingPath, options: .atomic)
    }
    let racingResult = racingManager.migrateConfigurationIfNeeded()
    ConfigurationManager.migrationAfterBackupHook = nil
    assertEqual(racingResult, .failed, "external changes after backup reject migration")
    assertEqual(try Data(contentsOf: racingPath), external, "external changes survive migration")

    let changedBackupPath = root.appendingPathComponent("backup-race.json")
    try original.write(to: changedBackupPath)
    let changedBackupManager = ConfigurationManager(configPath: changedBackupPath.path)
    ConfigurationManager.migrationAfterBackupHook = {
        try? external.write(to: URL(fileURLWithPath: changedBackupPath.path + ".backup.pre-v3"), options: .atomic)
    }
    let changedBackupResult = changedBackupManager.migrateConfigurationIfNeeded()
    ConfigurationManager.migrationAfterBackupHook = nil
    assertEqual(changedBackupResult, .failed, "changed backup rejects migration")
    assertEqual(try Data(contentsOf: changedBackupPath), original, "changed backup leaves the source intact")

    let retargetA = root.appendingPathComponent("migration-retarget-a.json")
    let retargetB = root.appendingPathComponent("migration-retarget-b.json")
    let retargetLink = root.appendingPathComponent("migration-retarget-link.json")
    try original.write(to: retargetA)
    try original.write(to: retargetB)
    try files.createSymbolicLink(atPath: retargetLink.path, withDestinationPath: retargetA.path)
    let retargetManager = ConfigurationManager(configPath: retargetLink.path)
    ConfigurationManager.migrationAfterBackupHook = {
        try? files.removeItem(at: retargetLink)
        try? files.createSymbolicLink(atPath: retargetLink.path, withDestinationPath: retargetB.path)
    }
    let retargetResult = retargetManager.migrateConfigurationIfNeeded()
    ConfigurationManager.migrationAfterBackupHook = nil
    assertEqual(retargetResult, .failed, "symlink retarget after backup rejects migration")
    assertEqual(try Data(contentsOf: retargetA), original, "previous symlink target remains unchanged")
    assertEqual(try Data(contentsOf: retargetB), original, "new symlink target remains unchanged")
#endif
}

private func runConfigurationTransactionRegressionTests() throws {
    let root = try makeTemporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try testMigrationBackupSafety(in: root)

    let path = root.appendingPathComponent("config.json")
    try write(validConfigurationJSON, to: path)
    let manager = ConfigurationManager(configPath: path.path)
    var callbackReasons: [String?] = []
    manager.onConfigChanged = { callbackReasons.append($0) }

    let initial = manager.configurationSnapshot()
    assertTrue(initial.diskIsValid, "valid configuration snapshot reports valid disk")
    assertTrue(!initial.isLegacyOnDisk, "current configuration snapshot is writable")
    assertEqual(initial.diskIssues.count, 0, "valid snapshot has no disk issues")
    assertEqual(initial.config.inserts["autoPaste"]?.action, "Value 1.23456", "payload decimal text survives initial load")

    let currentBytesBeforeMigrationCheck = try Data(contentsOf: path)
    assertEqual(
        manager.migrateConfigurationIfNeeded(),
        .alreadyCurrent,
        "current configuration needs no migration"
    )
    assertEqual(
        try Data(contentsOf: path),
        currentBytesBeforeMigrationCheck,
        "current configuration remains byte-for-byte unchanged"
    )
    assertTrue(
        !FileManager.default.fileExists(atPath: path.path + ".backup.pre-v3"),
        "current configuration creates no migration backup"
    )
    assertTrue(
        !FileManager.default.fileExists(atPath: path.path + ".macrowhisper-backup"),
        "current configuration creates no rolling backup"
    )

    // A current file with all the settings may still have the previous updater's
    // appended clipboard fields. Sort the existing bytes without re-encoding values.
    let appendedPath = root.appendingPathComponent("appended.json")
    let appended = #"""
    {"configVersion":3,"defaults":{
      "watch" : "/tmp/macrowhisper-transaction-watch",
      "clipboardAttachmentMarkers":false,
      "clipboardContextMarkers":null,
      "clipboardAttachmentsPaste":true,
      "clipboardAttachmentsPasteDelay":0.3000
    },"inserts":{"test":{"action":"Hello","simEsc":true,"clipboardContextMarkers":null,"clipboardAttachmentsPaste":false,"clipboardAttachmentsPasteDelay":0,"clipboardAttachmentMarkers":true}}}
    """#
    let sorted = #"""
    {"configVersion":3,"defaults":{
      "clipboardAttachmentMarkers":false,
      "clipboardAttachmentsPaste":true,
      "clipboardAttachmentsPasteDelay":0.3000,
      "clipboardContextMarkers":null,
      "watch" : "/tmp/macrowhisper-transaction-watch"
    },"inserts":{"test":{"action":"Hello","clipboardAttachmentMarkers":true,"clipboardAttachmentsPaste":false,"clipboardAttachmentsPasteDelay":0,"clipboardContextMarkers":null,"simEsc":true}}}
    """#
    try write(appended, to: appendedPath)
    let appendedManager = ConfigurationManager(configPath: appendedPath.path)
    assertEqual(appendedManager.migrateConfigurationIfNeeded(), .migrated, "previously appended settings move into order")
    assertEqual(try Data(contentsOf: appendedPath), Data(sorted.utf8), "sorting retains formatting and exact values")
    assertEqual(appendedManager.migrateConfigurationIfNeeded(), .alreadyCurrent, "sorted update is idempotent")

    let sparsePath = root.appendingPathComponent("sparse.json")
    let sparse = """
    {"configVersion":3,"defaults":{"autoUpdateConfig":false,"clipboardAttachmentMarkers":true},
     "inserts":{"example":{"action":"Keep 1.23456","clipboardContextMarkers":null}}}
    """
    try write(sparse, to: sparsePath)
    let sparseManager = ConfigurationManager(configPath: path.path)
    assertTrue(sparseManager.switchConfigPath(to: sparsePath.path), "switch to manually managed configuration")
    assertEqual(try Data(contentsOf: sparsePath), Data(sparse.utf8), "manual switch skips marker update")
    assertEqual(sparseManager.migrateConfigurationIfNeeded(), .migrated, "explicit update adds marker fields")
    let updatedData = try Data(contentsOf: sparsePath)
    let expectedSparse = """
    {"configVersion":3,"defaults":{"autoUpdateConfig":false,"clipboardAttachmentMarkers":true,"clipboardAttachmentsPaste":false,"clipboardAttachmentsPasteDelay":0.3,"clipboardContextMarkers":false},
     "inserts":{"example":{"action":"Keep 1.23456","clipboardAttachmentMarkers":null,"clipboardAttachmentsPaste":null,"clipboardAttachmentsPasteDelay":null,"clipboardContextMarkers":null}}}
    """
    assertEqual(updatedData, Data(expectedSparse.utf8), "missing settings are added alphabetically in compact objects")
    let updatedRoot = try JSONSerialization.jsonObject(with: updatedData) as! [String: Any]
    let updatedDefaults = updatedRoot["defaults"] as! [String: Any]
    let updatedInsert = (updatedRoot["inserts"] as! [String: [String: Any]])["example"]!
    assertEqual(updatedDefaults["clipboardAttachmentMarkers"] as? Bool, true, "existing marker value preserved")
    assertEqual(updatedDefaults["clipboardContextMarkers"] as? Bool, false, "new marker default disabled")
    assertEqual(updatedDefaults["clipboardAttachmentsPaste"] as? Bool, false, "new paste default disabled")
    assertEqual(updatedDefaults["clipboardAttachmentsPasteDelay"] as? Double, 0.3, "new paste delay defaults to 0.3 seconds")
    assertTrue(updatedInsert["clipboardAttachmentsPaste"] is NSNull && updatedInsert["clipboardAttachmentsPasteDelay"] is NSNull,
               "new insert paste settings inherit defaults")
    assertTrue(updatedInsert["clipboardAttachmentMarkers"] is NSNull && updatedInsert["clipboardContextMarkers"] is NSNull,
               "missing and explicit null action overrides inherit")
    assertEqual(updatedInsert.count, 5, "unrelated fields remain absent")
    assertTrue(!FileManager.default.fileExists(atPath: sparsePath.path + ".backup.pre-markers"),
               "marker update creates no backup")
    assertEqual(sparseManager.migrateConfigurationIfNeeded(), .alreadyCurrent, "marker update runs once")
    assertEqual(try Data(contentsOf: sparsePath), updatedData, "second marker update leaves bytes untouched")
    let automaticPath = root.appendingPathComponent("automatic.json")
    try write(sparse.replacingOccurrences(of: "false", with: "true"), to: automaticPath)
    assertTrue(sparseManager.switchConfigPath(to: automaticPath.path), "switch with automatic marker update")
    assertTrue(try Data(contentsOf: automaticPath).count > sparse.utf8.count, "automatic switch adds missing keys")
    assertTrue(!FileManager.default.fileExists(atPath: automaticPath.path + ".backup.pre-markers"),
               "automatic switch creates no marker backup")

    let aliasPath = root.appendingPathComponent("alias.json")
    try write(#"{"configVersion":3,"defaults":{"noNoti":true}}"#, to: aliasPath)
    let aliasManager = ConfigurationManager(configPath: aliasPath.path)
    assertEqual(aliasManager.migrateConfigurationIfNeeded(), .migrated, "current alias normalized")
    assertTrue(!FileManager.default.fileExists(atPath: aliasPath.path + ".backup.pre-v3"),
               "same-version alias cleanup creates no version backup")

    let numericEdit = ConfigurationEdit(
        path: ["defaults", "actionDelay"],
        operation: .set,
        value: .number(1.23456)
    )
    let firstCommit = manager.applyConfigurationEdits(
        [numericEdit],
        expectedRevision: initial.revision,
        reason: "transaction-test"
    )
    guard case .committed(let committed) = firstCommit else {
        fail("valid transaction commits", details: String(describing: rejectionCode(firstCommit)))
    }
    assertEqual(committed.config.defaults.actionDelay, 1.23456, "numeric edit keeps its value")
    let committedOnDisk = try readConfig(at: path)
    assertEqual(committedOnDisk.defaults.actionDelay, 1.23456, "numeric edit is persisted")
    assertEqual(committedOnDisk.inserts["autoPaste"]?.action, "Value 1.23456", "numeric serialization does not round payload strings")
    assertTrue(
        !FileManager.default.fileExists(atPath: path.path + ".macrowhisper-backup"),
        "ordinary writes create no rolling backup"
    )
    pumpMainQueue()
    assertEqual(callbackReasons.filter { $0 == "transaction-test" }.count, 1, "successful transaction publishes one callback")

    let watcherBeforeReload = ConfigChangeWatcher.latest
    let callbackCountBeforeReload = callbackReasons.count
    assertTrue(manager.reloadConfiguration(), "explicit reload succeeds for an unchanged valid file")
    pumpMainQueue()
    assertEqual(callbackReasons.count, callbackCountBeforeReload + 1, "explicit reload publishes one callback")
    assertEqual(callbackReasons.last ?? nil, "configFileChanged", "explicit reload uses the config change callback reason")
    assertTrue(ConfigChangeWatcher.latest !== watcherBeforeReload, "explicit reload re-arms the watcher")

    // Scalar edits preserve the JSON value domain used by the editor: false,
    // zero, an explicit empty string, and remove are all distinct operations.
    func commitScalar(_ edit: ConfigurationEdit, _ label: String, _ snapshot: inout ConfigurationSnapshot) {
        let result = manager.applyConfigurationEdits(
            [edit],
            expectedRevision: snapshot.revision,
            reason: "scalar-test"
        )
        guard case .committed(let committed) = result else {
            fail(label, details: String(describing: rejectionCode(result)))
        }
        snapshot = committed
        assertTrue(true, label)
    }

    var scalarSnapshot = manager.configurationSnapshot()
    commitScalar(
        ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(false)),
        "explicit false edit commits",
        &scalarSnapshot
    )
    commitScalar(
        ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(0)),
        "explicit zero edit commits",
        &scalarSnapshot
    )
    commitScalar(
        ConfigurationEdit(path: ["defaults", "icon"], operation: .set, value: .string("")),
        "explicit empty string edit commits",
        &scalarSnapshot
    )
    commitScalar(
        ConfigurationEdit(path: ["defaults", "icon"], operation: .set, value: .string("temporary-icon")),
        "set value before remove commits",
        &scalarSnapshot
    )
    commitScalar(
        ConfigurationEdit(path: ["defaults", "icon"], operation: .remove),
        "remove edit commits",
        &scalarSnapshot
    )
    let scalarOnDisk = try readConfig(at: path)
    assertTrue(!scalarOnDisk.defaults.muteNotifications, "false edit remains false on disk")
    assertEqual(scalarOnDisk.defaults.actionDelay, 0, "zero edit remains zero on disk")
    assertTrue(scalarOnDisk.defaults.icon == nil, "remove edit restores nil semantics")
    pumpMainQueue()

    let markerPath = root.appendingPathComponent("marker-editor.json")
    try write(validConfigurationJSON, to: markerPath)
    let markerManager = ConfigurationManager(configPath: markerPath.path)
    let markerEdits = ["clipboardAttachmentMarkers", "clipboardContextMarkers"].flatMap { field in
        [
            ConfigurationEdit(path: ["defaults", field], operation: .set, value: .boolean(true)),
            ConfigurationEdit(path: ["inserts", "autoPaste", field], operation: .set, value: .boolean(false))
        ]
    }
    let markerWrite = markerManager.applyConfigurationEdits(
        markerEdits, expectedRevision: markerManager.configurationSnapshot().revision
    )
    guard case .committed = markerWrite else { fail("marker edits commit") }
    let markers = try readConfig(at: markerPath)
    assertTrue(markers.defaults.clipboardAttachmentMarkers && markers.defaults.clipboardContextMarkers,
               "editor persists marker defaults")
    assertEqual(markers.inserts["autoPaste"]?.clipboardAttachmentMarkers, false, "attachment marker override persists")
    assertEqual(markers.inserts["autoPaste"]?.clipboardContextMarkers, false, "context marker override persists")

    let pasteWrite = markerManager.applyConfigurationEdits([
        ConfigurationEdit(path: ["defaults", "clipboardAttachmentsPaste"], operation: .set, value: .boolean(true)),
        ConfigurationEdit(path: ["defaults", "clipboardAttachmentsPasteDelay"], operation: .set, value: .number(0.6)),
        ConfigurationEdit(path: ["inserts", "autoPaste", "clipboardAttachmentsPaste"], operation: .set, value: .boolean(false)),
        ConfigurationEdit(path: ["inserts", "autoPaste", "clipboardAttachmentsPasteDelay"], operation: .set, value: .number(0))
    ], expectedRevision: markerManager.configurationSnapshot().revision)
    guard case .committed = pasteWrite else { fail("attachment paste edits commit") }
    let pasteConfig = try readConfig(at: markerPath)
    assertTrue(pasteConfig.defaults.clipboardAttachmentsPaste, "paste default persists")
    assertEqual(pasteConfig.defaults.clipboardAttachmentsPasteDelay, 0.6, "paste delay default persists")
    assertEqual(pasteConfig.inserts["autoPaste"]?.clipboardAttachmentsPaste, false, "paste override persists")
    assertEqual(pasteConfig.inserts["autoPaste"]?.clipboardAttachmentsPasteDelay, 0, "zero paste delay persists")
    let pasteRevision = markerManager.configurationSnapshot().revision
    let invalidPasteDelay = markerManager.applyConfigurationEdits([
        ConfigurationEdit(path: ["defaults", "clipboardAttachmentsPasteDelay"], operation: .set, value: .number(-0.1))
    ], expectedRevision: pasteRevision)
    assertEqual(rejectionCode(invalidPasteDelay), .outOfRange, "negative paste delay is rejected")
    let invalidPasteType = markerManager.applyConfigurationEdits([
        ConfigurationEdit(path: ["inserts", "autoPaste", "clipboardAttachmentsPaste"], operation: .set, value: .number(1))
    ], expectedRevision: pasteRevision)
    assertEqual(rejectionCode(invalidPasteType), .typeMismatch, "numeric paste switch is rejected")
    let invalidDelayType = markerManager.applyConfigurationEdits([
        ConfigurationEdit(path: ["inserts", "autoPaste", "clipboardAttachmentsPasteDelay"], operation: .set, value: .boolean(false))
    ], expectedRevision: pasteRevision)
    assertEqual(rejectionCode(invalidDelayType), .typeMismatch, "boolean paste delay is rejected")
    let invalidPasteSection = markerManager.applyConfigurationEdits([
        ConfigurationEdit(path: ["urls", "search", "clipboardAttachmentsPaste"], operation: .set, value: .boolean(true))
    ], expectedRevision: pasteRevision)
    assertEqual(rejectionCode(invalidPasteSection), .invalidPath, "paste overrides are insert only")
    let inheritedPaste = markerManager.applyConfigurationEdits([
        ConfigurationEdit(path: ["inserts", "autoPaste", "clipboardAttachmentsPaste"], operation: .set, value: .null),
        ConfigurationEdit(path: ["inserts", "autoPaste", "clipboardAttachmentsPasteDelay"], operation: .set, value: .null)
    ], expectedRevision: pasteRevision)
    guard case .committed = inheritedPaste else { fail("nullable paste overrides commit") }
    assertTrue(try readConfig(at: markerPath).inserts["autoPaste"]?.clipboardAttachmentsPaste == nil &&
               readConfig(at: markerPath).inserts["autoPaste"]?.clipboardAttachmentsPasteDelay == nil,
               "null paste overrides inherit")
    let pasteNullDefaults = markerManager.applyConfigurationEdits([
        ConfigurationEdit(path: ["defaults", "clipboardAttachmentsPaste"], operation: .set, value: .null),
        ConfigurationEdit(path: ["defaults", "clipboardAttachmentsPasteDelay"], operation: .set, value: .null)
    ], expectedRevision: markerManager.configurationSnapshot().revision)
    guard case .committed = pasteNullDefaults else { fail("nullable paste defaults commit") }
    let fallbackPaste = try readConfig(at: markerPath).defaults
    assertTrue(!fallbackPaste.clipboardAttachmentsPaste && fallbackPaste.clipboardAttachmentsPasteDelay == 0.3,
               "null paste defaults use built-in values")

    // URL templates are persisted as configured. Placeholder values are
    // escaped later by the URL execution pipeline, not by editor transactions.
    let urlPath = root.appendingPathComponent("url-editor.json")
    try write(validConfigurationJSON, to: urlPath)
    let urlManager = ConfigurationManager(configPath: urlPath.path)
    let urlTemplate = "myapp://search?q=already%20encoded&term={{swResult}}&literal=\\n"
    let urlCreate = urlManager.applyConfigurationEdits(
        [ConfigurationEdit(
            path: ["urls", "search"],
            operation: .set,
            value: .object([
                "action": .string(urlTemplate),
                "openWith": .string(""),
                "openBackground": .boolean(false),
                "inputCondition": .string("!action")
            ])
        )],
        expectedRevision: urlManager.configurationSnapshot().revision
    )
    guard case .committed(let urlCreated) = urlCreate else {
        fail("URL action creation commits", details: String(describing: rejectionCode(urlCreate)))
    }
    assertEqual(urlCreated.config.urls["search"]?.action, urlTemplate, "URL transaction keeps static template and percent signs")
    assertEqual(try readConfig(at: urlPath).urls["search"]?.action, urlTemplate, "URL template round trips through JSON")
    assertEqual(try readConfig(at: urlPath).urls["search"]?.openWith, "", "empty URL app choice stays explicit")
    assertEqual(try readConfig(at: urlPath).urls["search"]?.openBackground, false, "explicit foreground choice stays false")

    let urlInvalidCondition = urlManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["urls", "search", "inputCondition"], operation: .set, value: .string("simReturn"))],
        expectedRevision: urlCreated.revision
    )
    assertEqual(rejectionCode(urlInvalidCondition), .validationFailed, "URL conditions reject Insert-only tokens")
    let urlInvalidField = urlManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["urls", "search", "simReturn"], operation: .set, value: .boolean(true))],
        expectedRevision: urlCreated.revision
    )
    assertEqual(rejectionCode(urlInvalidField), .invalidPath, "URL actions reject Insert-only fields")

    let urlNoop = urlManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["urls", "search", "action"], operation: .set, value: .string(".none"))],
        expectedRevision: urlCreated.revision
    )
    guard case .committed(let urlNoopSaved) = urlNoop else {
        fail("URL no-op template commits", details: String(describing: rejectionCode(urlNoop)))
    }
    assertEqual(urlNoopSaved.config.urls["search"]?.action, ".none", "URL no-op sentinel stays distinct from empty payload")
    assertEqual(urlNoopSaved.config.urls["search"]?.inputCondition, "!action", "URL no-op retains stored conditions for later custom payload")
    assertEqual(try readConfig(at: urlPath).urls["search"]?.action, ".none", "URL no-op sentinel round trips through JSON")

    let urlWithRawReplacementLineBreak = "myapp://open?static=\\n&q={{swResult||x||before\nafter}}"
    let urlNewlineWrite = urlManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["urls", "search", "action"], operation: .set, value: .string(urlWithRawReplacementLineBreak))],
        expectedRevision: urlNoopSaved.revision
    )
    guard case .committed(let urlNewlineSaved) = urlNewlineWrite else {
        fail("URL replacement newline edit commits", details: String(describing: rejectionCode(urlNewlineWrite)))
    }
    let canonicalURL = "myapp://open?static=\\n&q={{swResult||x||before\\nafter}}"
    assertEqual(urlNewlineSaved.config.urls["search"]?.action, canonicalURL, "v3 URL write canonicalizes only placeholder replacement LF")
    assertEqual(try readConfig(at: urlPath).urls["search"]?.action, canonicalURL, "v3 URL replacement token round trips through JSON")

    // A write failure occurs before the temporary file is published. Runtime,
    // revision, bytes, and callbacks must all remain unchanged.
#if CONFIGURATION_TRANSACTION_TESTING
    let failedWriteBase = manager.configurationSnapshot()
    let failedWriteBytes = try Data(contentsOf: path)
#if CONFIGURATION_TRANSACTION_TESTING
    ConfigurationManager.transactionBeforeTemporaryWriteHook = { _, _ in
        throw InjectedWriteFailure()
    }
#endif
    let callbackCountBeforeFailedWrite = callbackReasons.count
    let failedWriteResult = manager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(2.5))],
        expectedRevision: failedWriteBase.revision,
        reason: "failed-write-test"
    )
#if CONFIGURATION_TRANSACTION_TESTING
    ConfigurationManager.transactionBeforeTemporaryWriteHook = nil
#endif
    assertEqual(rejectionCode(failedWriteResult), .persistenceFailed, "failed mutation write is rejected")
    assertEqual(manager.configurationSnapshot().revision, failedWriteBase.revision, "failed write does not advance revision")
    assertEqual(manager.config.defaults.actionDelay, failedWriteBase.config.defaults.actionDelay, "failed write does not publish runtime state")
    assertEqual(try Data(contentsOf: path), failedWriteBytes, "failed write leaves configuration bytes unchanged")
    pumpMainQueue()
    assertEqual(callbackReasons.count, callbackCountBeforeFailedWrite, "failed write does not publish a callback")
#endif

    let beforeInvalid = manager.configurationSnapshot()
    let invalidEdit = ConfigurationEdit(
        path: ["inserts", "autoPaste", "triggerLogic"],
        operation: .set,
        value: .string("xor")
    )
    let invalidResult = manager.applyConfigurationEdits([invalidEdit], expectedRevision: beforeInvalid.revision)
    assertEqual(rejectionCode(invalidResult), .validationFailed, "invalid semantic edit is rejected")
    assertEqual(manager.configurationSnapshot().revision, beforeInvalid.revision, "invalid edit does not advance revision")
    assertEqual(try readConfig(at: path).inserts["autoPaste"]?.triggerLogic, "or", "invalid edit leaves the file unchanged")

    let crossSectionEdit = ConfigurationEdit(
        path: ["defaults", "openWith"],
        operation: .set,
        value: .string("Preview")
    )
    let crossSectionResult = manager.applyConfigurationEdits([crossSectionEdit], expectedRevision: beforeInvalid.revision)
    assertEqual(rejectionCode(crossSectionResult), .invalidPath, "cross-section field is rejected")

    let wrongActionField = ConfigurationEdit(
        path: ["inserts", "autoPaste", "openWith"],
        operation: .set,
        value: .string("Preview")
    )
    let wrongActionFieldResult = manager.applyConfigurationEdits([wrongActionField], expectedRevision: beforeInvalid.revision)
    assertEqual(rejectionCode(wrongActionFieldResult), .invalidPath, "action field is limited to its action section")

    let unknownActionObject = ConfigurationEdit(
        path: ["inserts", "newInsert"],
        operation: .set,
        value: .object(["action": .string("Text"), "openWith": .string("Preview")])
    )
    let unknownActionObjectResult = manager.applyConfigurationEdits([unknownActionObject], expectedRevision: beforeInvalid.revision)
    assertEqual(rejectionCode(unknownActionObjectResult), .unknownKey, "unknown keys in a new action object are rejected")

    let explicitNull = ConfigurationEdit(
        path: ["defaults", "icon"],
        operation: .set,
        value: .null
    )
    let nullWire = try JSONEncoder().encode(explicitNull)
    let decodedNullEdit = try JSONDecoder().decode(ConfigurationEdit.self, from: nullWire)
    guard case .null = decodedNullEdit.value else {
        fail("wire null remains explicit", details: String(decoding: nullWire, as: UTF8.self))
    }
    let nullResult = manager.applyConfigurationEdits([decodedNullEdit], expectedRevision: manager.configurationSnapshot().revision)
    guard case .committed(let nullSnapshot) = nullResult else {
        fail("explicit null edit commits", details: String(describing: rejectionCode(nullResult)))
    }
    assertTrue(nullSnapshot.config.defaults.icon == nil, "explicit null remains nil in the committed model")
    let nullObject = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any]
    let nullDefaults = nullObject?["defaults"] as? [String: Any]
    assertTrue(nullDefaults?["icon"] is NSNull, "explicit null remains null on the wire")

    let omittedSet = try JSONDecoder().decode(
        ConfigurationEdit.self,
        from: Data("{\"path\":[\"defaults\",\"icon\"],\"operation\":\"set\"}".utf8)
    )
    let omittedResult = manager.applyConfigurationEdits([omittedSet], expectedRevision: nullSnapshot.revision)
    assertEqual(rejectionCode(omittedResult), .malformedEdit, "omitted set value is distinct from explicit null")

    // An edit arriving after a disk write but before its watcher event sees the
    // new fingerprint and fails stale instead of overwriting the external edit.
    let staleBase = manager.configurationSnapshot()
    var external = try readConfig(at: path)
    external.defaults.muteNotifications = true
    try write(external, to: path)
    let staleEdit = ConfigurationEdit(
        path: ["defaults", "muteNotifications"],
        operation: .set,
        value: .boolean(false)
    )
    let staleResult = manager.applyConfigurationEdits([staleEdit], expectedRevision: staleBase.revision)
    assertEqual(rejectionCode(staleResult), .staleRevision, "external edit before watcher makes the draft stale")
    assertTrue(manager.config.defaults.muteNotifications, "stale rejection accepts the external runtime value")
    assertTrue(try readConfig(at: path).defaults.muteNotifications, "stale rejection preserves the external file")
    pumpMainQueue()

    // The identity marker must not hide an unrelated edit that arrives before
    // the watcher consumes an internal-write event.
    let markerBase = manager.configurationSnapshot()
    let markerCommit = manager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(false))],
        expectedRevision: markerBase.revision
    )
    guard case .committed = markerCommit else { fail("marker transaction commits") }
    var unrelated = try readConfig(at: path)
    unrelated.defaults.muteNotifications = true
    try write(unrelated, to: path)
    let callbackCountBeforeExternalWatcher = callbackReasons.count
    ConfigChangeWatcher.triggerLatest()
    pumpMainQueue()
    assertTrue(manager.config.defaults.muteNotifications, "watcher identity check applies the unrelated external edit")
    assertTrue(callbackReasons.count > callbackCountBeforeExternalWatcher, "unrelated watcher edit publishes a callback")

    let unknownPath = root.appendingPathComponent("unknown.json")
    try write("""
    {
      "configVersion": 3,
      "defaults": { "watch": "/tmp/unknown-watch", "activeAction": "autoPaste", "openWith": "wrong-section" },
      "inserts": { "autoPaste": { "action": "Text" } }
    }
    """, to: unknownPath)
    let unknownManager = ConfigurationManager(configPath: unknownPath.path)
    let unknownSnapshot = unknownManager.configurationSnapshot()
    assertTrue(!unknownSnapshot.diskIsValid, "unknown field makes disk read-only")
    assertTrue(unknownSnapshot.diskIssues.contains { $0.path == "defaults.openWith" }, "snapshot identifies the unknown field")
    let unknownResult = unknownManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(true))],
        expectedRevision: unknownSnapshot.revision
    )
    assertEqual(rejectionCode(unknownResult), .unknownKey, "transaction rejects unknown disk data before re-encoding")

    let invalidPath = root.appendingPathComponent("invalid.json")
    try write("{ invalid json", to: invalidPath)
    let invalidManager = ConfigurationManager(configPath: invalidPath.path)
    let invalidSnapshot = invalidManager.configurationSnapshot()
    assertTrue(!invalidSnapshot.diskIsValid && !invalidSnapshot.diskIssues.isEmpty, "invalid disk snapshot keeps diagnostics")
    let invalidBytesBefore = try Data(contentsOf: invalidPath)
    let invalidDiskResult = invalidManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(true))],
        expectedRevision: invalidSnapshot.revision
    )
    assertEqual(rejectionCode(invalidDiskResult), .invalidDiskState, "invalid disk rejects edits without recovery writes")
    assertEqual(try Data(contentsOf: invalidPath), invalidBytesBefore, "invalid disk bytes remain untouched")

    let duplicatePath = root.appendingPathComponent("duplicate.json")
    try write("""
    {
      "configVersion": 3,
      "defaults": { "watch": "/tmp/duplicate-watch", "activeAction": "same" },
      "inserts": { "same": { "action": "Insert" } },
      "urls": { "same": { "action": "https://example.invalid" } }
    }
    """, to: duplicatePath)
    let duplicateManager = ConfigurationManager(configPath: duplicatePath.path)
    let duplicateSnapshot = duplicateManager.configurationSnapshot()
    let duplicateResult = duplicateManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(true))],
        expectedRevision: duplicateSnapshot.revision
    )
    guard case .rejected(let duplicateError) = duplicateResult else {
        fail("duplicate action configuration is rejected")
    }
    assertEqual(duplicateError.code, .validationFailed, "duplicate action configuration reports validation failure")
    assertEqual(duplicateError.path, ["inserts", "same"], "duplicate action error points to a real action root")

    let cyclePath = root.appendingPathComponent("cycle.json")
    try write("""
    {
      "configVersion": 3,
      "defaults": { "watch": "/tmp/cycle-watch", "activeAction": "first" },
      "inserts": {
        "first": { "action": "First", "nextAction": "second" },
        "second": { "action": "Second", "nextAction": "first" }
      }
    }
    """, to: cyclePath)
    let cycleManager = ConfigurationManager(configPath: cyclePath.path)
    let cycleSnapshot = cycleManager.configurationSnapshot()
    let cycleResult = cycleManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(true))],
        expectedRevision: cycleSnapshot.revision
    )
    guard case .rejected(let cycleError) = cycleResult else {
        fail("cyclic action configuration is rejected")
    }
    assertEqual(cycleError.code, .validationFailed, "cyclic action configuration reports validation failure")
    assertEqual(cycleError.path, ["inserts", "first", "nextAction"], "cycle error points to the real action field")

    let reloadInvalidPath = root.appendingPathComponent("reload-invalid.json")
    try write(validConfigurationJSON, to: reloadInvalidPath)
    let reloadInvalidManager = ConfigurationManager(configPath: reloadInvalidPath.path)
    var reloadInvalidReasons: [String?] = []
    reloadInvalidManager.onConfigChanged = { reloadInvalidReasons.append($0) }
    try Data("{ invalid after startup".utf8).write(to: reloadInvalidPath, options: .atomic)
    let notificationCountBeforeReloadInvalid = testNotifications.count
    assertTrue(!reloadInvalidManager.reloadConfiguration(), "explicit reload rejects external malformed JSON")
    pumpMainQueue()
    let reloadInvalidSnapshot = reloadInvalidManager.configurationSnapshot()
    assertTrue(!reloadInvalidSnapshot.diskIsValid, "explicit reload exposes malformed disk state")
    assertEqual(reloadInvalidReasons.count, 1, "external malformed reload publishes one fallback callback")
    assertEqual(reloadInvalidReasons.first ?? nil, "configValidationFallback", "external malformed reload uses fallback callback reason")
    assertEqual(testNotifications.count, notificationCountBeforeReloadInvalid + 1, "external malformed reload emits the existing notification")

    let watcherInvalidPath = root.appendingPathComponent("watcher-invalid.json")
    try write(validConfigurationJSON, to: watcherInvalidPath)
    let watcherInvalidManager = ConfigurationManager(configPath: watcherInvalidPath.path)
    var watcherInvalidReasons: [String?] = []
    watcherInvalidManager.onConfigChanged = { watcherInvalidReasons.append($0) }
    let watcherNotificationCount = testNotifications.count
    try Data("{ invalid from watcher".utf8).write(to: watcherInvalidPath, options: .atomic)
    ConfigChangeWatcher.triggerLatest()
    pumpMainQueue(for: 0.25)
    let watcherInvalidSnapshot = watcherInvalidManager.configurationSnapshot()
    assertTrue(!watcherInvalidSnapshot.diskIsValid, "watcher exposes malformed external disk state")
    assertEqual(watcherInvalidReasons.count, 1, "watcher malformed edit publishes one fallback callback")
    assertEqual(watcherInvalidReasons.first ?? nil, "configValidationFallback", "watcher malformed edit uses fallback callback reason")
    assertEqual(testNotifications.count, watcherNotificationCount + 1, "watcher malformed edit emits the existing notification")

    let emptyPath = root.appendingPathComponent("empty.json")
    try Data().write(to: emptyPath)
    let emptyManager = ConfigurationManager(configPath: emptyPath.path)
    let emptyBytesBefore = try Data(contentsOf: emptyPath)
    let emptySnapshot = emptyManager.configurationSnapshot()
    assertTrue(!emptySnapshot.diskIsValid, "empty disk snapshot is invalid")
    assertTrue(emptySnapshot.diskIssues.contains { $0.message.contains("empty") }, "empty disk reports its diagnostic")
    assertEqual(try Data(contentsOf: emptyPath), emptyBytesBefore, "empty disk remains untouched")
    let emptyResult = emptyManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(1))],
        expectedRevision: emptySnapshot.revision
    )
    assertEqual(rejectionCode(emptyResult), .invalidDiskState, "empty disk rejects edits")

    let futurePath = root.appendingPathComponent("future.json")
    let futureJSON = validConfigurationJSON.replacingOccurrences(of: "\"configVersion\": 3", with: "\"configVersion\": 999")
    try write(futureJSON, to: futurePath)
    let futureManager = ConfigurationManager(configPath: futurePath.path)
    let futureBytesBefore = try Data(contentsOf: futurePath)
    let futureSnapshot = futureManager.configurationSnapshot()
    assertTrue(!futureSnapshot.diskIsValid, "future-version disk snapshot is read-only")
    assertTrue(futureSnapshot.diskIssues.contains { $0.path == "configVersion" }, "future-version disk reports its diagnostic")
    assertEqual(try Data(contentsOf: futurePath), futureBytesBefore, "future-version disk remains untouched")
    let futureResult = futureManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(1))],
        expectedRevision: futureSnapshot.revision
    )
    assertEqual(rejectionCode(futureResult), .unsupportedVersion, "future-version disk rejects edits")

    // AppConfiguration's established decoder treats null containers like
    // omitted containers. Keep that compatibility behavior for hand-edited
    // files while still validating the typed candidate before a write.
    let nullContainerPath = root.appendingPathComponent("null-containers.json")
    try write("""
    {
      "configVersion": 3,
      "defaults": null,
      "inserts": { "autoPaste": { "action": "Null container" } },
      "urls": null,
      "shortcuts": null,
      "scriptsShell": null,
      "scriptsAS": null
    }
    """, to: nullContainerPath)
    let nullContainerManager = ConfigurationManager(configPath: nullContainerPath.path)
    let nullContainerSnapshot = nullContainerManager.configurationSnapshot()
    assertTrue(nullContainerSnapshot.diskIsValid, "null configuration containers retain omission semantics")
    assertEqual(nullContainerSnapshot.config.defaults.activeAction, "autoPaste", "null defaults container uses the established defaults")
    assertTrue(nullContainerSnapshot.config.urls.isEmpty, "null action container decodes as an empty map")
    let nullContainerResult = nullContainerManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(true))],
        expectedRevision: nullContainerSnapshot.revision
    )
    guard case .committed(let nullContainerCommitted) = nullContainerResult else {
        fail("null container edit preserves decoder semantics", details: String(describing: rejectionCode(nullContainerResult)))
    }
    assertTrue(nullContainerCommitted.config.defaults.muteNotifications, "null container candidate remains editable")

    let legacyPath = root.appendingPathComponent("legacy.json")
    try write("""
    {
      "defaults": { "watch": "/tmp/legacy-watch", "activeAction": "autoPaste" },
      "inserts": { "autoPaste": { "action": "Legacy" } }
    }
    """, to: legacyPath)
    let legacyBytesBeforeMigration = try Data(contentsOf: legacyPath)
    let legacyNotificationCountBeforeStartup = testNotifications.count
    let legacyManager = ConfigurationManager(configPath: legacyPath.path)
    let legacySnapshot = legacyManager.configurationSnapshot()
    assertTrue(legacySnapshot.isLegacyOnDisk, "legacy disk is identified separately from runtime fallback")
    assertEqual(testNotifications.count, legacyNotificationCountBeforeStartup, "configuration manager startup stays notification-free for legacy disk")
    let legacyEditResult = legacyManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "muteNotifications"], operation: .set, value: .boolean(true))],
        expectedRevision: legacySnapshot.revision
    )
    assertEqual(rejectionCode(legacyEditResult), .legacyConfiguration, "editor write to legacy disk is rejected")
    do {
        try legacyManager.mutateConfiguration { candidate in
            candidate.defaults.muteNotifications = true
        }
        fail("trusted writes cannot bypass legacy migration")
    } catch let error as ConfigurationTransactionError {
        assertEqual(error.code, .legacyConfiguration, "trusted writes cannot bypass legacy migration")
    }
    assertTrue(!FileManager.default.fileExists(atPath: legacyPath.path + ".macrowhisper-backup"), "rejected legacy writes create no rolling backup")
    assertEqual(legacyManager.migrateConfigurationIfNeeded(), .migrated, "explicit update command migrates legacy configuration")
    assertTrue(FileManager.default.fileExists(atPath: legacyPath.path + ".backup.pre-v2"), "legacy migration keeps a pre-v2 backup")
    assertEqual(
        try Data(contentsOf: URL(fileURLWithPath: legacyPath.path + ".backup.pre-v2")),
        legacyBytesBeforeMigration,
        "migration backup preserves the original legacy bytes"
    )
    assertEqual(
        try readConfig(at: URL(fileURLWithPath: legacyPath.path + ".backup.pre-v3")).configVersion,
        2,
        "pre-v3 backup captures the intermediate v2 configuration"
    )
    assertTrue(!FileManager.default.fileExists(atPath: legacyPath.path + ".macrowhisper-backup"), "migration does not create a rolling edit backup")
    assertEqual(try readConfig(at: legacyPath).configVersion, AppConfiguration.currentConfigVersion, "legacy migration writes current version")

    // v1 and v2 are normalized in memory even when automatic persistence is
    // disabled.  v2 -> v3 canonicalizes raw control newlines, while the
    // legacy escaped token remains the same v3 syntax.
    let v1Path = root.appendingPathComponent("legacy-v1-escapes.json")
    try write(#"""
    {
      "defaults": {
        "watch": "/tmp/legacy-v1-watch",
        "activeAction": "autoPaste",
        "autoUpdateConfig": false
      },
      "inserts": {
        "autoPaste": { "action": "v1\\nnext" }
      }
    }
    """#, to: v1Path)
    let v1Manager = ConfigurationManager(configPath: v1Path.path)
    assertEqual(
        v1Manager.config.inserts["autoPaste"]?.action,
        "v1\\nnext",
        "v1 in-memory normalization retains the newline token"
    )
    assertTrue(v1Manager.hasLegacyConfigOnDisk, "v1 remains legacy on disk when auto-update is disabled")
    assertEqual(v1Manager.migrateConfigurationIfNeeded(), .migrated, "v1 update migrates through v2 to v3")
    let v1Migrated = try readConfig(at: v1Path)
    assertEqual(v1Migrated.configVersion, 3, "v1 migration lands on v3")
    assertEqual(v1Migrated.inserts["autoPaste"]?.action, "v1\\nnext", "v1 migration writes canonical Insert syntax")
    assertTrue(FileManager.default.fileExists(atPath: v1Path.path + ".backup.pre-v2"), "v1 migration keeps its original backup")
    let v1Intermediate = try readConfig(at: URL(fileURLWithPath: v1Path.path + ".backup.pre-v3"))
    assertEqual(v1Intermediate.configVersion, 2, "v1 migration preserves the intermediate v2 version")
    assertEqual(v1Intermediate.inserts["autoPaste"]?.action, "v1\\nnext", "v2 snapshot retains the pre-v3 action")
    assertTrue(!FileManager.default.fileExists(atPath: v1Path.path + ".macrowhisper-backup"), "v1 migration creates no rolling backup")

    let v2Path = root.appendingPathComponent("legacy-v2-escapes.json")
    try write(#"""
    {
      "configVersion": 2,
      "defaults": {
        "watch": "/tmp/legacy-v2-watch",
        "activeAction": "autoPaste",
        "autoUpdateConfig": false
      },
      "inserts": {
        "autoPaste": { "action": "v2\nnext" },
        "literal": { "action": "left\\\\nright" }
      },
      "urls": {
        "newline": { "action": "myapp://open?q={{swResult||x||before\nafter}}" },
        "legacySlash": { "action": "myapp://open?q={{swResult||x||before\\n after}}" },
        "legacyLiteral": { "action": "myapp://open?q={{swResult||x||before\\\\n after}}" }
      },
      "shortcuts": {
        "legacyShortcut": { "action": "static\\n{{raw:swResult||x||before\nafter}}" }
      },
      "scriptsShell": {
        "legacyShell": { "action": "static\\n{{raw:swResult||x||before\nafter}}" }
      },
      "scriptsAS": {
        "legacyAppleScript": { "action": "static\\n{{raw:swResult||x||before\nafter}}" }
      }
    }
    """#, to: v2Path)
    let v2Manager = ConfigurationManager(configPath: v2Path.path)
    assertEqual(
        v2Manager.config.inserts["autoPaste"]?.action,
        "v2\\nnext",
        "v2 raw control newline is canonicalized in memory"
    )
    assertEqual(
        v2Manager.config.inserts["literal"]?.action,
        "left\\\\\\nright",
        "v2 legacy escaped backslash+n preserves observed runtime semantics"
    )
    assertEqual(v2Manager.config.urls["newline"]?.action, "myapp://open?q={{swResult||x||before\\nafter}}", "v2 URL newline replacement uses v3 token in memory")
    assertEqual(v2Manager.config.urls["legacySlash"]?.action, "myapp://open?q={{swResult||x||beforen after}}", "v2 URL literal slash+n retains its previous Foundation result")
    assertEqual(v2Manager.config.urls["legacyLiteral"]?.action, "myapp://open?q={{swResult||x||before\\\\n after}}", "v2 doubled slash+n preserves its literal backslash")
    for action in [
        v2Manager.config.shortcuts["legacyShortcut"]?.action,
        v2Manager.config.scriptsShell["legacyShell"]?.action,
        v2Manager.config.scriptsAS["legacyAppleScript"]?.action
    ] {
        assertEqual(action, "static\\n{{raw:swResult||x||before\\nafter}}", "v2 migration changes only replacement newlines")
    }
    assertTrue(v2Manager.hasLegacyConfigOnDisk, "v2 remains legacy on disk when auto-update is disabled")
    assertEqual(v2Manager.migrateConfigurationIfNeeded(), .migrated, "v2 update migrates to v3")
    let v2Migrated = try readConfig(at: v2Path)
    assertEqual(v2Migrated.configVersion, 3, "v2 migration lands on v3")
    assertEqual(v2Migrated.inserts["autoPaste"]?.action, "v2\\nnext", "v2 migration writes canonical raw newline syntax")
    assertEqual(v2Migrated.inserts["literal"]?.action, "left\\\\\\nright", "v2 migration preserves escaped newline behavior")
    assertEqual(v2Migrated.urls["newline"]?.action, "myapp://open?q={{swResult||x||before\\nafter}}", "v2 migration writes canonical URL replacement syntax")
    assertEqual(v2Migrated.urls["legacySlash"]?.action, "myapp://open?q={{swResult||x||beforen after}}", "v2 migration retains prior URL output")
    assertEqual(v2Migrated.urls["legacyLiteral"]?.action, "myapp://open?q={{swResult||x||before\\\\n after}}", "v2 migration retains prior literal backslash+n")
    assertTrue(FileManager.default.fileExists(atPath: v2Path.path + ".backup.pre-v3"), "v2 migration keeps its versioned backup")
    assertTrue(!FileManager.default.fileExists(atPath: v2Path.path + ".macrowhisper-backup"), "v2 migration creates no rolling backup")

    let v3RawPath = root.appendingPathComponent("v3-raw-newline.json")
    try write("""
    {
      "configVersion": 3,
      "defaults": { "watch": "/tmp/v3-raw-watch", "activeAction": "autoPaste" },
      "inserts": { "autoPaste": { "action": "before\\nafter" } },
      "urls": {
        "olderSpelling": { "action": "myapp://open?q={{swResult||x||before\\nafter}}" },
        "canonicalSpelling": { "action": "myapp://open?q={{swResult||x||before\\\\nafter}}" }
      }
    }
    """, to: v3RawPath)
    let v3OriginalBytes = try Data(contentsOf: v3RawPath)
    let v3RawManager = ConfigurationManager(configPath: v3RawPath.path)
    let v3CanonicalURL = "myapp://open?q={{swResult||x||before\\nafter}}"
    let v3OlderURL = "myapp://open?q={{swResult||x||before\nafter}}"
    assertEqual(v3RawManager.config.urls["olderSpelling"]?.action, v3OlderURL, "current v3 URL LF is unchanged in memory")
    assertEqual(v3RawManager.config.urls["canonicalSpelling"]?.action, v3CanonicalURL, "current v3 URL token remains canonical")
    assertEqual(try Data(contentsOf: v3RawPath), v3OriginalBytes, "current v3 load does not rewrite the file")
    try v3RawManager.mutateConfiguration { candidate in
        candidate.defaults.muteNotifications = true
    }
    assertEqual(try readConfig(at: v3RawPath).inserts["autoPaste"]?.action, "before\nafter", "settings-only save preserves untouched Insert text")
    try v3RawManager.mutateConfiguration { candidate in
        candidate.inserts["autoPaste"]?.action = "changed before\nafter"
    }
    let v3RawMigrated = try readConfig(at: v3RawPath)
    assertEqual(v3RawMigrated.inserts["autoPaste"]?.action, "changed before\\nafter", "v3 writes canonical syntax for edited raw control newlines")
    assertEqual(v3RawMigrated.urls["olderSpelling"]?.action, v3OlderURL, "unrelated v3 write leaves older URL spelling alone")
    assertEqual(
        canonicalizePlaceholderReplacementNewlines("{{bad-key||x||y\n}}", legacy: false),
        "{{bad-key||x||y\n}}",
        "invalid placeholders stay literal during v3 writes"
    )
    assertEqual(
        canonicalizePlaceholderReplacementNewlines("{{bad-key||x||y\n}}", legacy: true),
        "{{bad-key||x||y\n}}",
        "invalid placeholders stay literal during v2 migration"
    )
    assertEqual(
        canonicalizePlaceholderReplacementNewlines("{{json:raw:xml:tag||x||y\n}}", legacy: false),
        "{{json:raw:xml:tag||x||y\n}}",
        "reserved XML prefix chains stay exact"
    )
    assertEqual(
        canonicalizePlaceholderReplacementNewlines("{{xml:tag||x||y\n}}", legacy: false),
        "{{xml:tag||x||y\\n}}",
        "supported XML replacements use canonical v3 newlines"
    )
    assertEqual(
        canonicalizePlaceholderReplacementNewlines("{{swResult||x||y\n||ignored}}", legacy: false),
        "{{swResult||x||y\\n||ignored}}",
        "dynamic replacements keep their complete stages when a trailing stage is ignored"
    )

    for slashCount in 0...8 {
        let source = "before" + String(repeating: "\\", count: slashCount) + "\nafter"
        let v3Insert = canonicalizeMacrowhisperInsertAction(source)
        assertEqual(
            decodeMacrowhisperNewlineEscapes(v3Insert),
            source,
            "v3 Insert preserves a raw LF after a run of \(slashCount) backslashes"
        )

        let legacyInsert = canonicalizeLegacyMacrowhisperInsertAction(source)
        assertEqual(
            decodeMacrowhisperNewlineEscapes(legacyInsert),
            source,
            "legacy Insert preserves a raw LF after a run of \(slashCount) backslashes"
        )

        let replacement = "{{swResult||x||before" + String(repeating: "\\", count: slashCount) + "\nafter}}"
        for legacy in [false, true] {
            let canonical = canonicalizePlaceholderReplacementNewlines(replacement, legacy: legacy)
            assertEqual(
                decodeMacrowhisperNewlineEscapes(canonical),
                replacement,
                "placeholder replacement preserves a raw LF after \(slashCount) backslashes (legacy: \(legacy))"
            )
        }
    }

    for slashCount in 0...8 {
        let legacy = "before" + String(repeating: "\\", count: slashCount) + "nafter"
        let expected = legacy.replacingOccurrences(of: "\\n", with: "\n")
        let migrated = canonicalizeLegacyMacrowhisperInsertAction(legacy)
        assertEqual(
            decodeMacrowhisperNewlineEscapes(migrated),
            expected,
            "legacy Insert preserves prior behavior for \(slashCount) backslashes before n"
        )
    }

    let urlCRLFReplacement = "{{swResult||x||before\r\nafter\r}}"
    let canonicalCRLFReplacement = canonicalizePlaceholderReplacementNewlines(urlCRLFReplacement, legacy: false)
    assertEqual(
        canonicalCRLFReplacement,
        "{{swResult||x||before\r\\nafter\r}}",
        "replacement CRLF is canonicalized while retaining CR and standalone CR"
    )
    assertEqual(decodeMacrowhisperNewlineEscapes(canonicalCRLFReplacement), urlCRLFReplacement, "v3 decoder restores the original replacement control bytes")
    let v3RawBytes = String(decoding: try Data(contentsOf: v3RawPath), as: UTF8.self)
    assertTrue(v3RawBytes.contains(#""action" : "changed before\\nafter""#) || v3RawBytes.contains(#""action": "changed before\\nafter""#), "v3 JSON writes a double escaped newline token")

    let activeSwitchPath = root.appendingPathComponent("active-before-switch.json")
    let legacySwitchPath = root.appendingPathComponent("legacy-switch-target.json")
    try write(validConfigurationJSON, to: activeSwitchPath)
    try write("""
    {
      "defaults": { "watch": "/tmp/legacy-switch-watch", "activeAction": "autoPaste" },
      "inserts": { "autoPaste": { "action": "Legacy switch target" } }
    }
    """, to: legacySwitchPath)
    let activeSwitchBytesBefore = try Data(contentsOf: activeSwitchPath)
    let switchManager = ConfigurationManager(configPath: activeSwitchPath.path)
    assertTrue(switchManager.switchConfigPath(to: legacySwitchPath.path), "path switch migrates a legacy target")
    assertTrue(FileManager.default.fileExists(atPath: legacySwitchPath.path + ".backup.pre-v3"), "path switch keeps the target pre-migration backup")
    assertTrue(!FileManager.default.fileExists(atPath: legacySwitchPath.path + ".macrowhisper-backup"), "path switch migration creates no rolling backup")
    assertTrue(!FileManager.default.fileExists(atPath: activeSwitchPath.path + ".backup.pre-v3"), "path switch does not back up the previous active file")
    assertEqual(try Data(contentsOf: activeSwitchPath), activeSwitchBytesBefore, "path switch leaves the previous active file untouched")
    assertEqual(try readConfig(at: legacySwitchPath).configVersion, AppConfiguration.currentConfigVersion, "path switch writes the migrated target version")

    let legacyWatcherPath = root.appendingPathComponent("legacy-watcher.json")
    try write(validConfigurationJSON, to: legacyWatcherPath)
    let legacyWatcherManager = ConfigurationManager(configPath: legacyWatcherPath.path)
    _ = legacyWatcherManager.configurationSnapshot()
    let legacyWatcherNotificationCount = testNotifications.count
    try write("""
    {
      "defaults": { "watch": "/tmp/legacy-watcher", "activeAction": "autoPaste" },
      "inserts": { "autoPaste": { "action": "Legacy watcher" } }
    }
    """, to: legacyWatcherPath)
    ConfigChangeWatcher.triggerLatest()
    _ = legacyWatcherManager.configurationSnapshot()
    pumpMainQueue()
    assertEqual(testNotifications.count, legacyWatcherNotificationCount, "external legacy watcher edit stays notification-free")

    let targetPath = root.appendingPathComponent("target/config.json")
    try FileManager.default.createDirectory(at: targetPath.deletingLastPathComponent(), withIntermediateDirectories: true)
    try write(validConfigurationJSON, to: targetPath)
    let linkPath = root.appendingPathComponent("linked.json")
    try FileManager.default.createSymbolicLink(atPath: linkPath.path, withDestinationPath: targetPath.path)
    let linkedManager = ConfigurationManager(configPath: linkPath.path)
    let linkedBase = linkedManager.configurationSnapshot()
    let linkedResult = linkedManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(0.12345))],
        expectedRevision: linkedBase.revision
    )
    guard case .committed = linkedResult else { fail("symlink transaction commits", details: String(describing: rejectionCode(linkedResult))) }
    assertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linkPath.path), targetPath.path, "symlink is retained during replacement")
    assertEqual(try readConfig(at: targetPath).defaults.actionDelay, 0.12345, "symlink target receives the committed value")

#if CONFIGURATION_TRANSACTION_TESTING
    // Re-resolving the link after candidate preparation prevents a write from
    // following a target that an external actor selected in the meantime.
    let retargetA = root.appendingPathComponent("retarget-a.json")
    let retargetB = root.appendingPathComponent("retarget-b.json")
    try write(validConfigurationJSON, to: retargetA)
    try write(validConfigurationJSON.replacingOccurrences(of: "Value 1.23456", with: "Retarget B"), to: retargetB)
    let retargetLink = root.appendingPathComponent("retargeted.json")
    try FileManager.default.createSymbolicLink(atPath: retargetLink.path, withDestinationPath: retargetA.path)
    let retargetManager = ConfigurationManager(configPath: retargetLink.path)
    let retargetBase = retargetManager.configurationSnapshot()
    ConfigurationManager.transactionBeforeReplaceHook = {
        try? FileManager.default.removeItem(at: retargetLink)
        try? FileManager.default.createSymbolicLink(atPath: retargetLink.path, withDestinationPath: retargetB.path)
    }
    let retargetResult = retargetManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(9.75))],
        expectedRevision: retargetBase.revision,
        reason: "symlink-retarget-test"
    )
    ConfigurationManager.transactionBeforeReplaceHook = nil
    assertEqual(rejectionCode(retargetResult), .resourceMismatch, "symlink retarget during preparation is rejected")
    assertEqual(try readConfig(at: retargetA).defaults.actionDelay, 0, "retargeted old target remains unchanged")
    assertEqual(try readConfig(at: retargetB).defaults.actionDelay, 0, "retargeted new target remains unchanged")

    // An external atomic writer that wins immediately after replacement must
    // not be hidden by the internal-write marker on the next snapshot.
    let postReplacePath = root.appendingPathComponent("post-replace.json")
    try write(validConfigurationJSON, to: postReplacePath)
    let postReplaceManager = ConfigurationManager(configPath: postReplacePath.path)
    var externalPostReplace = try readConfig(at: postReplacePath)
    externalPostReplace.defaults.muteNotifications = true
    let externalPostReplaceData = try encoded(externalPostReplace)
    let postReplaceBase = postReplaceManager.configurationSnapshot()
    ConfigurationManager.transactionAfterReplaceHook = { targetPath in
        try? externalPostReplaceData.write(to: URL(fileURLWithPath: targetPath), options: .atomic)
    }
    let postReplaceResult = postReplaceManager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(4.25))],
        expectedRevision: postReplaceBase.revision,
        reason: "post-replace-test"
    )
    ConfigurationManager.transactionAfterReplaceHook = nil
    guard case .committed = postReplaceResult else {
        fail("post-replace external writer transaction commits", details: String(describing: rejectionCode(postReplaceResult)))
    }
    let postReplaceObserved = postReplaceManager.configurationSnapshot()
    assertTrue(postReplaceObserved.config.defaults.muteNotifications, "post-replace external edit is observed")
    assertEqual(postReplaceObserved.config.defaults.actionDelay, 0, "post-replace external bytes replace the candidate")
#endif

    let pathB = root.appendingPathComponent("second.json")
    try write(validConfigurationJSON.replacingOccurrences(of: "autoPaste", with: "autoPaste"), to: pathB)
    let pathBase = manager.configurationSnapshot()
    let oldGeneration = pathBase.revision.generation
    callbackReasons.removeAll()
    assertTrue(manager.switchConfigPath(to: pathB.path), "valid config path switch commits atomically")
    let switched = manager.configurationSnapshot()
    assertEqual(switched.configPath, pathB.path, "path switch selects the requested path")
    assertTrue(switched.revision.generation != oldGeneration, "path switch changes configuration generation")
    let stalePathResult = manager.applyConfigurationEdits(
        [ConfigurationEdit(path: ["defaults", "actionDelay"], operation: .set, value: .number(8.5))],
        expectedRevision: pathBase.revision,
        reason: "stale-path-test"
    )
    assertEqual(rejectionCode(stalePathResult), .staleRevision, "draft from the previous path generation is stale")
    pumpMainQueue()
    assertTrue(callbackReasons.contains("configPathChanged"), "path switch publishes a callback")

    let watcherBeforeReset = ConfigChangeWatcher.latest
    manager.resetFileWatcher()
    pumpMainQueue(for: 0.7)
    assertTrue(ConfigChangeWatcher.latest !== watcherBeforeReset, "watcher reset installs a fresh watcher")

    let blocker = root.appendingPathComponent("directory-blocker")
    try Data("blocker".utf8).write(to: blocker)
    let failedPath = blocker.appendingPathComponent("config.json")
    let stablePath = manager.getCurrentConfigPath()
    assertTrue(!manager.switchConfigPath(to: failedPath.path), "failed path switch reports a write failure")
    assertEqual(manager.getCurrentConfigPath(), stablePath, "failed path switch leaves the active path unchanged")
}

@main
struct ConfigurationTransactionRegressionRunner {
    static func main() {
        do {
            try runConfigurationTransactionRegressionTests()
        } catch {
            fail("transaction regression setup", details: error.localizedDescription)
        }
    }
}
