import Foundation

/// Quick editor-port commands are parsed before daemon startup so a saved
/// preference can be changed without launching a second instance.
enum EditorPortCLICommand: Equatable {
    case set(UInt16)
    case get
    case reset

    enum ParseError: LocalizedError {
        case multipleCommands
        case missingPort
        case unexpectedArguments
        case invalidPort

        var errorDescription: String? {
            switch self {
            case .multipleCommands:
                return "Use only one of --set-editor-port, --get-editor-port, -ep, or --reset-editor-port."
            case .missingPort:
                return "--set-editor-port requires a decimal port from 1024 through 65535."
            case .unexpectedArguments:
                return "Editor port commands do not accept extra arguments."
            case .invalidPort:
                return "Editor port must be a decimal integer from 1024 through 65535."
            }
        }
    }

    /// Returns nil when the argument list contains no editor-port command.
    /// The caller may pass --verbose, which is harmless for quick commands.
    static func parse(arguments: [String]) throws -> EditorPortCLICommand? {
        let filtered = arguments.filter { $0 != "--verbose" }
        let commandFlags = ["--set-editor-port", "--get-editor-port", "-ep", "--reset-editor-port"]
        let selected = filtered.enumerated().filter { commandFlags.contains($0.element) }
        guard !selected.isEmpty else { return nil }
        guard selected.count == 1 else { throw ParseError.multipleCommands }

        let (index, flag) = selected[0]
        switch flag {
        case "--set-editor-port":
            guard index + 1 < filtered.count else { throw ParseError.missingPort }
            guard index + 2 == filtered.count else { throw ParseError.unexpectedArguments }
            guard let port = parsePort(filtered[index + 1]) else { throw ParseError.invalidPort }
            return .set(port)
        case "--get-editor-port", "-ep":
            guard filtered.count == 1 else { throw ParseError.unexpectedArguments }
            return .get
        case "--reset-editor-port":
            guard filtered.count == 1 else { throw ParseError.unexpectedArguments }
            return .reset
        default:
            return nil
        }
    }

    static func parsePort(_ value: String) -> UInt16? {
        guard !value.isEmpty,
              value.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.decimalDigits.contains($0) }),
              let parsed = UInt32(value),
              (1024...65535).contains(parsed) else {
            return nil
        }
        return UInt16(parsed)
    }
}

/// The action collections exposed by the editor.  This is deliberately kept
/// separate from the configuration model: editor pins are UI preferences and
/// must not become part of macrowhisper.json.
enum EditorPinnedActionGroup: String, Codable, CaseIterable {
    case inserts
    case urls
    case shortcuts
    case scriptsShell
    case scriptsAS
}

struct EditorPinnedActionRef: Codable, Equatable {
    let group: EditorPinnedActionGroup
    let name: String

    init(group: EditorPinnedActionGroup, name: String) {
        self.group = group
        self.name = name
    }
}

/// Unified UserDefaults manager for macrowhisper
/// Ensures all preferences are stored in a single, consistent domain
/// regardless of how the app is launched (Xcode, Terminal, Homebrew, etc.)
class UserDefaultsManager {
    
    // MARK: - Singleton
    static let shared = UserDefaultsManager()
    
    // MARK: - Constants
    private static let suiteName = "com.macrowhisper.preferences"
    static let defaultEditorPort: UInt16 = 49172
    
    // MARK: - UserDefaults Suite
    private let userDefaults: UserDefaults
    private let editorPinnedActionsLock = NSLock()

    private static let maxEditorPinnedConfigCount = 10

    /// The stored value is versioned by shape rather than by changing the
    /// preference key. Older builds stored a bare `[EditorPinnedActionRef]`
    /// under the same canonical-path dictionary key.
    private struct StoredEditorPinnedActions: Codable {
        var pins: [EditorPinnedActionRef]
        var lastUsed: UInt64
    }
    
    // MARK: - Key Definitions
    /// Configuration-related keys
    struct ConfigKeys {
        static let configPath = "MacrowhisperConfigPath"
        static let editorPort = "com.macrowhisper.editor.preferredPort"
        static let editorDisabled = "com.macrowhisper.editor.disabled"
        /// A property-list dictionary whose keys are canonical configuration
        /// paths and whose values encode an ordered pin list plus its last-use
        /// ordinal. Empty lists have no entry, and no individual pin keys are
        /// ever left behind.
        static let editorPinnedActionsByConfigPath = "com.macrowhisper.editor.pinnedActionsByConfigPath"
    }
    
    /// Update system keys
    struct UpdateKeys {
        static let lastCheckDate = "com.macrowhisper.updates.lastCheckDate"
        static let lastFailedCheckDate = "com.macrowhisper.updates.lastFailedCheckDate"
        static let lastReminderDate = "com.macrowhisper.updates.lastReminderDate"
        static let lastRemindedVersion = "com.macrowhisper.updates.lastRemindedVersion"
    }
    
    // MARK: - Initialization
    private init() {
        // Use dedicated suite with fallback to standard if suite creation fails
        self.userDefaults = UserDefaults(suiteName: Self.suiteName) ?? UserDefaults.standard
        
        // Log which UserDefaults we're actually using for debugging
        if UserDefaults(suiteName: Self.suiteName) != nil {
            logDebug("UserDefaultsManager: Using dedicated suite '\(Self.suiteName)'")
        } else {
            logWarning("UserDefaultsManager: Failed to create dedicated suite, falling back to standard UserDefaults")
        }
        
        // Perform one-time migration from scattered domains
        migrateFromScatteredDomains()
    }

    /// Isolated preference store for focused regression coverage.
    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
    }
    
    // MARK: - Configuration Methods
    
    /// Get the saved configuration path
    func getConfigPath() -> String? {
        return userDefaults.string(forKey: ConfigKeys.configPath)
    }
    
    /// Set the configuration path
    func setConfigPath(_ path: String) {
        userDefaults.set(path, forKey: ConfigKeys.configPath)
        synchronize()
    }
    
    /// Remove the saved configuration path
    func removeConfigPath() {
        userDefaults.removeObject(forKey: ConfigKeys.configPath)
        synchronize()
    }

    // MARK: - Editor Listener Preference

    /// An absent preference preserves the normal enabled editor. A malformed
    /// stored value fails closed rather than silently reopening the listener.
    func isEditorEnabled() -> Bool {
        guard let stored = userDefaults.object(forKey: ConfigKeys.editorDisabled) else {
            return true
        }
        guard let disabled = stored as? Bool else { return false }
        return !disabled
    }

    /// This user-wide preference is independent of the selected JSON file.
    /// Enabling removes the opt-out key to restore the built-in default.
    func setEditorEnabled(_ enabled: Bool) {
        if enabled {
            userDefaults.removeObject(forKey: ConfigKeys.editorDisabled)
        } else {
            userDefaults.set(true, forKey: ConfigKeys.editorDisabled)
        }
        synchronize()
    }

    /// Return a valid saved port, or nil when no preference is stored.
    /// Malformed or out-of-range values are ignored so they cannot prevent
    /// the daemon from starting its editor listener.
    func getSavedEditorPort() -> UInt16? {
        guard let stored = userDefaults.object(forKey: ConfigKeys.editorPort) as? Int,
              (1024...65535).contains(stored) else {
            return nil
        }
        return UInt16(stored)
    }

    /// Return the saved listener preference or the built-in loopback port.
    func getEditorPort() -> UInt16 {
        getSavedEditorPort() ?? Self.defaultEditorPort
    }

    /// Persist a validated editor port without touching macrowhisper.json.
    @discardableResult
    func setEditorPort(_ port: UInt16) -> Bool {
        guard (1024...65535).contains(Int(port)) else { return false }
        userDefaults.set(Int(port), forKey: ConfigKeys.editorPort)
        synchronize()
        return true
    }

    /// Return to the built-in listener preference.
    func resetEditorPort() {
        userDefaults.removeObject(forKey: ConfigKeys.editorPort)
        synchronize()
    }

    // MARK: - Editor Preferences

    /// Return the ordered pins for a configuration path.  The path is
    /// canonicalized before lookup so a symlinked configuration and its real
    /// path share one preference set.
    func getEditorPinnedActions(for configPath: String) -> [EditorPinnedActionRef] {
        let key = Self.canonicalConfigPath(configPath)
        guard !key.isEmpty else { return [] }

        editorPinnedActionsLock.lock()
        defer { editorPinnedActionsLock.unlock() }

        var loaded = loadEditorPinnedActions()
        guard var entry = loaded.stores[key], !entry.pins.isEmpty else {
            if loaded.needsRewrite {
                persistEditorPinnedActions(loaded.stores)
            }
            return []
        }

        entry.lastUsed = nextEditorPinnedUseOrdinal(in: &loaded.stores)
        loaded.stores[key] = entry
        persistEditorPinnedActions(loaded.stores)
        return entry.pins
    }

    /// Replace the complete ordered pin list for a configuration path.  The
    /// encoded list is assigned as one UserDefaults value, so callers can
    /// safely replace a list without an observable partially-written state.
    func setEditorPinnedActions(_ pins: [EditorPinnedActionRef], for configPath: String) {
        let key = Self.canonicalConfigPath(configPath)
        guard !key.isEmpty else { return }

        editorPinnedActionsLock.lock()
        defer { editorPinnedActionsLock.unlock() }

        var loaded = loadEditorPinnedActions()
        guard !pins.isEmpty else {
            let removed = loaded.stores.removeValue(forKey: key) != nil
            if removed || loaded.needsRewrite {
                persistEditorPinnedActions(loaded.stores)
            }
            return
        }

        let lastUsed = nextEditorPinnedUseOrdinal(in: &loaded.stores)
        loaded.stores[key] = StoredEditorPinnedActions(
            pins: pins,
            lastUsed: lastUsed
        )
        trimEditorPinnedActions(&loaded.stores)
        persistEditorPinnedActions(loaded.stores)
    }

    /// Remove a configuration's pin list.  This is primarily useful for
    /// maintenance and focused tests; setting an empty list is the normal
    /// editor operation because it preserves the replacement semantics.
    func removeEditorPinnedActions(for configPath: String) {
        let key = Self.canonicalConfigPath(configPath)
        guard !key.isEmpty else { return }

        editorPinnedActionsLock.lock()
        defer { editorPinnedActionsLock.unlock() }

        var loaded = loadEditorPinnedActions()
        let removed = loaded.stores.removeValue(forKey: key) != nil
        if removed || loaded.needsRewrite {
            persistEditorPinnedActions(loaded.stores)
        }
    }

    /// Canonical identity used for configuration-scoped preferences.  Expand
    /// tilde first, then normalize and resolve symlinks (including symlinked
    /// parent directories).  This also works for paths that do not exist yet.
    static func canonicalConfigPath(_ configPath: String) -> String {
        let expanded = (configPath as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return "" }
        return URL(fileURLWithPath: expanded)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
    }

    private func loadEditorPinnedActions() -> (stores: [String: StoredEditorPinnedActions], needsRewrite: Bool) {
        guard let values = userDefaults.dictionary(forKey: ConfigKeys.editorPinnedActionsByConfigPath) else {
            return ([:], false)
        }

        let savedConfigPath = userDefaults.string(forKey: ConfigKeys.configPath)
        let defaultConfigPath = ("~/.config/macrowhisper/macrowhisper.json" as NSString).expandingTildeInPath
        let activeConfigPathRaw = savedConfigPath.flatMap { $0.isEmpty ? nil : $0 } ?? defaultConfigPath
        let activeConfigPath = Self.canonicalConfigPath(activeConfigPathRaw)

        // Prefer an exact key for the selected path when a legacy store has
        // both it and a symlink alias. The merged result then starts with the
        // pins the active editor was already showing.
        let orderedKeys = values.keys.sorted { lhs, rhs in
            let leftIsActive = lhs == activeConfigPathRaw
            let rightIsActive = rhs == activeConfigPathRaw
            if leftIsActive != rightIsActive { return leftIsActive }
            return lhs < rhs
        }

        var stores: [String: StoredEditorPinnedActions] = [:]
        var needsRewrite = false
        var foundLegacyArrays = false

        for rawKey in orderedKeys {
            let key = Self.canonicalConfigPath(rawKey)
            guard !key.isEmpty,
                  let encoded = values[rawKey] as? Data else {
                needsRewrite = true
                continue
            }

            let entry: StoredEditorPinnedActions
            if let decoded = try? JSONDecoder().decode(StoredEditorPinnedActions.self, from: encoded) {
                entry = decoded
            } else if let pins = try? JSONDecoder().decode([EditorPinnedActionRef].self, from: encoded) {
                // Existing path-keyed preference format. Its original access
                // order was not saved, so the active path is promoted below
                // and remaining ties are resolved deterministically.
                entry = StoredEditorPinnedActions(pins: pins, lastUsed: 0)
                foundLegacyArrays = true
                needsRewrite = true
            } else {
                needsRewrite = true
                continue
            }

            guard !entry.pins.isEmpty else {
                needsRewrite = true
                continue
            }
            if key != rawKey { needsRewrite = true }

            if var existing = stores[key] {
                // Aliases have one canonical identity. Keep the preferred
                // source's order, then append pins present only in the other
                // value so canonicalization never silently loses a pin.
                for pin in entry.pins where !existing.pins.contains(pin) {
                    existing.pins.append(pin)
                }
                existing.lastUsed = max(existing.lastUsed, entry.lastUsed)
                stores[key] = existing
                needsRewrite = true
            } else {
                stores[key] = entry
            }
        }

        if foundLegacyArrays, var active = stores[activeConfigPath] {
            active.lastUsed = nextEditorPinnedUseOrdinal(in: &stores)
            stores[activeConfigPath] = active
        }

        if stores.count > Self.maxEditorPinnedConfigCount {
            needsRewrite = true
            trimEditorPinnedActions(&stores)
        }
        return (stores, needsRewrite)
    }

    private func nextEditorPinnedUseOrdinal(in stores: inout [String: StoredEditorPinnedActions]) -> UInt64 {
        let highest = stores.values.map(\.lastUsed).max() ?? 0
        guard highest == UInt64.max else { return highest + 1 }

        // A preference value should never make a later access look older
        // after integer wraparound. Rebase the bounded history if necessary.
        let orderedKeys = stores.keys.sorted { lhs, rhs in
            let leftUse = stores[lhs]?.lastUsed ?? 0
            let rightUse = stores[rhs]?.lastUsed ?? 0
            if leftUse != rightUse { return leftUse < rightUse }
            return lhs < rhs
        }
        for (offset, key) in orderedKeys.enumerated() {
            stores[key]?.lastUsed = UInt64(offset + 1)
        }
        return UInt64(orderedKeys.count + 1)
    }

    private func trimEditorPinnedActions(_ stores: inout [String: StoredEditorPinnedActions]) {
        while stores.count > Self.maxEditorPinnedConfigCount {
            guard let leastRecentlyUsed = stores.min(by: { lhs, rhs in
                if lhs.value.lastUsed != rhs.value.lastUsed {
                    return lhs.value.lastUsed < rhs.value.lastUsed
                }
                return lhs.key < rhs.key
            })?.key else {
                break
            }
            stores.removeValue(forKey: leastRecentlyUsed)
        }
    }

    private func persistEditorPinnedActions(_ stores: [String: StoredEditorPinnedActions]) {
        guard !stores.isEmpty else {
            userDefaults.removeObject(forKey: ConfigKeys.editorPinnedActionsByConfigPath)
            synchronize()
            return
        }

        var values: [String: Data] = [:]
        for (path, entry) in stores {
            guard let encoded = try? JSONEncoder().encode(entry) else { return }
            values[path] = encoded
        }
        userDefaults.set(values, forKey: ConfigKeys.editorPinnedActionsByConfigPath)
        synchronize()
    }
    
    // MARK: - Update System Methods
    
    /// Get last update check date
    func getLastCheckDate() -> Date? {
        let timestamp = userDefaults.double(forKey: UpdateKeys.lastCheckDate)
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }
    
    /// Set last update check date
    func setLastCheckDate(_ date: Date?) {
        if let date = date {
            userDefaults.set(date.timeIntervalSince1970, forKey: UpdateKeys.lastCheckDate)
        } else {
            userDefaults.removeObject(forKey: UpdateKeys.lastCheckDate)
        }
        synchronize()
    }
    
    /// Get last failed check date
    func getLastFailedCheckDate() -> Date? {
        let timestamp = userDefaults.double(forKey: UpdateKeys.lastFailedCheckDate)
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }
    
    /// Set last failed check date
    func setLastFailedCheckDate(_ date: Date?) {
        if let date = date {
            userDefaults.set(date.timeIntervalSince1970, forKey: UpdateKeys.lastFailedCheckDate)
        } else {
            userDefaults.removeObject(forKey: UpdateKeys.lastFailedCheckDate)
        }
        synchronize()
    }
    
    /// Get last reminder date
    func getLastReminderDate() -> Date? {
        let timestamp = userDefaults.double(forKey: UpdateKeys.lastReminderDate)
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }
    
    /// Set last reminder date
    func setLastReminderDate(_ date: Date?) {
        if let date = date {
            userDefaults.set(date.timeIntervalSince1970, forKey: UpdateKeys.lastReminderDate)
        } else {
            userDefaults.removeObject(forKey: UpdateKeys.lastReminderDate)
        }
        synchronize()
    }
    
    /// Get last reminded version
    func getLastRemindedVersion() -> String? {
        let version = userDefaults.string(forKey: UpdateKeys.lastRemindedVersion)
        return version?.isEmpty == false ? version : nil
    }
    
    /// Set last reminded version
    func setLastRemindedVersion(_ version: String?) {
        if let version = version {
            userDefaults.set(version, forKey: UpdateKeys.lastRemindedVersion)
        } else {
            userDefaults.removeObject(forKey: UpdateKeys.lastRemindedVersion)
        }
        synchronize()
    }
    
    // MARK: - Utility Methods
    
    /// Force synchronization to disk
    private func synchronize() {
        userDefaults.synchronize()
    }
    
    /// Clear all update-related UserDefaults (for debugging)
    func clearAllUpdateDefaults() {
        userDefaults.removeObject(forKey: UpdateKeys.lastCheckDate)
        userDefaults.removeObject(forKey: UpdateKeys.lastFailedCheckDate)
        userDefaults.removeObject(forKey: UpdateKeys.lastReminderDate)
        userDefaults.removeObject(forKey: UpdateKeys.lastRemindedVersion)
        synchronize()
        logDebug("All update-related UserDefaults cleared from unified domain")
    }
    
    /// Get debug state string for all preferences
    func getDebugStateString() -> String {
        var lines: [String] = []
        lines.append("=== UserDefaults State (Unified Domain) ===")
        lines.append("Suite: \(Self.suiteName)")
        
        // Configuration
        lines.append("")
        lines.append("Configuration:")
        if let configPath = getConfigPath() {
            lines.append("  Config Path: \(configPath)")
        } else {
            lines.append("  Config Path: (not set)")
        }
        
        // Update system
        lines.append("")
        lines.append("Update System:")
        if let lastCheck = getLastCheckDate() {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .medium
            lines.append("  Last Check: \(formatter.string(from: lastCheck))")
        } else {
            lines.append("  Last Check: (never)")
        }
        
        if let lastFailed = getLastFailedCheckDate() {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .medium
            lines.append("  Last Failed: \(formatter.string(from: lastFailed))")
        } else {
            lines.append("  Last Failed: (never)")
        }
        
        if let lastReminder = getLastReminderDate() {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .medium
            lines.append("  Last Reminder: \(formatter.string(from: lastReminder))")
        } else {
            lines.append("  Last Reminder: (never)")
        }
        
        if let lastVersion = getLastRemindedVersion() {
            lines.append("  Last Version: \(lastVersion)")
        } else {
            lines.append("  Last Version: (never)")
        }
        
        // Raw values for debugging
        lines.append("")
        lines.append("Raw UserDefaults values:")
        lines.append("  \(UpdateKeys.lastCheckDate): \(userDefaults.double(forKey: UpdateKeys.lastCheckDate))")
        lines.append("  \(UpdateKeys.lastFailedCheckDate): \(userDefaults.double(forKey: UpdateKeys.lastFailedCheckDate))")
        lines.append("  \(UpdateKeys.lastReminderDate): \(userDefaults.double(forKey: UpdateKeys.lastReminderDate))")
        lines.append("  \(UpdateKeys.lastRemindedVersion): \(userDefaults.string(forKey: UpdateKeys.lastRemindedVersion) ?? "nil")")
        
        lines.append("==========================================")
        
        return lines.joined(separator: "\n")
    }
    
    // MARK: - Migration
    
    /// One-time migration from scattered UserDefaults domains
    private func migrateFromScatteredDomains() {
        // Only migrate if we haven't done so before and we have scattered data
        let migrationKey = "com.macrowhisper.migration.completed"
        if userDefaults.bool(forKey: migrationKey) {
            return // Already migrated
        }
        
        var migratedAny = false
        
        // Try to migrate from various scattered domains
        let scatteredDomains: [UserDefaults] = [
            UserDefaults(suiteName: "test-macrowhisper") ?? UserDefaults.standard,
            UserDefaults(suiteName: "downloaded-macrowhisper") ?? UserDefaults.standard,
            UserDefaults.standard // This will check the standard domain too
        ]
        
        for sourceDefaults in scatteredDomains {
            
            // Migrate old version checker keys
            let oldKeys = [
                "macrowhisper.lastCheckDate",
                "macrowhisper.lastFailedCheckDate", 
                "macrowhisper.lastReminderDate",
                "macrowhisper.lastRemindedVersion"
            ]
            
            let newKeys = [
                UpdateKeys.lastCheckDate,
                UpdateKeys.lastFailedCheckDate,
                UpdateKeys.lastReminderDate,
                UpdateKeys.lastRemindedVersion
            ]
            
            for (oldKey, newKey) in zip(oldKeys, newKeys) {
                // Only migrate if we don't already have the new key and the old key exists
                if userDefaults.object(forKey: newKey) == nil {
                    if oldKey.contains("Version") {
                        // String value
                        if let value = sourceDefaults.string(forKey: oldKey) {
                            userDefaults.set(value, forKey: newKey)
                            migratedAny = true
                            logDebug("Migrated \(oldKey) -> \(newKey): \(value)")
                        }
                    } else {
                        // Double value (timestamp)
                        let value = sourceDefaults.double(forKey: oldKey)
                        if value > 0 {
                            userDefaults.set(value, forKey: newKey)
                            migratedAny = true
                            logDebug("Migrated \(oldKey) -> \(newKey): \(value)")
                        }
                    }
                }
            }
        }
        
        if migratedAny {
            logInfo("Successfully migrated UserDefaults from scattered domains to unified domain")
            synchronize()
        }
        
        // Mark migration as completed
        userDefaults.set(true, forKey: migrationKey)
        synchronize()
    }
}
