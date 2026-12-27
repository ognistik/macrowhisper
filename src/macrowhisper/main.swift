#!/usr/bin/env swift

import Foundation
import Swifter
import Dispatch
import Darwin
import UserNotifications
import ApplicationServices
import Cocoa
import Carbon.HIToolbox

let APP_VERSION = "2.3.1"
private let UNIX_PATH_MAX = 104

// Dependency version check - Swifter 1.5.0+ required
// If you encounter socket issues, verify Swifter version compatibility

// Global variable suppressConsoleLogging is imported from Logger.swift

// MARK: - Global instances and Thread-Safe State Management

/// Thread-safe state manager for global application state
/// Prevents race conditions on shared state accessed from multiple threads
class GlobalStateManager {
    private let queue = DispatchQueue(label: "com.macrowhisper.globalstate", attributes: .concurrent)
    
    // Private backing storage for thread-safe properties
    private var _disableUpdates: Bool = false
    private var _disableNotifications: Bool = false
    private var _autoReturnEnabled: Bool = false
    private var _scheduledActionName: String? = nil
    private var _autoReturnTimeoutTimer: Timer? = nil
    private var _scheduledActionTimeoutTimer: Timer? = nil
    private var _muteTriggersUntil: Date? = nil
    private var _actionDelayValue: Double? = nil
    private var _socketHealthTimer: Timer? = nil
    private var _lastDetectedFrontApp: NSRunningApplication? = nil
    
    // Thread-safe property accessors using concurrent queue with barriers for writes
    var disableUpdates: Bool {
        get { queue.sync { _disableUpdates } }
        set { queue.async(flags: .barrier) { self._disableUpdates = newValue } }
    }
    
    var disableNotifications: Bool {
        get { queue.sync { _disableNotifications } }
        set { queue.async(flags: .barrier) { self._disableNotifications = newValue } }
    }

    /// Applies startup notification policy synchronously.  The daemon may
    /// decide whether to show its one startup-only migration notice before
    /// asynchronous state updates have drained.
    func setNotificationsDisabledSynchronously(_ value: Bool) {
        queue.sync(flags: .barrier) {
            _disableNotifications = value
        }
    }
    
    var autoReturnEnabled: Bool {
        get { queue.sync { _autoReturnEnabled } }
        set { queue.async(flags: .barrier) { self._autoReturnEnabled = newValue } }
    }
    
    var scheduledActionName: String? {
        get { queue.sync { _scheduledActionName } }
        set { queue.async(flags: .barrier) { self._scheduledActionName = newValue } }
    }
    
    var autoReturnTimeoutTimer: Timer? {
        get { queue.sync { _autoReturnTimeoutTimer } }
        set { 
            queue.async(flags: .barrier) { 
                // Invalidate previous timer before setting new one
                self._autoReturnTimeoutTimer?.invalidate()
                self._autoReturnTimeoutTimer = newValue 
            } 
        }
    }
    
    var scheduledActionTimeoutTimer: Timer? {
        get { queue.sync { _scheduledActionTimeoutTimer } }
        set { 
            queue.async(flags: .barrier) { 
                // Invalidate previous timer before setting new one
                self._scheduledActionTimeoutTimer?.invalidate()
                self._scheduledActionTimeoutTimer = newValue 
            } 
        }
    }
    
    var actionDelayValue: Double? {
        get { queue.sync { _actionDelayValue } }
        set { queue.async(flags: .barrier) { self._actionDelayValue = newValue } }
    }

    var muteTriggersUntil: Date? {
        get { queue.sync { _muteTriggersUntil } }
        set { queue.async(flags: .barrier) { self._muteTriggersUntil = newValue } }
    }

    func clearMuteTriggersTimeout() {
        queue.async(flags: .barrier) {
            self._muteTriggersUntil = nil
        }
    }

    func setMuteTriggersTimeout(seconds: TimeInterval) {
        queue.async(flags: .barrier) {
            self._muteTriggersUntil = Date().addingTimeInterval(seconds)
        }
    }

    func isRuntimeMuteTriggersActive() -> Bool {
        queue.sync {
            guard let until = _muteTriggersUntil else { return false }
            return until > Date()
        }
    }

    func runtimeMuteTriggersRemainingSeconds() -> TimeInterval? {
        queue.sync {
            guard let until = _muteTriggersUntil else { return nil }
            let remaining = until.timeIntervalSinceNow
            return remaining > 0 ? remaining : nil
        }
    }
    
    var socketHealthTimer: Timer? {
        get { queue.sync { _socketHealthTimer } }
        set { 
            queue.async(flags: .barrier) { 
                // Invalidate previous timer before setting new one
                self._socketHealthTimer?.invalidate()
                self._socketHealthTimer = newValue 
            } 
        }
    }
    
    var lastDetectedFrontApp: NSRunningApplication? {
        get { queue.sync { _lastDetectedFrontApp } }
        set { queue.async(flags: .barrier) { self._lastDetectedFrontApp = newValue } }
    }
    
    /// Thread-safe method to atomically check and update autoReturn state
    func cancelAutoReturnIfEnabled(reason: String) -> Bool {
        return queue.sync(flags: .barrier) {
            if _autoReturnEnabled {
                _autoReturnEnabled = false
                _autoReturnTimeoutTimer?.invalidate()
                _autoReturnTimeoutTimer = nil
                logInfo("Auto-return cancelled due to: \(reason)")
                return true
            }
            return false
        }
    }
    
    /// Thread-safe method to atomically check and update scheduled action state
    func cancelScheduledActionIfSet(reason: String) -> String? {
        return queue.sync(flags: .barrier) {
            if let actionName = _scheduledActionName {
                _scheduledActionName = nil
                _scheduledActionTimeoutTimer?.invalidate()
                _scheduledActionTimeoutTimer = nil
                logInfo("Scheduled action '\(actionName)' cancelled due to: \(reason)")
                return actionName
            }
            return nil
        }
    }
    
    /// Thread-safe method to invalidate all timers during cleanup
    func invalidateAllTimers() {
        queue.async(flags: .barrier) {
            self._autoReturnTimeoutTimer?.invalidate()
            self._autoReturnTimeoutTimer = nil
            self._scheduledActionTimeoutTimer?.invalidate()
            self._scheduledActionTimeoutTimer = nil
            self._muteTriggersUntil = nil
            self._socketHealthTimer?.invalidate()
            self._socketHealthTimer = nil
        }
    }
}

// Global thread-safe state manager instance
let globalState = GlobalStateManager()

// Legacy global variables (non-thread-critical, kept for compatibility)
var globalConfigManager: ConfigurationManager?
var historyManager: HistoryManager?
var configManager: ConfigurationManager!
var recordingsWatcher: RecordingsFolderWatcher?
var superwhisperFolderWatcher: SuperwhisperFolderWatcher?

// Create default paths for logs
let logDirectory = ("~/Library/Logs/Macrowhisper" as NSString).expandingTildeInPath

// Initialize logger and notification manager
logger = Logger(logDirectory: logDirectory)
let notificationManager = NotificationManager()

let lockPath = "/tmp/macrowhisper.lock"

// Initialize socket communication
let configDir = ("~/.config/macrowhisper" as NSString).expandingTildeInPath
// Place the socket in /tmp with the user's UID to avoid issues with custom config locations
let uid = getuid()
let socketPath = "/tmp/macrowhisper-\(uid).sock"

let socketCommunication = SocketCommunication(socketPath: socketPath)

// MARK: - AutoReturn Management (Thread-Safe)
/// Cancels auto-return if currently enabled using thread-safe atomic operations
func cancelAutoReturn(reason: String) {
    _ = globalState.cancelAutoReturnIfEnabled(reason: reason)
}

// MARK: - Scheduled Action Management (Thread-Safe)
/// Cancels scheduled action if currently set using thread-safe atomic operations
func cancelScheduledAction(reason: String) {
    _ = globalState.cancelScheduledActionIfSet(reason: reason)
}

// MARK: - Timeout Management (Thread-Safe)
/// Starts auto-return timeout with thread-safe timer management
func startAutoReturnTimeout() {
    // Get timeout value from configuration
    let timeoutValue = globalConfigManager?.config.defaults.scheduledActionTimeout ?? 5.0
    
    // If timeout is 0, don't start timeout (no timeout)
    if timeoutValue == 0 {
        logDebug("Auto-return timeout disabled (scheduledActionTimeout = 0)")
        return
    }
    
    // Check if there are any active recording sessions - if so, don't start timeout
    if let watcher = recordingsWatcher, !watcher.hasActiveRecordingSessions() {
        // Start configurable timeout on main thread with thread-safe timer management
        DispatchQueue.main.async {
            guard globalState.autoReturnEnabled else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: timeoutValue, repeats: false) { [weak globalState] _ in
                // Use thread-safe atomic operation to check and cancel auto-return
                _ = globalState?.cancelAutoReturnIfEnabled(reason: "timed out after \(timeoutValue) seconds - no valid recording session detected")
            }
            
            // Thread-safe assignment of timer (automatically invalidates any previous timer)
            globalState.autoReturnTimeoutTimer = timer
            
            // Ensure timer is added to the main run loop
            RunLoop.main.add(timer, forMode: .common)
            // A recording may have appeared between the watcher-queue check
            // above and this main-queue callback. Assign before rechecking so
            // its startup cancellation and this check cannot leave a live timer.
            if recordingsWatcher?.hasActiveRecordingSessions() == true {
                cancelAutoReturnTimeout()
                return
            }
            logDebug("Auto-return timeout timer started (\(timeoutValue) seconds)")
        }
    } else {
        logDebug("Auto-return timeout not started - recording session already in progress")
    }
}

/// Starts scheduled action timeout with thread-safe timer management
func startScheduledActionTimeout() {
    // Get timeout value from configuration
    let timeoutValue = globalConfigManager?.config.defaults.scheduledActionTimeout ?? 5.0
    
    // If timeout is 0, don't start timeout (no timeout)
    if timeoutValue == 0 {
        logDebug("Scheduled action timeout disabled (scheduledActionTimeout = 0)")
        return
    }
    
    // Check if there are any active recording sessions - if so, don't start timeout
    if let watcher = recordingsWatcher, !watcher.hasActiveRecordingSessions() {
        // Start configurable timeout on main thread with thread-safe timer management
        DispatchQueue.main.async {
            guard globalState.scheduledActionName != nil else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: timeoutValue, repeats: false) { [weak globalState] _ in
                // Use thread-safe atomic operation to check and cancel scheduled action
                _ = globalState?.cancelScheduledActionIfSet(reason: "timed out after \(timeoutValue) seconds - no valid recording session detected")
            }
            
            // Thread-safe assignment of timer (automatically invalidates any previous timer)
            globalState.scheduledActionTimeoutTimer = timer
            
            // Ensure timer is added to the main run loop
            RunLoop.main.add(timer, forMode: .common)
            if recordingsWatcher?.hasActiveRecordingSessions() == true {
                cancelScheduledActionTimeout()
                return
            }
            logDebug("Scheduled action timeout timer started (\(timeoutValue) seconds)")
        }
    } else {
        logDebug("Scheduled action timeout not started - recording session already in progress")
    }
}

/// Cancels auto-return timeout timer using thread-safe operations
func cancelAutoReturnTimeout() {
    if globalState.autoReturnTimeoutTimer != nil {
        logDebug("Cancelling auto-return timeout timer")
    }
    // Thread-safe timer cancellation (setting to nil automatically invalidates)
    globalState.autoReturnTimeoutTimer = nil
}

/// Cancels scheduled action timeout timer using thread-safe operations
func cancelScheduledActionTimeout() {
    if globalState.scheduledActionTimeoutTimer != nil {
        logDebug("Cancelling scheduled action timeout timer")
    }
    // Thread-safe timer cancellation (setting to nil automatically invalidates)
    globalState.scheduledActionTimeoutTimer = nil
}

// MARK: - Helper functions for logging and notifications
// Utility function to expand tilde in paths
func expandTilde(_ path: String) -> String {
    return (path as NSString).expandingTildeInPath
}

func parseMuteTriggersDurationSeconds(_ rawValue: String) -> Double? {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmed.isEmpty else { return nil }

    let pattern = #"^([0-9]+(?:\.[0-9]+)?)([smh]?)$"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
    guard let match = regex.firstMatch(in: trimmed, options: [], range: nsRange),
          let valueRange = Range(match.range(at: 1), in: trimmed),
          let unitRange = Range(match.range(at: 2), in: trimmed),
          let value = Double(trimmed[valueRange]) else {
        return nil
    }

    guard value > 0 else { return nil }
    let unit = String(trimmed[unitRange])
    switch unit {
    case "", "s":
        return value
    case "m":
        return value * 60.0
    case "h":
        return value * 3600.0
    default:
        return nil
    }
}

// SAFETY: Track the last notification time to prevent spam
private var lastMissingFolderNotification: Date = Date.distantPast
private let notificationCooldown: TimeInterval = 300.0 // 5 minutes
private let watchPathRecoveryRetryDelays: [TimeInterval] = [0, 1, 3, 10, 30]
private var watchPathRecoveryWorkItems: [DispatchWorkItem] = []
private var watchPathRecoveryMaintenanceTimer: Timer?

private func configuredRecordingsFolderExists() -> Bool {
    let watchPath = expandTilde(configManager.config.defaults.watch)
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: "\(watchPath)/recordings", isDirectory: &isDirectory) && isDirectory.boolValue
}

private func cancelWatchPathRecoveryRetries() {
    watchPathRecoveryWorkItems.forEach { $0.cancel() }
    watchPathRecoveryWorkItems.removeAll()
}

private func stopPersistentWatchPathRecovery() {
    watchPathRecoveryMaintenanceTimer?.invalidate()
    watchPathRecoveryMaintenanceTimer = nil
    superwhisperFolderWatcher?.stop()
    superwhisperFolderWatcher = nil
}

private func beginPersistentWatchPathRecovery() {
    stopPersistentWatchPathRecovery()

    let configuredWatchPath = expandTilde(configManager.config.defaults.watch)
    superwhisperFolderWatcher = makeSuperwhisperFolderWatcher(parentPath: configuredWatchPath) {
        DispatchQueue.main.async {
            stopPersistentWatchPathRecovery()
            logInfo("Configured Superwhisper recordings folder returned at \(configuredWatchPath)")
            configManager.onConfigChanged?("watchPathChanged")
        }
    }
    superwhisperFolderWatcher?.start()

    // Superwhisper may be updated later to point at an unrelated custom folder.
    // One check per minute only while recovery is needed keeps that case working
    // without adding permanent polling during normal operation.
    let timer = Timer(timeInterval: 60, repeats: true) { _ in
        if attemptWatchPathRecovery(reason: "the recovery wait check found Superwhisper's folder") {
            stopPersistentWatchPathRecovery()
            // The committed transaction publishes the configuration callback.
        } else if configuredRecordingsFolderExists() {
            stopPersistentWatchPathRecovery()
            configManager.onConfigChanged?("watchPathChanged")
        }
    }
    timer.tolerance = 10
    watchPathRecoveryMaintenanceTimer = timer
    RunLoop.main.add(timer, forMode: .common)
    logInfo("Macrowhisper is waiting for the configured recordings folder or a valid Superwhisper folder setting")
}

@discardableResult
private func attemptWatchPathRecovery(reason: String) -> Bool {
    let previousWatchPath = configManager.config.defaults.watch
    guard let recoveredWatchPath = AppConfiguration.resolvedWatchPathForRecovery(
        configuredWatchPath: previousWatchPath
    ) else {
        return false
    }

    do {
        try configManager.mutateConfiguration(reason: "watchPathChanged") { candidate in
            // Recovery was resolved from this path. A newer selection wins.
            guard candidate.defaults.watch == previousWatchPath else {
                throw ConfigurationManager.ConfigurationError.invalidJSON("Watch path changed during recovery")
            }
            candidate.defaults.watch = recoveredWatchPath
        }
        logInfo("Recovered Superwhisper watch path from '\(previousWatchPath)' to '\(recoveredWatchPath)' (\(reason))")
        notify(
            title: "Macrowhisper - Folder Updated",
            message: "Superwhisper's folder moved. Macrowhisper updated its watch path to \(recoveredWatchPath)."
        )
        return true
    } catch {
        logError("Failed to save recovered Superwhisper watch path: \(error.localizedDescription)")
        return false
    }
}

private func scheduleWatchPathRecovery(reason: String) {
    cancelWatchPathRecoveryRetries()

    recordingsWatcher?.stop()
    recordingsWatcher = nil
    stopPersistentWatchPathRecovery()

    logInfo("Starting bounded Superwhisper path recovery after \(reason)")

    for (index, delay) in watchPathRecoveryRetryDelays.enumerated() {
        var workItem: DispatchWorkItem!
        workItem = DispatchWorkItem {
            guard !workItem.isCancelled else { return }

            if attemptWatchPathRecovery(reason: reason) {
                cancelWatchPathRecoveryRetries()
                stopPersistentWatchPathRecovery()
                // The committed transaction publishes the configuration callback.
                return
            }

            // The original folder may have returned without requiring a config change.
            if configuredRecordingsFolderExists() {
                cancelWatchPathRecoveryRetries()
                stopPersistentWatchPathRecovery()
                configManager.onConfigChanged?("watchPathChanged")
                return
            }

            if index == watchPathRecoveryRetryDelays.count - 1 {
                watchPathRecoveryWorkItems.removeAll()
                let now = Date()
                if now.timeIntervalSince(lastMissingFolderNotification) > notificationCooldown {
                    notify(
                        title: "Macrowhisper - Folder Missing",
                        message: "Superwhisper's recordings folder could not be found. Check Superwhisper's folder setting or defaults.watch."
                    )
                    lastMissingFolderNotification = now
                }
                logWarning("Bounded Superwhisper path recovery ended without finding a valid recordings folder")
                beginPersistentWatchPathRecovery()
            }
        }
        watchPathRecoveryWorkItems.append(workItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }
}

private func makeRecordingsWatcher(
    basePath: String,
    historyManager: HistoryManager,
    versionChecker: VersionChecker?
) -> RecordingsFolderWatcher? {
    RecordingsFolderWatcher(
        basePath: basePath,
        configManager: configManager,
        historyManager: historyManager,
        socketCommunication: socketCommunication,
        versionChecker: versionChecker,
        onWatchedFolderInvalidated: { invalidatedPath in
            DispatchQueue.main.async {
                scheduleWatchPathRecovery(reason: "the watched folder moved or disappeared from \(invalidatedPath)")
            }
        }
    )
}

private func makeSuperwhisperFolderWatcher(
    parentPath: String,
    onRecordingsFolderAppeared: @escaping () -> Void
) -> SuperwhisperFolderWatcher {
    SuperwhisperFolderWatcher(
        parentPath: parentPath,
        onParentFolderInvalidated: { invalidatedPath in
            DispatchQueue.main.async {
                scheduleWatchPathRecovery(reason: "the expected Superwhisper folder moved or disappeared from \(invalidatedPath)")
            }
        },
        onRecordingsFolderAppeared: onRecordingsFolderAppeared
    )
}

func checkWatcherAvailability() -> Bool {
    let watchPath = expandTilde(configManager.config.defaults.watch)
    let exists = FileManager.default.fileExists(atPath: watchPath)
    
    if !exists {
        logWarning("Superwhisper folder not found at: \(watchPath)")
        
        // SAFETY: Only notify if enough time has passed since last notification
        let now = Date()
        if now.timeIntervalSince(lastMissingFolderNotification) > notificationCooldown {
            notify(title: "Macrowhisper", message: "Superwhisper folder not found. Please check the path and restart service or reload config.")
            lastMissingFolderNotification = now
        }
        return false
    }
    
    return exists
}

func initializeWatcher(_ path: String, versionChecker: VersionChecker? = nil) {
    let expandedPath = expandTilde(path)
    let recordingsPath = "\(expandedPath)/recordings"
    
    if !FileManager.default.fileExists(atPath: recordingsPath) {
        logWarning("Recordings folder not found at \(recordingsPath)")
        notify(title: "Macrowhisper", message: "Recordings folder not found. Please check the path.")
        
        // Update config to disable watcher
        configManager.updateFromCommandLine(watcher: false)
        return
    }
    
    guard let historyManager = historyManager else {
        logError("History manager not initialized. Cannot initialize watcher.")
        return
    }
    
    recordingsWatcher = makeRecordingsWatcher(basePath: expandedPath, historyManager: historyManager, versionChecker: versionChecker)
    if recordingsWatcher == nil {
        logWarning("Failed to initialize recordings folder watcher")
        notify(title: "Macrowhisper", message: "Failed to initialize watcher")
        
        // Update config to disable watcher
        configManager.updateFromCommandLine(watcher: false)
    } else {
        logDebug("Watching recordings folder at \(recordingsPath)")
        recordingsWatcher?.start()
    }
}

func rearmFilesystemWatchersAfterWake(versionChecker: VersionChecker? = nil) {
    _ = attemptWatchPathRecovery(reason: "system wake")
    let currentWatchPath = expandTilde(configManager.config.defaults.watch)
    let recordingsPath = "\(currentWatchPath)/recordings"

    logDebug("Re-arming filesystem watchers after wake for path: \(currentWatchPath)")

    recordingsWatcher?.stop()
    recordingsWatcher = nil
    stopPersistentWatchPathRecovery()

    guard let currentHistoryManager = historyManager else {
        logError("History manager not initialized. Cannot re-arm watchers after wake.")
        return
    }

    // A recovery transaction also queues a configuration callback. This wake
    // flow is already rebuilding the watcher for the committed path.
    lastWatchPath = currentWatchPath

    if FileManager.default.fileExists(atPath: recordingsPath) {
        recordingsWatcher = makeRecordingsWatcher(basePath: currentWatchPath, historyManager: currentHistoryManager, versionChecker: versionChecker)
        if recordingsWatcher == nil {
            logWarning("Failed to re-arm recordings folder watcher after wake")
        } else {
            logDebug("Re-armed recordings folder watcher after wake at \(recordingsPath)")
            recordingsWatcher?.start()
        }
    } else {
        logWarning("Recordings folder not found after wake at \(recordingsPath). Waiting for it to appear.")
        beginPersistentWatchPathRecovery()
    }
}

func acquireSingleInstanceLock(lockFilePath: String) -> Bool {
    // Try to create and lock the file
    let fd = open(lockFilePath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    if fd == -1 {
        logWarning("Could not open lock file: \(lockFilePath)")
        notify(title: "Macrowhisper", message: "Could not open lock file.")
        return false
    }

    // Try to acquire exclusive lock, non-blocking
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
        close(fd)
        // Another instance is running
        print("Another instance of macrowhisper is already running.")
        print("Use 'macrowhisper --help' for info on usage.")
        return false
    }

    // Keep fd open for the lifetime of the process to hold the lock
    return true
}

func checkSocketHealth() -> Bool {
    // Ensure socket communication is properly initialized
    guard globalConfigManager != nil else {
        logDebug("Socket health check skipped - configuration manager not ready")
        return false
    }
    
    // Try to send a simple status command to yourself
    return socketCommunication.sendCommand(.status) != nil
}

func recoverSocket() {
    logDebug("Attempting to recover socket connection...")
    
    // Cancel and close existing socket
    socketCommunication.stopServer()
    
    // Remove socket file
    if FileManager.default.fileExists(atPath: socketPath) {
        do {
            try FileManager.default.removeItem(atPath: socketPath)
            logDebug("Removed existing socket file during recovery")
        } catch {
            logError("Failed to remove socket file during recovery: \(error)")
        }
    }
    
    // Brief delay to ensure socket cleanup
    Thread.sleep(forTimeInterval: 0.5)
    
    // Restart the server on the EXISTING global socket instance
    if let configManager = globalConfigManager {
        socketCommunication.startServer(configManager: configManager)
        logDebug("Socket server restarted after recovery attempt")
        
        // Verify recovery was successful
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if checkSocketHealth() {
                logInfo("Socket recovery successful")
            } else {
                logError("Socket recovery failed - health check still failing")
            }
        }
    } else {
        logError("Failed to restart socket server: globalConfigManager is nil")
        
        // Try to create a new configuration manager as fallback
        let fallbackConfigManager = ConfigurationManager(configPath: nil)
        socketCommunication.startServer(configManager: fallbackConfigManager)
        globalConfigManager = fallbackConfigManager
        logDebug("Socket server restarted with fallback configuration manager")
        
        // Verify fallback recovery was successful
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if checkSocketHealth() {
                logInfo("Socket recovery with fallback configuration successful")
            } else {
                logError("Socket recovery with fallback configuration failed")
            }
        }
    }
}

func registerForSleepWakeNotifications(versionChecker: VersionChecker? = nil) {
    logDebug("Registering for sleep/wake notifications")
    
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
        forName: NSWorkspace.didWakeNotification,
        object: nil,
        queue: .main
    ) { _ in
        logDebug("System woke from sleep, restarting socket health monitor and re-arming filesystem watchers")
        startSocketHealthMonitor()
        rearmFilesystemWatchersAfterWake(versionChecker: versionChecker)
    }

    center.addObserver(
        forName: NSWorkspace.willSleepNotification,
        object: nil,
        queue: .main
    ) { _ in
        logDebug("System going to sleep, stopping socket health monitor")
        stopSocketHealthMonitor()
    }
}

/// Starts socket health monitoring with thread-safe timer management
func startSocketHealthMonitor() {
    let timer = Timer.scheduledTimer(withTimeInterval: 300.0, repeats: true) { _ in
        logDebug("Performing periodic socket health check")
        if !checkSocketHealth() {
            logWarning("Socket appears to be unhealthy, attempting recovery")
            recoverSocket()
        }
    }
    timer.tolerance = 10.0
    
    // Thread-safe assignment of timer (automatically invalidates any previous timer)
    globalState.socketHealthTimer = timer
    RunLoop.main.add(timer, forMode: .common)
    logDebug("Socket health monitor started")
}

/// Stops socket health monitoring using thread-safe operations
func stopSocketHealthMonitor() {
    // Thread-safe timer cancellation (setting to nil automatically invalidates)
    globalState.socketHealthTimer = nil
    logDebug("Socket health monitor stopped")
}

// ---- QUICK COMMANDS: These should never start the daemon ----
let args = CommandLine.arguments

// Transcription is a single daemon request. Validate before other commands can
// consume its arguments or start the daemon.
if args.contains("--transcribe") {
    suppressConsoleLogging = true
    let arguments: [String: String]?
    do {
        arguments = try TranscriptionRequest.arguments(args, currentDirectory: FileManager.default.currentDirectoryPath)
    } catch {
        fputs("\(error.localizedDescription)\n", stderr)
        exit(1)
    }
    guard let response = socketCommunication.sendCommand(.transcribe, arguments: arguments) else {
        fputs("macrowhisper is not running. Start it first.\n", stderr)
        exit(1)
    }
    guard response == "OK" else {
        let message = response.hasPrefix("ERROR: ") ? String(response.dropFirst(7)) : response
        fputs("\(message)\n", stderr)
        exit(1)
    }
    print("Opened audio in Superwhisper.")
    exit(0)
}

private struct EditorBootstrapCLIResponse: Decodable {
    let address: String
    let bootstrapURL: String
    let expiresAt: TimeInterval
}

private func editorCommandFailure(_ message: String) -> Never {
    fputs("\(message)\n", stderr)
    exit(1)
}

private struct SocketEditorPortCLIDaemon: EditorPortCLIDaemon, EditorAccessCLIDaemon {
    let communication: SocketCommunication

    func probeDaemonStatus() -> EditorPortCLIDaemonStatus {
        switch communication.probeDaemonStatus() {
        case .running:
            return .running
        case .stopped:
            return .stopped
        case .ambiguous(let detail):
            return .ambiguous(detail)
        }
    }

    func getEditorPortStatus() -> String? {
        communication.sendCommand(.editorPortStatus)
    }

    func setEditorPort(_ port: UInt16) -> String? {
        communication.sendCommand(.setEditorPort, arguments: ["port": String(port)])
    }

    func resetEditorPort() -> String? {
        communication.sendCommand(.resetEditorPort)
    }

    func getEditorAccessStatus() -> String? {
        communication.sendCommand(.editorAccessStatus)
    }

    func setEditorEnabled(_ enabled: Bool) -> String? {
        communication.sendCommand(enabled ? .enableEditor : .disableEditor)
    }
}

// Handle verbose logging for quick commands too
if args.contains("--verbose") {
    logger.setConsoleLogLevel(.debug)
}

// Always available commands (work without daemon)
if args.contains("-h") || args.contains("--help") {
    printHelp()
    exit(0)
}
if args.contains("-v") || args.contains("--version") {
    print("macrowhisper version \(APP_VERSION)")
    exit(0)
}

if args.contains("--debug-ax-tree") {
    suppressConsoleLogging = false
    logger.setConsoleLogLevel(.info)
    // Quick commands run before config load; force unredacted output for this diagnostic command.
    redactedLogsEnabled = false
    debugDumpFrontAppAccessibilityTree(maxDepth: 8)
    exit(0)
}

// Editor access can be switched without starting or restarting automation.
do {
    let handler = EditorAccessCLIHandler(
        preferences: { UserDefaultsManager.shared },
        daemon: { SocketEditorPortCLIDaemon(communication: SocketCommunication(socketPath: socketPath)) }
    )
    if let outcome = try handler.execute(arguments: Array(args.dropFirst())) {
        switch outcome {
        case .success(let output):
            print(output)
            exit(0)
        case .failure(let message):
            editorCommandFailure(message)
        }
    }
} catch {
    editorCommandFailure(error.localizedDescription)
}

// Editor-port preferences are quick commands. If the daemon is running,
// apply the listener change there so UserDefaults is written only after a
// successful rebind. Otherwise, save the value for its next start.
do {
    let handler = EditorPortCLIHandler(
        preferences: { UserDefaultsManager.shared },
        daemon: { SocketEditorPortCLIDaemon(communication: SocketCommunication(socketPath: socketPath)) }
    )
    if let outcome = try handler.execute(arguments: Array(args.dropFirst())) {
        switch outcome {
        case .success(let output):
            print(output)
            exit(0)
        case .failure(let message):
            editorCommandFailure(message)
        }
    }
} catch {
    editorCommandFailure(error.localizedDescription)
}

// Editor opening commands are deliberately handled before lock acquisition or
// daemon startup. They must talk to the existing same-user daemon rather than
// creating a second process with a competing configuration/socket.
do {
    if let editorCommand = try EditorCommandCLI.parse(arguments: Array(args.dropFirst())) {
        guard UserDefaultsManager.shared.isEditorEnabled() else {
            editorCommandFailure("The browser editor is disabled. Run --editor enable to turn it on.")
        }
        let editorCommunication = SocketCommunication(socketPath: socketPath)
        guard let bootstrapResponse = editorCommunication.sendCommand(.editorBootstrap) else {
            editorCommandFailure("The running macrowhisper daemon could not provide an editor URL. Start the daemon and try again.")
        }
        if bootstrapResponse.hasPrefix("ERROR:") {
            editorCommandFailure(String(bootstrapResponse.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces))
        }
        guard let responseData = bootstrapResponse.data(using: .utf8),
              let payload = try? JSONDecoder().decode(EditorBootstrapCLIResponse.self, from: responseData),
              !payload.bootstrapURL.isEmpty,
              URL(string: payload.bootstrapURL) != nil else {
            editorCommandFailure("The running macrowhisper daemon could not provide an editor URL. Start the daemon and try again.")
        }

        if editorCommand == .printURL {
            // This is intentionally the only command that prints the credential
            // URL. It is supplied for scripts; --editor output remains a clean
            // address and opens the browser directly.
            print(payload.bootstrapURL)
        } else {
            guard let editorURL = URL(string: payload.bootstrapURL),
                  NSWorkspace.shared.open(editorURL) else {
                editorCommandFailure("Could not open the editor URL. Copy a fresh URL from --editor url into a browser.")
            }
            print("Opened the Macrowhisper editor at \(payload.address)")
        }
        exit(0)
    }
} catch {
    editorCommandFailure(error.localizedDescription)
}

// Config management commands (work without daemon)
func applyConfigPathToRunningDaemonIfAvailable(_ normalizedPath: String) -> Bool {
    let socketCommunication = SocketCommunication(socketPath: socketPath)
    guard socketCommunication.sendCommand(.status) != nil else {
        return false
    }

    let arguments = ["path": normalizedPath]
    if let response = socketCommunication.sendCommand(.switchConfigPath, arguments: arguments) {
        print(response)
    } else {
        print("Failed to switch configuration path in running instance.")
        exit(1)
    }
    return true
}

if args.contains("--reveal-config") {
    // Determine the config file path using the same logic as ConfigurationManager
    let configArgIndex = args.firstIndex(where: { $0 == "--config" })
    var configPath: String
    
    if let index = configArgIndex, index + 1 < args.count {
        // Use explicit --config path
        configPath = ConfigurationManager.normalizeConfigPath(args[index + 1])
    } else {
        // Use the effective config path (saved preference or default)
        configPath = ConfigurationManager.getEffectiveConfigPath()
    }
    
    let expandedPath = configPath
    
    // Check if config file exists, if not create it with the same shared helper
    // used by startup and the other configuration commands.
    if !FileManager.default.fileExists(atPath: expandedPath) {
        print("Configuration file not found. Creating default configuration at: \(expandedPath)")
        guard ConfigurationManager.ensureConfigFileExists(at: expandedPath) else {
            print("Failed to create default configuration at: \(expandedPath)")
            exit(1)
        }
        print("Default configuration created successfully.")
    }
    
    // Use AppleScript to reveal the file in Finder
    let script = """
    tell application "Finder"
        reveal POSIX file "\(expandedPath)" as alias
        activate
    end tell
    """
    
    if let appleScript = NSAppleScript(source: script) {
        var error: NSDictionary?
        appleScript.executeAndReturnError(&error)
        
        if let error = error {
            print("Failed to reveal config file in Finder: \(error)")
            exit(1)
        } else {
            print("Configuration file revealed in Finder: \(expandedPath)")
            exit(0)
        }
    } else {
        print("Failed to create AppleScript to reveal config file")
        exit(1)
    }
}

if args.contains("--set-config") {
    let setConfigIndex = args.firstIndex(where: { $0 == "--set-config" })
    if let index = setConfigIndex, index + 1 < args.count {
        let newPath = args[index + 1]
        let normalizedPath = ConfigurationManager.normalizeConfigPath(newPath)
        guard ConfigurationManager.setDefaultConfigPath(normalizedPath) else {
            print("Error: Cannot access or create directory for config path: \(newPath)")
            exit(1)
        }
        guard ConfigurationManager.ensureConfigFileExists(at: normalizedPath) else {
            print("Error: Failed to create configuration file at: \(normalizedPath)")
            exit(1)
        }

        if !applyConfigPathToRunningDaemonIfAvailable(normalizedPath) {
            print("Config path set to: \(normalizedPath)")
            print("This path will be used when macrowhisper starts next.")
        }
    } else {
        print("Missing path after --set-config")
        exit(1)
    }
    exit(0)
}

if args.contains("--reset-config") {
    ConfigurationManager.resetToDefaultConfigPath()
    let defaultPath = ("~/.config/macrowhisper/macrowhisper.json" as NSString).expandingTildeInPath
    guard ConfigurationManager.ensureConfigFileExists(at: defaultPath) else {
        print("Error: Failed to create default configuration at: \(defaultPath)")
        exit(1)
    }
    if !applyConfigPathToRunningDaemonIfAvailable(defaultPath) {
        print("Config path reset to default: \(defaultPath)")
        print("This path will be used when macrowhisper starts next.")
    }
    exit(0)
}

if args.contains("--validate-config") {
    let configArgIndex = args.firstIndex(where: { $0 == "--config" })
    let configPath: String
    if let index = configArgIndex, index + 1 < args.count {
        configPath = ConfigurationManager.normalizeConfigPath(args[index + 1])
    } else {
        configPath = ConfigurationManager.getEffectiveConfigPath()
    }

    let report = ConfigurationManager.validateConfig(at: configPath)
    if report.isValid {
        print("Configuration is valid: \(report.configPath)")
        exit(0)
    }

    print("Configuration invalid (\(report.issues.count) issues): \(report.configPath)")
    for issue in report.issues {
        print("[\(issue.kind.rawValue)] \(issue.path): \(issue.message)")
    }
    exit(1)
}

// Persist --config path immediately and apply it live if a daemon is running.
if args.contains("--config") {
    let configArgIndex = args.firstIndex(where: { $0 == "--config" })
    if let index = configArgIndex, index + 1 < args.count {
        let explicitPath = args[index + 1]
        let normalizedPath = ConfigurationManager.normalizeConfigPath(explicitPath)
        guard ConfigurationManager.setDefaultConfigPath(normalizedPath) else {
            print("Error: Cannot access or create directory for config path: \(explicitPath)")
            exit(1)
        }
        guard ConfigurationManager.ensureConfigFileExists(at: normalizedPath) else {
            print("Error: Failed to create configuration file at: \(normalizedPath)")
            exit(1)
        }
        if applyConfigPathToRunningDaemonIfAvailable(normalizedPath) {
            exit(0)
        }
    } else {
        print("Missing path after --config")
        exit(1)
    }
}

if args.contains("--get-config") {
    let effectivePath = ConfigurationManager.getEffectiveConfigPath()
    if let savedPath = ConfigurationManager.getSavedConfigPath() {
        print("Saved config path: \(savedPath)")
    } else {
        print("Using default config path: \(effectivePath)")
    }
    exit(0)
}

if args.contains("--update-config") {
    let configPath = ConfigurationManager.getEffectiveConfigPath()
    
    // Check if config file exists
    if !FileManager.default.fileExists(atPath: configPath) {
        print("❌ Configuration file not found at: \(configPath)")
        print("Use --reveal-config to create a default configuration file first.")
        exit(1)
    }
    
    // Create a temporary configuration manager to perform the update
    let tempConfigManager = ConfigurationManager(configPath: configPath)
    
    switch tempConfigManager.migrateConfigurationIfNeeded() {
    case .migrated:
        print("✅ Configuration migrated successfully")
        print("Your existing settings have been preserved")
        print("Updated: \(configPath)")
    case .alreadyCurrent:
        print("Configuration is already up to date")
        print("Unchanged: \(configPath)")
    case .failed:
        print("❌ Failed to update configuration file")
        print("Check the logs for configuration, backup, or file-access errors before trying again")
        exit(1)
    }
    exit(0)
}



if args.contains("--schema-info") {
    let configPath = ConfigurationManager.getEffectiveConfigPath()
    let hasSchema = SchemaManager.hasSchemaReference(configPath: configPath)
    
    print("JSON Schema Information:")
    print("  Config file: \(configPath)")
    print("  Has schema reference: \(hasSchema ? "Yes" : "No")")
    print("")
    
    // Debug: Show the paths being checked
    print("Debug - Paths being checked:")
    SchemaManager.debugSchemaPaths()
    print("")
    
    if let localSchemaPath = SchemaManager.findSchemaPath() {
        print("  Local schema file: \(localSchemaPath)")
        print("  Status: ✅ Schema available for IDE integration")
        
        if let schemaReference = SchemaManager.getSchemaReference() {
            print("  Schema reference: \(schemaReference)")
        }
        
        if !hasSchema {
            print("")
            print("IDE validation will be enabled automatically when the service runs.")
        }
    } else {
        print("  Local schema file: ❌ Not found")
        print("  Status: Schema file missing - IDE integration not available")
        print("")
        print("To fix this:")
        print("  • If installed via Homebrew: brew reinstall macrowhisper")
        print("  • If installed manually: ensure macrowhisper-schema.json is alongside the binary")
    }
    
    exit(0)
}

// Service management commands (work without daemon)
if args.contains("--install-service") {
    suppressConsoleLogging = true
    let serviceManager = ServiceManager()
    let result = serviceManager.installService()
    if result.success {
        print(result.message)
    } else {
        print(result.message)
        exit(1)
    }
    exit(0)
}

if args.contains("--start-service") {
    suppressConsoleLogging = true
    let serviceManager = ServiceManager()
    let result = serviceManager.startService(stopForeground: true)
    if result.success {
        print(result.message)
    } else {
        print(result.message)
        exit(1)
    }
    exit(0)
}

if args.contains("--stop-service") {
    suppressConsoleLogging = true
    let serviceManager = ServiceManager()
    
    // Try to stop the service first
    let serviceResult = serviceManager.stopService()
    var stoppedService = false
    
    if serviceResult.success && serviceResult.message != "Service is not running" {
        print("Service stopped: \(serviceResult.message)")
        stoppedService = true
    }
    
    // Also try to stop any running daemon instance
    let daemonResult = serviceManager.stopRunningDaemon()
    if daemonResult.success && daemonResult.message != "No running daemon instance found" {
        print("Daemon stopped: \(daemonResult.message)")
        stoppedService = true
    }
    
    if !stoppedService {
        if serviceResult.success {
            print("Service is not running")
        } else {
            print(serviceResult.message)
            exit(1)
        }
    }
    exit(0)
}

if args.contains("--restart-service") {
    suppressConsoleLogging = true
    let serviceManager = ServiceManager()
    let result = serviceManager.restartService()
    if result.success {
        print(result.message)
    } else {
        print(result.message)
        exit(1)
    }
    exit(0)
}

if args.contains("--uninstall-service") {
    suppressConsoleLogging = true
    let serviceManager = ServiceManager()
    let result = serviceManager.uninstallService()
    if result.success {
        print(result.message)
    } else {
        print(result.message)
        exit(1)
    }
    exit(0)
}

if args.contains("--service-status") {
    let serviceManager = ServiceManager()
    print(serviceManager.getServiceStatus(queryDaemon: true))
    exit(0)
}

// Commands that require a running daemon
let requireDaemonCommands = [
    "-s", "--status", "--reset-clipboard", "--get-icon", "--list-inserts",
    "--check-updates", "--auto-return", "--schedule-action", "--mute-triggers", "--add-url", 
    "--add-shortcut", "--add-shell", "--add-as", "--add-insert", 
    "--remove-action",
    // New unified action commands
    "--list-actions", "--list-urls", "--list-shortcuts", "--list-shell", 
    "--list-as", "--exec-action", "--run-auto", "--get-action", "--copy-action", "--action",
    "--folder-name", "--folder-path"
]

// Check if any of the commands that require a daemon are present
let hasDaemonCommand = requireDaemonCommands.contains { args.contains($0) }

if hasDaemonCommand {
    // Suppress console logging for cleaner output unless verbose mode is enabled
    if !verboseLogging {
        suppressConsoleLogging = true
    }
    
    let socketCommunication = SocketCommunication(socketPath: socketPath)
    var metaOverrideValue: String? = nil

    if let metaIndex = args.firstIndex(where: { $0 == "--meta" }) {
        guard metaIndex + 1 < args.count, !args[metaIndex + 1].starts(with: "--") else {
            print("Missing value after --meta")
            exit(1)
        }
        var rawMetaValue = args[metaIndex + 1]
        let shouldTreatAsPath = rawMetaValue.contains("/") || rawMetaValue.hasPrefix("~") || rawMetaValue.hasPrefix(".")
        if shouldTreatAsPath && !rawMetaValue.hasPrefix("/") && !rawMetaValue.hasPrefix("~") {
            let currentDirectory = FileManager.default.currentDirectoryPath
            rawMetaValue = URL(fileURLWithPath: currentDirectory).appendingPathComponent(rawMetaValue).standardizedFileURL.path
        }
        metaOverrideValue = rawMetaValue
    }
    
    // Check for status command first (has different error message)
    if args.contains("-s") || args.contains("--status") {
        if let response = socketCommunication.sendCommand(.status) {
            print(response)
        } else {
            print("macrowhisper is not running.")
        }
        exit(0)
    }
    
    // For all other commands, check if daemon is running first
    if socketCommunication.sendCommand(.status) == nil {
        print("macrowhisper is not running. Start it first.")
        exit(1)
    }
    
    // Handle daemon-required commands
    if args.contains("--reset-clipboard") {
        if let response = socketCommunication.sendCommand(.resetClipboard) {
            print(response)
        } else {
            print("Failed to reset clipboard context.")
        }
        exit(0)
    }

    if args.contains("--get-icon") {
        if let response = socketCommunication.sendCommand(.getIcon) {
            print(response)
        } else {
            print("Failed to get icon.")
        }
        exit(0)
    }
    
    if args.contains("--list-inserts") {
        if let response = socketCommunication.sendCommand(.listInserts) {
            print(response)
        } else {
            print("Failed to list inserts.")
        }
        exit(0)
    }
    
    if args.contains("--check-updates") {
        if let response = socketCommunication.sendCommand(.forceUpdateCheck) {
            if let result = UpdateCheckResult.fromSocketPayload(response) {
                print(result.userMessage)
                exit(result.cliExitCode)
            }

            print("Failed to check for updates: \(response)")
        } else {
            print("Failed to check for updates.")
        }
        exit(1)
    }
    
    if args.contains("--auto-return") {
        let autoReturnIndex = args.firstIndex(where: { $0 == "--auto-return" })
        var arguments: [String: String] = [:]
        if let index = autoReturnIndex, index + 1 < args.count && !args[index + 1].starts(with: "--") {
            arguments["enable"] = args[index + 1]
        } else {
            arguments["enable"] = "false"
        }
        if let response = socketCommunication.sendCommand(.autoReturn, arguments: arguments) {
            print(response)
        } else {
            print("Failed to set auto-return.")
        }
        exit(0)
    }

    if args.contains("--mute-triggers") {
        let muteTriggersIndex = args.firstIndex(where: { $0 == "--mute-triggers" })
        var commandArgs: [String: String] = [:]

        if let index = muteTriggersIndex, index + 1 < args.count, !args[index + 1].starts(with: "--") {
            let rawValue = args[index + 1]
            let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "true" || normalized == "false" {
                commandArgs["mode"] = "persistent"
                commandArgs["value"] = normalized
            } else if let durationSeconds = parseMuteTriggersDurationSeconds(rawValue) {
                commandArgs["mode"] = "temporary"
                commandArgs["seconds"] = String(durationSeconds)
                commandArgs["raw"] = rawValue
            } else {
                print("Invalid value for --mute-triggers: '\(rawValue)'")
                print("Expected true/false or a duration like 30, 30s, 5m, 1h.")
                exit(1)
            }
        } else {
            commandArgs["mode"] = "persistent"
            commandArgs["value"] = "false"
        }

        if let response = socketCommunication.sendCommand(.muteTriggers, arguments: commandArgs) {
            print(response)
        } else {
            print("Failed to update trigger mute state.")
        }
        exit(0)
    }
    
    if args.contains("--schedule-action") {
        let scheduleActionIndex = args.firstIndex(where: { $0 == "--schedule-action" })
        var arguments: [String: String] = [:]
        if let index = scheduleActionIndex, index + 1 < args.count && !args[index + 1].starts(with: "--") {
            arguments["name"] = args[index + 1]
        } else {
            arguments["name"] = ""  // Empty name means cancel scheduled action
        }
        if let response = socketCommunication.sendCommand(.scheduleAction, arguments: arguments) {
            print(response)
        } else {
            print("Failed to schedule action.")
        }
        exit(0)
    }
    
    // Add commands
    if args.contains("--add-url") {
        let addUrlIndex = args.firstIndex(where: { $0 == "--add-url" })
        if let index = addUrlIndex, index + 1 < args.count {
            let urlName = args[index + 1]
            let arguments: [String: String] = ["name": urlName]
            if let response = socketCommunication.sendCommand(.addUrl, arguments: arguments) {
                print(response)
            } else {
                print("Failed to add URL action.")
            }
        } else {
            print("Missing name after --add-url")
        }
        exit(0)
    }
    
    if args.contains("--add-shortcut") {
        let addShortcutIndex = args.firstIndex(where: { $0 == "--add-shortcut" })
        if let index = addShortcutIndex, index + 1 < args.count {
            let shortcutName = args[index + 1]
            let arguments: [String: String] = ["name": shortcutName]
            if let response = socketCommunication.sendCommand(.addShortcut, arguments: arguments) {
                print(response)
            } else {
                print("Failed to add shortcut action.")
            }
        } else {
            print("Missing name after --add-shortcut")
        }
        exit(0)
    }
    
    if args.contains("--add-shell") {
        let addShellIndex = args.firstIndex(where: { $0 == "--add-shell" })
        if let index = addShellIndex, index + 1 < args.count {
            let shellName = args[index + 1]
            let arguments: [String: String] = ["name": shellName]
            if let response = socketCommunication.sendCommand(.addShell, arguments: arguments) {
                print(response)
            } else {
                print("Failed to add shell script action.")
            }
        } else {
            print("Missing name after --add-shell")
        }
        exit(0)
    }
    
    if args.contains("--add-as") {
        let addASIndex = args.firstIndex(where: { $0 == "--add-as" })
        if let index = addASIndex, index + 1 < args.count {
            let asName = args[index + 1]
            let arguments: [String: String] = ["name": asName]
            if let response = socketCommunication.sendCommand(.addAppleScript, arguments: arguments) {
                print(response)
            } else {
                print("Failed to add AppleScript action.")
            }
        } else {
            print("Missing name after --add-as")
        }
        exit(0)
    }
    
    if args.contains("--add-insert") {
        let addInsertIndex = args.firstIndex(where: { $0 == "--add-insert" })
        if let index = addInsertIndex, index + 1 < args.count {
            let insertName = args[index + 1]
            let arguments: [String: String] = ["name": insertName]
            if let response = socketCommunication.sendCommand(.addInsert, arguments: arguments) {
                print(response)
            } else {
                print("Failed to add insert.")
            }
        } else {
            print("Missing name after --add-insert")
        }
        exit(0)
    }
    
    if args.contains("--remove-action") {
        let removeActionIndex = args.firstIndex(where: { $0 == "--remove-action" })
        if let index = removeActionIndex, index + 1 < args.count {
            let actionName = args[index + 1]
            let arguments: [String: String] = ["name": actionName]
            if let response = socketCommunication.sendCommand(.removeAction, arguments: arguments) {
                print(response)
            } else {
                print("Failed to remove action.")
            }
        } else {
            print("Missing action name after --remove-action")
        }
        exit(0)
    }
    
    // New unified action commands
    if args.contains("--list-actions") {
        if let response = socketCommunication.sendCommand(.listActions) {
            print(response)
        } else {
            print("Failed to list actions.")
        }
        exit(0)
    }
    
    if args.contains("--list-urls") {
        if let response = socketCommunication.sendCommand(.listUrls) {
            print(response)
        } else {
            print("Failed to list URL actions.")
        }
        exit(0)
    }
    
    if args.contains("--list-shortcuts") {
        if let response = socketCommunication.sendCommand(.listShortcuts) {
            print(response)
        } else {
            print("Failed to list shortcut actions.")
        }
        exit(0)
    }
    
    if args.contains("--list-shell") {
        if let response = socketCommunication.sendCommand(.listShell) {
            print(response)
        } else {
            print("Failed to list shell script actions.")
        }
        exit(0)
    }
    
    if args.contains("--list-as") {
        if let response = socketCommunication.sendCommand(.listAppleScript) {
            print(response)
        } else {
            print("Failed to list AppleScript actions.")
        }
        exit(0)
    }
    
    if args.contains("--exec-action") {
        let execActionIndex = args.firstIndex(where: { $0 == "--exec-action" })
        if let index = execActionIndex, index + 1 < args.count, !args[index + 1].starts(with: "--") {
            let actionName = args[index + 1]
            var arguments: [String: String] = ["name": actionName]
            if let metaOverrideValue {
                arguments["meta"] = metaOverrideValue
            }
            if let response = socketCommunication.sendCommand(.execAction, arguments: arguments) {
                print(response)
            } else {
                print("Failed to execute action.")
            }
        } else {
            print("Missing action name after --exec-action")
        }
        exit(0)
    }

    if args.contains("--run-auto") {
        let runAutoIndex = args.firstIndex(where: { $0 == "--run-auto" })
        if let index = runAutoIndex, index + 1 < args.count, !args[index + 1].starts(with: "--") {
            print("--run-auto does not accept an action name. Use --exec-action <name> for explicit execution.")
            exit(1)
        }

        var arguments: [String: String]? = nil
        if let metaOverrideValue {
            arguments = ["meta": metaOverrideValue]
        }

        if let response = socketCommunication.sendCommand(.runAuto, arguments: arguments) {
            print(response)
        } else {
            print("Failed to run auto action resolution.")
        }
        exit(0)
    }
    
    if args.contains("--get-action") {
        let getActionIndex = args.firstIndex(where: { $0 == "--get-action" })
        var arguments: [String: String]? = nil
        var actionName: String? = nil
        if let index = getActionIndex, index + 1 < args.count, !args[index + 1].starts(with: "--") {
            actionName = args[index + 1]
        }
        if metaOverrideValue != nil && actionName == nil {
            print("--meta requires an action name for --get-action")
            exit(1)
        }

        if let actionName {
            var mappedArguments: [String: String] = ["name": actionName]
            if let metaOverrideValue {
                mappedArguments["meta"] = metaOverrideValue
            }
            arguments = mappedArguments
        }

        if let response = socketCommunication.sendCommand(.getAction, arguments: arguments) {
            print(response)
        } else {
            print("Failed to get action.")
        }
        exit(0)
    }

    if args.contains("--copy-action") {
        let copyActionIndex = args.firstIndex(where: { $0 == "--copy-action" })
        if let index = copyActionIndex, index + 1 < args.count, !args[index + 1].starts(with: "--") {
            var arguments: [String: String] = ["name": args[index + 1]]
            if let metaOverrideValue {
                arguments["meta"] = metaOverrideValue
            }
            if let response = socketCommunication.sendCommand(.copyAction, arguments: arguments) {
                print(response)
            } else {
                print("Failed to copy action.")
            }
        } else {
            print("Missing action name after --copy-action")
        }
        exit(0)
    }

    if args.contains("--folder-name") {
        let folderNameIndex = args.firstIndex(where: { $0 == "--folder-name" })
        var resolvedIndex = 0
        if let index = folderNameIndex, index + 1 < args.count, !args[index + 1].starts(with: "--") {
            guard let parsedIndex = Int(args[index + 1]), parsedIndex >= 0 else {
                print("Invalid index '\(args[index + 1])'. Index must be a non-negative integer.")
                exit(1)
            }
            resolvedIndex = parsedIndex
        }

        let arguments: [String: String] = ["index": "\(resolvedIndex)"]
        if let response = socketCommunication.sendCommand(.folderName, arguments: arguments) {
            print(response)
        } else {
            print("Failed to get folder name.")
        }
        exit(0)
    }

    if args.contains("--folder-path") {
        let folderPathIndex = args.firstIndex(where: { $0 == "--folder-path" })
        var resolvedIndex = 0
        if let index = folderPathIndex, index + 1 < args.count, !args[index + 1].starts(with: "--") {
            guard let parsedIndex = Int(args[index + 1]), parsedIndex >= 0 else {
                print("Invalid index '\(args[index + 1])'. Index must be a non-negative integer.")
                exit(1)
            }
            resolvedIndex = parsedIndex
        }

        let arguments: [String: String] = ["index": "\(resolvedIndex)"]
        if let response = socketCommunication.sendCommand(.folderPath, arguments: arguments) {
            print(response)
        } else {
            print("Failed to get folder path.")
        }
        exit(0)
    }

    
    // Handle configuration update commands (require daemon)
    var arguments: [String: String] = [:]
    
    if args.contains("--action") {
        let actionIndex = args.firstIndex(where: { $0 == "--action" })
        if let index = actionIndex, index + 1 < args.count && !args[index + 1].starts(with: "--") {
            arguments["activeAction"] = args[index + 1]
        } else {
            arguments["activeAction"] = ""
        }
    }
    
    // If we have config update arguments, send updateConfig
    if !arguments.isEmpty {
        if let response = socketCommunication.sendCommand(.updateConfig, arguments: arguments) {
            print(response)
        } else {
            print("Failed to communicate with running instance.")
        }
        exit(0)
    }
}

// Hidden test commands (development only) - can work without daemon
if args.contains("--test-update-dialog") {
    let versionChecker = VersionChecker()
    
    var testVersion = "1.2.0"
    var testDescription = "This is a test update with new features:\n• Fixed clipboard handling\n• Improved performance\n• Added new automation triggers"
    
    if let versionIndex = args.firstIndex(where: { $0 == "--test-version" }),
       versionIndex + 1 < args.count {
        testVersion = args[versionIndex + 1]
    }
    
    if let descIndex = args.firstIndex(where: { $0 == "--test-description" }),
       descIndex + 1 < args.count {
        testDescription = args[descIndex + 1]
    }
    
    print("Testing update dialog with version: \(APP_VERSION) → \(testVersion)")
    print("Description: \(testDescription)")
    print("Dialog will appear shortly...")
    
    let versionMessage = "CLI: \(APP_VERSION) → \(testVersion)"
    versionChecker.testUpdateDialog(versionMessage: versionMessage, description: testDescription)
    
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        print("Test dialog displayed. Check for dialog window.")
    }
    
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 10))
    exit(0)
}

// Hidden commands to show/clear version checker state (require daemon)
if args.contains("--version-state") || args.contains("--version-clear") {
    let socketCommunication = SocketCommunication(socketPath: socketPath)
    if socketCommunication.sendCommand(.status) == nil {
        print("macrowhisper is not running. Start it first.")
        exit(1)
    }
    
    if args.contains("--version-state") {
        if let response = socketCommunication.sendCommand(.versionState) {
            print(response)
        } else {
            print("Failed to get version state.")
        }
        exit(0)
    }
    
    if args.contains("--version-clear") {
        if let response = socketCommunication.sendCommand(.versionClear) {
            print(response)
        } else {
            print("Failed to clear version state.")
        }
        exit(0)
    }
}

// ---- END QUICK COMMANDS ----

// Validate arguments before starting daemon
// Only perform validation if there are arguments (allow no-args daemon startup)
if args.count > 1 {
    // Define all valid arguments
    let validDaemonArgs = ["--config", "--verbose", "--meta"]
    let validQuickCommands = [
        "-h", "--help", "-v", "--version", "--reveal-config", "--set-config", 
        "--reset-config", "--get-config", "--update-config", "--validate-config", "--schema-info",
        "--install-service", "--start-service", "--stop-service", "--restart-service", 
        "--uninstall-service", "--service-status", "--test-update-dialog", "--test-version", 
        "--test-description", "--version-state", "--version-clear", "--debug-ax-tree",
    ] + EditorCommandCLI.recognizedFlags + ["-ep"]
    let allValidCommands = validDaemonArgs + validQuickCommands + requireDaemonCommands
    
    // Check for unrecognized arguments (skip the program name at index 0)
    var hasUnrecognizedArgs = false
    var unrecognizedArgs: [String] = []
    
    for i in 1..<args.count {
        let arg = args[i]
        
        // Skip arguments that are values for flags (like paths after --config)
        if i > 1 && (args[i-1] == "--config" || args[i-1] == "--set-config" ||
                     args[i-1] == "--add-url" || args[i-1] == "--add-shortcut" ||
                     args[i-1] == "--add-shell" || args[i-1] == "--add-as" ||
                     args[i-1] == "--add-insert" || args[i-1] == "--remove-action" || 
                     args[i-1] == "--auto-return" || 
                     args[i-1] == "--schedule-action" || args[i-1] == "--mute-triggers" ||
                     args[i-1] == "--test-version" || args[i-1] == "--test-description" || 
                     args[i-1] == "--exec-action" || args[i-1] == "--get-action" ||
                     args[i-1] == "--copy-action" ||
                     args[i-1] == "--folder-name" || args[i-1] == "--folder-path" ||
                     args[i-1] == "--action" || args[i-1] == "--meta") {
            continue
        }
        
        // Check if this argument is recognized
        if !allValidCommands.contains(arg) {
            hasUnrecognizedArgs = true
            unrecognizedArgs.append(arg)
        }
    }
    
    // If there are unrecognized arguments, show error and exit
    if hasUnrecognizedArgs {
        print("Error: Unrecognized command(s): \(unrecognizedArgs.joined(separator: ", "))")
        print("Use 'macrowhisper --help' to see available commands.")
        exit(1)
    }
}

if !acquireSingleInstanceLock(lockFilePath: lockPath) {
    exit(1)
}

// Check if a service is running and provide appropriate feedback
// Only do this check if we're NOT being started by launchd (i.e., started manually)
let parentPID = getppid()
let env = ProcessInfo.processInfo.environment
let isStartedByLaunchd = env["LAUNCHED_BY_LAUNCHD"] == "1" || 
                         env["XPC_SERVICE_NAME"] != nil ||
                         parentPID == 1  // Parent process ID is 1 (launchd)

// Debug logging to understand the startup context
let startupContextMessage = "Parent PID: \(parentPID), LAUNCHED_BY_LAUNCHD: \(env["LAUNCHED_BY_LAUNCHD"] ?? "nil"), XPC_SERVICE_NAME: \(env["XPC_SERVICE_NAME"] ?? "nil"), isStartedByLaunchd: \(isStartedByLaunchd)"
logDebug("Startup context - \(startupContextMessage)")

if !isStartedByLaunchd {
    let serviceManager = ServiceManager()
    if serviceManager.isServiceRunning() {
        logInfo("Service is already running.")
        print("✅ macrowhisper service is already running.")
        exit(0)
    }
} else {
    logDebug("Started by launchd - proceeding with daemon initialization")
}

ServiceLifecycleDiagnostics.shared.beginDaemonSession(
    startupSource: isStartedByLaunchd ? "launchd" : "manual",
    startupContext: startupContextMessage
)

// MARK: - Argument Parsing and Startup

func printHelp() {
    print("""
    Usage: macrowhisper [OPTIONS]

    Automation helper for Superwhisper.

    DAEMON COMMANDS (start/manage the app - for debugging. Runs without service):
      (no arguments)                Start app with default configuration
      --config <path>               Start with this config path and persist it for future runs
      --verbose                     Enable verbose logging (debug messages)

    QUICK COMMANDS (work without running instance):
      -h, --help                    Show this help message
      -v, --version                 Show version information
      --debug-ax-tree               Dump front app AX tree to logs for diagnostics

    EDITOR COMMANDS (links need a running daemon; settings also work without one):
      -e, --editor                  Open the authenticated local configuration editor
      --editor url, -eu             Print a fresh authenticated editor URL only
      --editor status              Show saved access setting and actual listener address
      --editor disable             Stop the browser listener and save the opt-out
      --editor enable              Start the browser listener and clear the opt-out
      --editor port, -ep           Show the preferred port and actual bound address
      --editor port <port>         Save and apply a preferred loopback port (1024–65535)
      --editor port reset          Return to the built-in preferred port (49172)
      
    CONFIG MANAGEMENT (work without running instance):
      --set-config <path>           Persist config path without starting daemon
                                    (if daemon is running, switches to it immediately)
      --reset-config                Persist default config path without starting daemon
                                    (if daemon is running, switches to it immediately)
      --get-config                  Show the currently saved config path
      --update-config               Migrate configurations, sort settings and add
                                    missing clipboard fields
      --validate-config             Validate config and print detailed path-based issues
      --reveal-config               Open the configuration file in Finder
                                    (creates default config if none exists)
      
    IDE INTEGRATION (automatically handled):
      --schema-info                 Show JSON schema information and status

    SERVICE MANAGEMENT (allows users to run in bg - work without running instance):
      --install-service             Install a signed service copy in Application Support
      --start-service               Start or refresh the service (keeps an unchanged service running)
      --stop-service                Stop the service and any running daemon instances
      --restart-service             Refresh the service copy and restart after upgrades
      --uninstall-service           Stop and remove the service and its managed copy
      --service-status              Show detailed service status information

    RUNTIME COMMANDS (require running instance):
      -s, --status                  Get the status of the running instance
      --reset-clipboard             Discard captured clipboard context and start fresh
                                    for the active recording or pre-recording buffer
      --transcribe [<index|folderName|folderPath|audioPath>]
                                    Ask Superwhisper to transcribe audio again (0 = latest)
                                    Exact recording names take priority over indexes.
                                    Use ./ for a file in the current directory.

    ACTION MANAGEMENT (require running instance):
      --get-action [<name>]         Get name of active action (if run without <name>)
                                    If a name is provided, returns the action content
                                    (optionally: --meta <folderName|folderPath|jsonPath>)
      --get-icon                    Get the icon of the active action
      --copy-action <name>          Process action content and copy it to clipboard
                                    (ignored by Macrowhisper clipboard capture)
                                    (optionally: --meta <folderName|folderPath|jsonPath>)
      --folder-name [<index>]       Get recording folder name by recency (0 = current/latest)
      --folder-path [<index>]       Get recording folder path by recency (0 = current/latest)
      --action [<name>]             Sets active action (if name provided) or clears it (if no name)
      --auto-return [<true|false>]  One-shot Return simulation for next result
                                    (no value = disable; takes priority over active action and triggers)
      --schedule-action [<name>]    Schedule any action for next (or active) recording session
                                    (no name = cancel; takes priority over active action and triggers)
      --mute-triggers [<value>]     Mute trigger matching globally (voice/app/mode/urls)
                                    true/false updates config; duration (30|30s|5m|1h) is runtime-only
                                    (no value = unmute and clear runtime mute; check state via --status)
      --run-auto                    Resolve and execute like runtime priority
                                    (bypass/mute/triggers/active)
                                    (optionally: --meta <folderName|folderPath|jsonPath>)
      --exec-action <name>          Execute any action using the last valid result
                                    (optionally: --meta <folderName|folderPath|jsonPath>)
      --list-actions                List all configured actions (all types)
      --list-inserts                List all configured insert actions  
      --list-urls                   List all configured URL actions
      --list-shortcuts              List all configured shortcut actions
      --list-shell                  List all configured shell script actions
      --list-as                     List all configured AppleScript actions
      --add-insert <name>           Add an insert action
      --add-url <name>              Add a URL action
      --add-shortcut <name>         Add a Shortcuts action
      --add-shell <name>            Add a shell script action
      --add-as <name>               Add an AppleScript action
      --remove-action <name>        Remove any action by name (works for all action types)

    OTHER (require running daemon):
      --check-updates               Check for updates and print the result
      --version-clear               Clears all UserDefaults related
                                    to version checks. Only to be used for debugging
      --version-state               Checks the state of update checks
                                    (useful for debugging)
    
    Examples:
      macrowhisper --action pasteResult
        # Sets the active action to 'pasteResult' (works for any action type)

      macrowhisper --get-action
        # Gets the name of the current active action

      macrowhisper --get-action pasteResult
        # Gets the processed action content for 'pasteResult'
        # (use --meta to override which meta.json source is used)

      macrowhisper --copy-action pasteResult
        # Copies the processed action content for 'pasteResult' to clipboard
        # without polluting Macrowhisper clipboard context capture
        # (use --meta to override which meta.json source is used)
        
      macrowhisper --exec-action myURLAction
        # Executes 'myURLAction' (works for any action type)
        # (use --meta to override which meta.json source is used)

      macrowhisper --exec-action myURLAction --meta 2026-03-01_10-00-00
        # Uses ~/superwhisper/recordings/2026-03-01_10-00-00/meta.json on new installations

      macrowhisper --run-auto
        # Resolves and executes using runtime-style priority
        # (bypassModes, muteTriggers, triggers, then active action)

      macrowhisper --run-auto --meta ~/tmp/custom-meta.json
        # Same auto-resolution flow, but using a custom meta source

      macrowhisper --copy-action pasteResult --meta ~/tmp/custom-meta.json
        # Uses a direct JSON file as placeholder source (moveTo is skipped for exec-action)
        
      macrowhisper --schedule-action myURLAction
        # Schedules 'myURLAction' for the next recording session
        
      macrowhisper --schedule-action
        # Cancels any scheduled action

      macrowhisper --auto-return
        # Disables one-shot auto-return

      macrowhisper --mute-triggers true
        # Persistently disables trigger matching in config

      macrowhisper --mute-triggers
        # Unmutes trigger matching and clears runtime mute timer

      macrowhisper --mute-triggers 10m
        # Temporarily disables trigger matching for 10 minutes (runtime only)
        
      macrowhisper --list-actions
        # Lists all actions with their types (INSERT: name, URL: name, etc.)

      macrowhisper --transcribe
        # Reprocess the newest available recording, even if its transcript failed

      macrowhisper --transcribe 1
        # Reprocess the preceding recording with audio

      macrowhisper --transcribe ~/Desktop/interview.mp3
        # Open a file in Superwhisper. The watcher handles the new transcript.

      macrowhisper --folder-name 1
        # Gets the previous recording folder name (index 1)

      macrowhisper --reveal-config
        # Opens the configuration file in Finder (creates it if missing)

      macrowhisper --set-config ~/my-configs/
        # Sets ~/my-configs/macrowhisper.json as the default config path

      macrowhisper --start-service
        # Install and start macrowhisper as a background service

    Note: Most commands require a running daemon. Use --start-service for automatic startup.
    Once service has been installed, it will run on the background on startup.
    
    In-depth documentation and examples at:
    https://github.com/ognistik/macrowhisper/blob/main/docs/README.md
    """)
}

// Argument parsing
var configPath: String? = nil
var verboseLogging = false
var i = 1
while i < args.count {
    switch args[i] {
    case "--config":
        if i + 1 < args.count {
            configPath = args[i + 1]
            i += 2
        } else {
            logError("Missing value after \(args[i])")
            exit(1)
        }
    case "--verbose":
        verboseLogging = true
        i += 1
    default:
        // Ignore other arguments on the daemon side for now
        i += 1
    }
}

// Apply verbose logging setting if requested
if verboseLogging {
    logger.setConsoleLogLevel(.debug)
    logDetailMode = .verbose
    logInfo("Verbose logging enabled - debug messages will be shown in console")
    // Treat --verbose as explicit operator intent to see full diagnostic output.
    redactedLogsEnabled = false
    logInfo("Verbose mode override: log redaction disabled for this run")
} else {
    logDetailMode = .normal
}

// Initialize configuration manager with the specified path
configManager = ConfigurationManager(configPath: configPath)
globalConfigManager = configManager

// Apply muteNotifications before any startup migration notice.  Configuration
// managers are intentionally notification-free; only the daemon's genuine
// startup path may announce a legacy file.
var config = configManager.config
globalState.setNotificationsDisabledSynchronously(config.defaults.muteNotifications)

// Automatic updates sort current settings and add missing clipboard fields.
let shouldAutoUpdateConfig = configManager.config.defaults.autoUpdateConfig
if shouldAutoUpdateConfig {
    switch configManager.migrateConfigurationIfNeeded() {
    case .migrated:
        logInfo("Configuration automatically updated for configVersion \(AppConfiguration.currentConfigVersion)")
    case .alreadyCurrent:
        logDebug("Configuration is already current; startup left it unchanged")
    case .failed:
        logDebug("Configuration migration failed")
        if configManager.hasLegacyConfigOnDisk {
            notify(
                title: "Macrowhisper - Outdated Config",
                message: "Automatic config migration failed. Run --update-config to migrate."
            )
        }
    }
} else {
    logDebug("Startup configuration migration disabled by defaults.autoUpdateConfig = false")
    if configManager.hasLegacyConfigOnDisk {
        notify(
            title: "Macrowhisper - Outdated Config",
            message: "You are running an outdated config. Run --update-config to migrate."
        )
    }
}

historyManager = HistoryManager(configManager: configManager)

// Read values from config first and update thread-safe state
config = configManager.config
globalState.disableUpdates = config.defaults.disableUpdateCheck
globalState.setNotificationsDisabledSynchronously(config.defaults.muteNotifications)
redactedLogsEnabled = verboseLogging ? false : config.defaults.redactedLogs

// Repair a broken legacy/custom watch path before taking the final startup path.
// This is a single check; runtime recovery is event-driven and bounded.
if attemptWatchPathRecovery(reason: "service startup") {
    config = configManager.config
}

// Request accessibility permissions upfront for better user experience
// This ensures users grant permissions at startup rather than being surprised later
requestAccessibilityPermissionOnStartup()

// Get the final watch path after possible updates
let watchFolderPath = expandTilde(config.defaults.watch)

// Track the last used watch path for watcher reinitialization
var lastWatchPath: String? = watchFolderPath

// Check feature availability
let runWatcher = checkWatcherAvailability()

// ---
// At this point, continue with initializing server and/or watcher as usual...
if runWatcher { logDebug("Watcher: \(watchFolderPath)/recordings") }

// Server setup - only if jsonPath is provided
// MARK: - Server and Watcher Setup

// Initialize dependencies before installing callbacks or accepting commands.
let versionChecker = VersionChecker()

// Add a deinit to stop the server and watchers when the app terminates
defer {
    socketCommunication.stopServer()
    recordingsWatcher?.stop()
    stopPersistentWatchPathRecovery()
}

// Initialize the recordings folder watcher if enabled
if runWatcher {
    // Validate the watch folder exists
    let recordingsPath = "\(watchFolderPath)/recordings"
    if !FileManager.default.fileExists(atPath: recordingsPath) {
        logWarning("Recordings folder not found at \(recordingsPath). Starting folder watcher to wait for it to appear.")
        
        // Notify user that the folder is missing (with cooldown to prevent spam)
        let now = Date()
        if now.timeIntervalSince(lastMissingFolderNotification) > notificationCooldown {
            notify(title: "Macrowhisper", message: "Recordings folder not found. Waiting for Superwhisper setup.")
            lastMissingFolderNotification = now
        }
        
        // Start watching for the recordings folder to appear instead of exiting
        superwhisperFolderWatcher = makeSuperwhisperFolderWatcher(parentPath: watchFolderPath) {
            logInfo("Recordings folder appeared! Initializing recordings watcher...")
            
            // Now that the recordings folder exists, initialize the recordings watcher
            guard let historyManager = historyManager else {
                logError("History manager not initialized during late initialization.")
                return
            }
            
            recordingsWatcher = makeRecordingsWatcher(basePath: watchFolderPath, historyManager: historyManager, versionChecker: versionChecker)
            if recordingsWatcher == nil {
                logWarning("Failed to initialize recordings folder watcher after folder appeared")
                notify(title: "Macrowhisper", message: "Failed to initialize recordings watcher")
            } else {
                logDebug("Successfully started watching recordings folder at \(recordingsPath)")
                recordingsWatcher?.start()
                // No notification here - folder appearing is the expected good outcome
            }
        }
        superwhisperFolderWatcher?.start()
    } else {
        // Recordings folder exists, initialize normally
        guard let historyManager = historyManager else {
            logError("History manager not initialized. Exiting.")
            exit(1)
        }
        
        recordingsWatcher = makeRecordingsWatcher(basePath: watchFolderPath, historyManager: historyManager, versionChecker: versionChecker)
        if recordingsWatcher == nil {
            logWarning("Warning: Failed to initialize recordings folder watcher")
            notify(title: "Macrowhisper", message: "Warning: Failed to initialize recordings folder watcher")
        } else {
            logDebug("Watching recordings folder at \(recordingsPath)")
            recordingsWatcher?.start()
        }
    }
}

// Set up configuration change handler for live updates
configManager.onConfigChanged = { reason in
    // Use one accepted snapshot throughout this runtime reconfiguration.
    let committedConfiguration = configManager.config
    // Store previous values to detect changes using thread-safe access
    let previousDisableUpdates = globalState.disableUpdates
    
    // Update global state variables using thread-safe operations
    globalState.disableUpdates = committedConfiguration.defaults.disableUpdateCheck
    globalState.disableNotifications = committedConfiguration.defaults.muteNotifications
    redactedLogsEnabled = verboseLogging ? false : committedConfiguration.defaults.redactedLogs
    
    // Apply clipboard buffer changes live to the global ClipboardMonitor
    if let watcher = recordingsWatcher {
        let bufferSeconds = committedConfiguration.defaults.clipboardBuffer
        watcher.getClipboardMonitor().updateClipboardBuffer(seconds: bufferSeconds)
        
        // Apply clipboard ignore pattern changes live to the global ClipboardMonitor
        let ignorePattern = committedConfiguration.defaults.clipboardIgnore ?? ""
        watcher.getClipboardMonitor().updateClipboardIgnore(pattern: ignorePattern)

        // Retain binary clipboard representations only when at least one
        // currently selectable root action can enable attachment handling.
        watcher.getClipboardMonitor().updateClipboardAttachments(
            enabled: committedConfiguration.canCaptureClipboardAttachments
        )
    }
    
    // If updates were disabled but are now enabled, reset the version checker state and perform immediate check
    if previousDisableUpdates == true && globalState.disableUpdates == false {
        versionChecker.resetLastCheckDate()
        // Perform an immediate version check when user enables updates
        // This ensures they get update notifications right away rather than waiting for the next recording
        versionChecker.checkForUpdates()
        logDebug("Performed immediate version check after enabling updates in configuration")
    }
    
    // Handle watch path changes and validation
    let currentWatchPath = expandTilde(committedConfiguration.defaults.watch)
    let recordingsPath = "\(currentWatchPath)/recordings"
    let recordingsFolderExists = FileManager.default.fileExists(atPath: recordingsPath)

    if recordingsFolderExists {
        cancelWatchPathRecoveryRetries()
        stopPersistentWatchPathRecovery()
    }
    
    // Only reinitialize watcher if the watch path actually changed
    if lastWatchPath != currentWatchPath {
        logDebug("Watch path changed from '\(lastWatchPath ?? "<none>")' to '\(currentWatchPath)'. Handling watcher reinitialization.")
        // Stop any existing watchers
        if recordingsWatcher != nil {
            recordingsWatcher?.stop()
            recordingsWatcher = nil
            logDebug("Stopped previous recordings watcher for path: \(lastWatchPath ?? "<none>")")
        }
        if superwhisperFolderWatcher != nil {
            superwhisperFolderWatcher?.stop()
            superwhisperFolderWatcher = nil
            logDebug("Stopped previous superwhisper folder watcher for path: \(lastWatchPath ?? "<none>")")
        }
        // Update lastWatchPath
        lastWatchPath = currentWatchPath
        // If the new path is valid, start a new watcher
        if recordingsFolderExists {
            guard let historyManager = historyManager else {
                logError("History manager not initialized. Exiting.")
                return
            }
            recordingsWatcher = makeRecordingsWatcher(basePath: currentWatchPath, historyManager: historyManager, versionChecker: versionChecker)
            if recordingsWatcher == nil {
                logWarning("Failed to initialize recordings folder watcher for new path: \(currentWatchPath)")
                notify(title: "Macrowhisper", message: "Failed to initialize watcher for new path.")
            } else {
                logDebug("Watching recordings folder at \(recordingsPath)")
                recordingsWatcher?.start()
            }
        } else {
            logWarning("Watch path invalid: Recordings folder not found at \(recordingsPath). Waiting for recovery.")
            let now = Date()
            if now.timeIntervalSince(lastMissingFolderNotification) > notificationCooldown {
                notify(title: "Macrowhisper", message: "Recordings folder not found at new path. Waiting for it to appear.")
                lastMissingFolderNotification = now
            }
            beginPersistentWatchPathRecovery()
        }
    } else if reason == "watchPathChanged" || recordingsWatcher == nil {
        // If the watcher is nil (e.g., app just started or was stopped due to invalid path), try to start it if the path is valid
        if recordingsWatcher == nil && recordingsFolderExists {
            guard let historyManager = historyManager else {
                logError("History manager not initialized. Exiting.")
                return
            }
            recordingsWatcher = makeRecordingsWatcher(basePath: currentWatchPath, historyManager: historyManager, versionChecker: versionChecker)
            if recordingsWatcher == nil {
                logWarning("Failed to initialize recordings folder watcher for path: \(currentWatchPath)")
                notify(title: "Macrowhisper", message: "Failed to initialize watcher for path.")
            } else {
                logDebug("Watching recordings folder at \(recordingsPath)")
                recordingsWatcher?.start()
            }
        } else if !recordingsFolderExists && superwhisperFolderWatcher == nil {
            logWarning("Recordings folder still not found at \(recordingsPath). Waiting for recovery.")
            let now = Date()
            if now.timeIntervalSince(lastMissingFolderNotification) > notificationCooldown {
                notify(title: "Macrowhisper", message: "Recordings folder not found. Waiting for it to appear.")
                lastMissingFolderNotification = now
            }
            beginPersistentWatchPathRecovery()
        }
    }
}


// Accept commands only after the runtime configuration callback is installed.
logDebug("About to start socket server...")
let editorPortPreferences = UserDefaultsManager.shared
let editorServer = EditorServer(
    configManager: configManager,
    preferredPort: editorPortPreferences.getEditorPort()
)
socketCommunication.setEditorBootstrapHandler { [weak editorServer] in
    guard editorPortPreferences.isEditorEnabled() else {
        return "ERROR: The browser editor is disabled. Run --editor enable to turn it on."
    }
    return editorServer?.bootstrapCLIResponse()
}
socketCommunication.setEditorPortHandlers(
    status: { [weak editorServer, weak editorPortPreferences] in
        guard let editorServer, let editorPortPreferences else { return nil }
        let savedPort = editorPortPreferences.getSavedEditorPort()
        let preferredPort = savedPort ?? UserDefaultsManager.defaultEditorPort
        let preferenceSource = savedPort == nil ? "default" : "saved"
        let actualPort = editorServer.port.map(String.init) ?? "unavailable"
        let address = editorServer.cleanAddress ?? "unavailable"
        return "Preferred editor port: \(preferredPort) (\(preferenceSource))\nActual bound port: \(actualPort)\nEditor address: \(address)"
    },
    update: { [weak editorServer, weak editorPortPreferences] rawPort, shouldReset in
        guard let editorServer, let editorPortPreferences else {
            return "ERROR: Editor listener is unavailable"
        }

        let requestedPort: UInt16
        if shouldReset {
            requestedPort = UserDefaultsManager.defaultEditorPort
        } else if let rawPort, let port = EditorPortCLICommand.parsePort(rawPort) {
            requestedPort = port
        } else {
            return "ERROR: Editor port must be a decimal integer from 1024 through 65535."
        }

        do {
            if !editorServer.isRunning {
                try editorServer.setPreferredPortWhileStopped(requestedPort)
                if shouldReset {
                    editorPortPreferences.resetEditorPort()
                } else {
                    _ = editorPortPreferences.setEditorPort(requestedPort)
                }
                let description = shouldReset
                    ? "Preferred editor port reset to the built-in default \(requestedPort)."
                    : "Preferred editor port saved as \(requestedPort)."
                return "\(description)\nActual bound port: unavailable (editor listener is stopped)\nEditor address: unavailable"
            }
            let change = try editorServer.changePreferredPort(to: requestedPort)
            if shouldReset {
                editorPortPreferences.resetEditorPort()
            } else {
                _ = editorPortPreferences.setEditorPort(requestedPort)
            }

            let preferenceDescription = shouldReset
                ? "Preferred editor port reset to the built-in default \(requestedPort)."
                : "Preferred editor port saved as \(requestedPort)."
            let fallbackDescription = change.usedFallback
                ? " The preferred port is occupied, so the listener is using the available fallback port."
                : ""
            let addressGuidance = "Open tabs at the previous address may disconnect if the bound port changed; leave them open until any drafts are recovered."
            return "\(preferenceDescription)\(fallbackDescription)\nActual bound port: \(change.actualPort)\nEditor address: \(change.address)\n\(addressGuidance)"
        } catch {
            return "ERROR: Could not change the editor port: \(error.localizedDescription)"
        }
    }
)
socketCommunication.setEditorAccessHandlers(
    status: { [weak editorServer] in
        guard let editorServer else { return nil }
        let setting = editorPortPreferences.isEditorEnabled() ? "enabled" : "disabled"
        let listener = editorServer.isRunning ? "running" : "stopped"
        return "Editor status: \(setting)\nEditor listener: \(listener)\nEditor address: \(editorServer.cleanAddress ?? "unavailable")"
    },
    update: { [weak editorServer] enabled in
        guard let editorServer else { return "ERROR: Editor listener is unavailable" }
        do {
            if enabled {
                if !editorServer.isRunning {
                    try editorServer.setPreferredPortWhileStopped(editorPortPreferences.getEditorPort())
                    try editorServer.start()
                }
                editorPortPreferences.setEditorEnabled(true)
                return "Editor status: enabled\nEditor listener: running\nEditor address: \(editorServer.cleanAddress ?? "unavailable")"
            }
            try editorServer.stopAfterDraining()
            editorPortPreferences.setEditorEnabled(false)
            return "Editor status: disabled\nEditor listener: stopped\nEditor address: unavailable"
        } catch {
            return "ERROR: Could not \(enabled ? "enable" : "disable") the browser editor: \(error.localizedDescription). The saved setting was not changed."
        }
    }
)
// The editor is auxiliary to transcription automation. If its listener or
// resources are unavailable, keep the daemon and existing CLI/socket behavior
// running and report the editor failure through logs.
if editorPortPreferences.isEditorEnabled() {
    do {
        try editorServer.start()
    } catch {
        logWarning("Editor server unavailable; macrowhisper automation will continue: \(error.localizedDescription)")
    }
} else {
    logInfo("Browser editor disabled by saved preference; automation will continue")
}
// Begin accepting CLI commands only after the initial editor preference has
// been applied, so an arriving disable cannot race startup into a listener.
socketCommunication.startServer(configManager: configManager)

if !configuredRecordingsFolderExists() {
    beginPersistentWatchPathRecovery()
}

// Check for updates on startup (respects disableUpdateCheck setting and timing constraints)
versionChecker.checkForUpdates()

registerForSleepWakeNotifications(versionChecker: versionChecker)
startSocketHealthMonitor()
// Log that we're ready
logInfo("[RuntimeDiagnostics] runtime_safety=1 version=\(APP_VERSION) pid=\(ProcessInfo.processInfo.processIdentifier) clipboard_access=serialized native_autorelease=scoped")
logInfo("Macrowhisper initialized and ready")

// Keep the main thread running
RunLoop.main.run()
