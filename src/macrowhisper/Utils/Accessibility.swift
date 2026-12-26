import ApplicationServices
import Cocoa

private struct InputFieldDetectionCacheKey: Equatable {
    let appPid: pid_t
    let focusedElementHash: CFHashCode
}

private struct InputFieldDetectionCacheEntry {
    let key: InputFieldDetectionCacheKey
    let result: Bool
    let reason: String
    let timestamp: Date
}

private struct FocusedAXContext {
    let app: NSRunningApplication
    let element: AXUIElement
}

private var inputFieldDetectionCacheEntry: InputFieldDetectionCacheEntry?
private let inputFieldDetectionCacheValidity: TimeInterval = 0.5
private let inputFieldDetectionCacheQueue = DispatchQueue(label: "inputFieldDetectionCache", attributes: .concurrent)
private let recentAXFrontAppFallbackWindow: TimeInterval = 0.75
private var recentAXFrontApp: (app: NSRunningApplication, timestamp: Date)?
private let recentAXFrontAppQueue = DispatchQueue(label: "frontAppResolutionCache", attributes: .concurrent)
private let axAppFocusPolicyQueue = DispatchQueue(label: "accessibilityAppFocusPolicy")
private var axActivationAttemptBudget = AccessibilityActivationAttemptBudget()
private var axFocusFailureMemo = AccessibilityFocusFailureMemo()
private let axFocusFailureMemoValidity: TimeInterval = 0.15
private let axTargetApplicationMessagingTimeout: Float = 0.2
private let browserURLCacheValidity: TimeInterval = 2.0
private let browserURLCacheQueue = DispatchQueue(label: "browserURLCache", attributes: .concurrent)
private let browserInsertionCandidateCacheValidity: TimeInterval = 1.0
private let browserInsertionCandidateCacheQueue = DispatchQueue(label: "browserInsertionCandidateCache", attributes: .concurrent)
private var browserInsertionCandidateCache: BrowserInsertionCandidateCacheEntry?
private var browserURLCacheEntry: BrowserURLCacheEntry?

func requestAccessibilityPermission() -> Bool {
    let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString: true]
    return AXIsProcessTrustedWithOptions(options)
}

/// Checks if accessibility permissions are already granted (without showing prompt)
func checkAccessibilityPermission() -> Bool {
    return AXIsProcessTrusted()
}

/// Proactively requests accessibility permissions during app startup
/// This provides better UX by requesting permissions upfront rather than during first use
func requestAccessibilityPermissionOnStartup() {
    // First check if permissions are already granted
    if AXIsProcessTrusted() {
        logDebug("Accessibility permissions already granted")
    } else {
        // If not granted, show the permission dialog
        logInfo("Requesting accessibility permissions during startup for key simulation and input field detection...")
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString: true]
        let granted = AXIsProcessTrustedWithOptions(options)
        
        if granted {
            logInfo("Accessibility permissions granted")
            // No notification needed when permissions are granted successfully
        } else {
            logWarning("Accessibility permissions were not granted - some features may be limited")
            if !globalState.disableNotifications {
                notify(title: "Macrowhisper", message: "Accessibility permissions are needed for key simulation and input field detection.")
            }
        }
    }
    
    // Also request System Events control permission for features that automate System Events
    requestSystemEventsPermissionOnStartup()
}

private func cacheRecentAXFrontApp(_ app: NSRunningApplication?) {
    recentAXFrontAppQueue.sync(flags: .barrier) {
        if let app, !app.isTerminated {
            recentAXFrontApp = (app: app, timestamp: Date())
        } else {
            recentAXFrontApp = nil
        }
    }
}

private func getRecentAXFrontApp(maxAge: TimeInterval = recentAXFrontAppFallbackWindow) -> NSRunningApplication? {
    recentAXFrontAppQueue.sync {
        guard let cached = recentAXFrontApp,
              Date().timeIntervalSince(cached.timestamp) <= maxAge,
              !cached.app.isTerminated else {
            return nil
        }
        return cached.app
    }
}

private func runningApplication(for pid: pid_t?) -> NSRunningApplication? {
    guard let pid, pid > 0,
          let app = NSRunningApplication(processIdentifier: pid),
          !app.isTerminated else {
        return nil
    }
    return app
}

private func copyAXElementAttribute(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, attribute, &value)
    guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
        return nil
    }
    return unsafeBitCast(value, to: AXUIElement.self)
}

private func pidForAXElement(_ element: AXUIElement) -> pid_t? {
    var pid: pid_t = 0
    let error = AXUIElementGetPid(element, &pid)
    guard error == .success, pid > 0 else {
        return nil
    }
    return pid
}

private func getWorkspaceFrontmostApplication(timeout: TimeInterval = 0.1) -> NSRunningApplication? {
    if Thread.isMainThread {
        return NSWorkspace.shared.frontmostApplication
    }

    return MainThreadRead.perform(timeout: timeout) {
        NSWorkspace.shared.frontmostApplication
    } ?? nil
}

private func getAXFocusedElementOnce() -> AXUIElement? {
    let systemWideElement = AXUIElementCreateSystemWide()
    return copyAXElementAttribute(systemWideElement, attribute: kAXFocusedUIElementAttribute as CFString)
}

private func getAXFocusedApplicationOnce() -> NSRunningApplication? {
    let systemWideElement = AXUIElementCreateSystemWide()
    guard let focusedAppElement = copyAXElementAttribute(
        systemWideElement,
        attribute: kAXFocusedApplicationAttribute as CFString
    ) else {
        return nil
    }
    return runningApplication(for: pidForAXElement(focusedAppElement))
}

private func accessibilityActivationKind(for app: NSRunningApplication) -> AccessibilityActivationKind {
    let hasElectronFramework: Bool
    if let bundleURL = app.bundleURL {
        let electronFrameworkURL = bundleURL
            .appendingPathComponent("Contents/Frameworks/Electron Framework.framework", isDirectory: true)
        hasElectronFramework = FileManager.default.fileExists(atPath: electronFrameworkURL.path)
    } else {
        hasElectronFramework = false
    }

    return AccessibilityActivationKind.resolve(
        bundleIdentifier: app.bundleIdentifier,
        hasElectronFramework: hasElectronFramework
    )
}

private func appIdentity(for app: NSRunningApplication) -> AccessibilityAppIdentity {
    AccessibilityAppIdentity(
        processIdentifier: app.processIdentifier,
        bundleIdentifier: app.bundleIdentifier
    )
}

private func shouldReuseRecentFocusMiss(for app: NSRunningApplication) -> Bool {
    let identity = appIdentity(for: app)
    let now = ProcessInfo.processInfo.systemUptime
    return axAppFocusPolicyQueue.sync {
        axFocusFailureMemo.shouldReuseMiss(
            for: identity,
            now: now,
            validity: axFocusFailureMemoValidity
        )
    }
}

private func recordFocusMiss(for app: NSRunningApplication) {
    guard accessibilityActivationKind(for: app) != .none else { return }
    let identity = appIdentity(for: app)
    let now = ProcessInfo.processInfo.systemUptime
    axAppFocusPolicyQueue.sync {
        axFocusFailureMemo.recordMiss(for: identity, at: now)
    }
}

private func clearRecentFocusMiss() {
    axAppFocusPolicyQueue.sync {
        axFocusFailureMemo.clear()
    }
}

private func shouldAttemptAccessibilityActivation(
    for app: NSRunningApplication,
    kind: AccessibilityActivationKind
) -> Bool {
    let identity = appIdentity(for: app)
    let now = ProcessInfo.processInfo.systemUptime
    return axAppFocusPolicyQueue.sync {
        axActivationAttemptBudget.shouldAttempt(
            for: identity,
            kind: kind,
            now: now,
            cooldown: 1.0,
            maximumAttempts: 2
        )
    }
}

private func recordAccessibilityActivation(
    _ outcome: AccessibilityActivationOutcome,
    for app: NSRunningApplication
) {
    let identity = appIdentity(for: app)
    axAppFocusPolicyQueue.sync {
        axActivationAttemptBudget.record(outcome, for: identity)
    }
}

private func setTargetApplicationAXTimeout(_ appElement: AXUIElement, for app: NSRunningApplication) {
    guard accessibilityActivationKind(for: app) != .none else { return }
    let identity = appIdentity(for: app)
    let timeoutError = AXUIElementSetMessagingTimeout(appElement, axTargetApplicationMessagingTimeout)
    if timeoutError != .success {
        logDebug(
            "[AXFocus] Could not set target-app AX timeout bundle=\(identity.bundleIdentifier ?? "unknown") " +
            "pid=\(identity.processIdentifier) error=\(timeoutError.rawValue)"
        )
    }
}

private func focusedAXContext(for app: NSRunningApplication) -> FocusedAXContext? {
    guard AXIsProcessTrusted() else {
        globalState.lastDetectedFrontApp = app
        return nil
    }

    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    let activationKind = accessibilityActivationKind(for: app)
    let identity = appIdentity(for: app)

    setTargetApplicationAXTimeout(appElement, for: app)

    if let focusedElement = copyAXElementAttribute(appElement, attribute: kAXFocusedUIElementAttribute as CFString) {
        if let context = focusedAXContext(for: focusedElement, expectedApp: app) {
            clearRecentFocusMiss()
            return context
        }
    }

    guard activationKind != .none else {
        globalState.lastDetectedFrontApp = app
        return nil
    }

    guard shouldAttemptAccessibilityActivation(for: app, kind: activationKind) else {
        recordFocusMiss(for: app)
        globalState.lastDetectedFrontApp = app
        return nil
    }

    let activationError: AXError
    switch activationKind {
    case .electron:
        activationError = AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
    case .chromiumBrowser:
        // Chromium lazily enables its native/basic AX tree when its app AX role is read.
        var roleValue: CFTypeRef?
        activationError = AXUIElementCopyAttributeValue(appElement, kAXRoleAttribute as CFString, &roleValue)
    case .none:
        return nil
    }

    let outcome = AccessibilityActivationOutcome.classify(activationError)
    recordAccessibilityActivation(outcome, for: app)
    logDebug(
        "[AXFocus] Activation bundle=\(identity.bundleIdentifier ?? "unknown") pid=\(identity.processIdentifier) " +
        "kind=\(activationKind) outcome=\(outcome) error=\(activationError.rawValue)"
    )

    if outcome != .unavailable,
       let focusedElement = copyAXElementAttribute(appElement, attribute: kAXFocusedUIElementAttribute as CFString) {
        if let context = focusedAXContext(for: focusedElement, expectedApp: app) {
            clearRecentFocusMiss()
            return context
        }
    }

    recordFocusMiss(for: app)
    globalState.lastDetectedFrontApp = app
    return nil
}

private func focusedAXContext(
    for focusedElement: AXUIElement,
    expectedApp: NSRunningApplication
) -> FocusedAXContext? {
    guard let focusedPID = pidForAXElement(focusedElement) else {
        logDebug("[AXFocus] Could not resolve PID for focused element expectedPID=\(expectedApp.processIdentifier)")
        return nil
    }

    guard let actualApp = runningApplication(for: focusedPID) else {
        logDebug("[AXFocus] Focused element process is no longer running pid=\(focusedPID)")
        return nil
    }

    if actualApp.processIdentifier != expectedApp.processIdentifier {
        logDebug(
            "[AXFocus] Focused element PID differs from app root expectedPID=\(expectedApp.processIdentifier) " +
            "actualPID=\(actualApp.processIdentifier); using element owner"
        )
    }

    return FocusedAXContext(app: actualApp, element: focusedElement)
}

private func resolveFocusedAXContext(timeout: TimeInterval = 0.1) -> FocusedAXContext? {
    let accessibilityTrusted = AXIsProcessTrusted()
    let axFocusedApp = accessibilityTrusted ? getAXFocusedApplicationOnce() : nil

    if let axFocusedApp,
       shouldReuseRecentFocusMiss(for: axFocusedApp) {
        globalState.lastDetectedFrontApp = axFocusedApp
        logDebug(
            "[AXFocus] Reusing brief no-focus result for current app bundle=\(axFocusedApp.bundleIdentifier ?? "unknown") " +
            "pid=\(axFocusedApp.processIdentifier)"
        )
        return nil
    }

    if accessibilityTrusted,
       let focusedElement = getAXFocusedElementOnce(),
       let app = runningApplication(for: pidForAXElement(focusedElement)) {
        clearRecentFocusMiss()
        cacheRecentAXFrontApp(app)
        globalState.lastDetectedFrontApp = app
        return FocusedAXContext(app: app, element: focusedElement)
    }

    let fallbackApp: NSRunningApplication?
    if let axFocusedApp {
        fallbackApp = axFocusedApp
    } else {
        let workspaceApp = getWorkspaceFrontmostApplication(timeout: timeout)
        let recentApp = getRecentAXFrontApp()
        fallbackApp = workspaceApp ?? recentApp
    }

    guard let fallbackApp else {
        globalState.lastDetectedFrontApp = nil
        return nil
    }

    if shouldReuseRecentFocusMiss(for: fallbackApp) {
        globalState.lastDetectedFrontApp = fallbackApp
        logDebug(
            "[AXFocus] Reusing brief no-focus result for current app bundle=\(fallbackApp.bundleIdentifier ?? "unknown") " +
            "pid=\(fallbackApp.processIdentifier)"
        )
        return nil
    }

    if let context = focusedAXContext(for: fallbackApp) {
        cacheRecentAXFrontApp(context.app)
        globalState.lastDetectedFrontApp = context.app
        return context
    }

    globalState.lastDetectedFrontApp = fallbackApp
    return nil
}

func resolveFrontApp(timeout: TimeInterval = 0.1) -> NSRunningApplication? {
    if let context = resolveFocusedAXContext(timeout: timeout) {
        return context.app
    }

    if let detectedApp = globalState.lastDetectedFrontApp,
       !detectedApp.isTerminated {
        return detectedApp
    }

    let workspaceApp = getWorkspaceFrontmostApplication(timeout: timeout)
    globalState.lastDetectedFrontApp = workspaceApp
    return workspaceApp
}

/// Fast front-app resolution for paths that only need the app identity, not the focused element.
/// Prefers NSWorkspace to avoid cold AX focused-element lookups during app startup.
func resolveFrontAppIdentity(timeout: TimeInterval = 0.1) -> NSRunningApplication? {
    if let workspaceApp = getWorkspaceFrontmostApplication(timeout: timeout), !workspaceApp.isTerminated {
        globalState.lastDetectedFrontApp = workspaceApp
        return workspaceApp
    }

    if let recentApp = getRecentAXFrontApp() {
        globalState.lastDetectedFrontApp = recentApp
        return recentApp
    }

    return resolveFrontApp(timeout: timeout)
}

/// Checks if System Events control permission is granted (used by System Events automation features)
func checkSystemEventsPermission() -> Bool {
    let script = "tell application \"System Events\" to get name"
    let task = Process()
    task.launchPath = "/usr/bin/osascript"
    task.arguments = ["-e", script]
    task.standardOutput = Pipe()
    task.standardError = Pipe()
    
    do {
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus == 0
    } catch {
        return false
    }
}

/// Proactively requests System Events control permission during app startup.
/// This supports features that rely on AppleScript/System Events automation.
func requestSystemEventsPermissionOnStartup() {
    // Check if System Events permission is already granted
    if checkSystemEventsPermission() {
        logDebug("System Events control permission already granted")
        return
    }
    
    // If not granted, attempt to trigger the permission dialog by running a simple System Events command
    logInfo("Requesting System Events control permission for automation features...")
    let script = "tell application \"System Events\" to get name"
    let task = Process()
    task.launchPath = "/usr/bin/osascript"
    task.arguments = ["-e", script]
    task.standardOutput = Pipe()
    task.standardError = Pipe()
    
    do {
        try task.run()
        task.waitUntilExit()
        
        if task.terminationStatus == 0 {
            logInfo("System Events control permission granted")
        } else {
            logWarning("System Events control permission was not granted - some automation features may not work")
            if !globalState.disableNotifications {
                notify(title: "Macrowhisper", message: "System Events control permission is needed for some automation features. You may be prompted again when using these features.")
            }
        }
    } catch {
        logError("Failed to request System Events permission: \(error)")
    }
}

func isInInputField() -> Bool {
    let startedAt = CFAbsoluteTimeGetCurrent()

    func finish(
        _ result: Bool,
        reason: String,
        cacheKey: InputFieldDetectionCacheKey? = nil
    ) -> Bool {
        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0).rounded())
        logDebug("[InputField] Completed detection result=\(result) elapsedMs=\(elapsedMs) reason=\(reason)")
        if let cacheKey {
            cacheInputFieldDetectionResult(result, reason: reason, for: cacheKey)
        }
        return result
    }

    logDebug("[InputField] Starting input field detection")

    if !AXIsProcessTrusted() {
        logDebug("[InputField] ❌ Accessibility permissions not granted")
        return finish(false, reason: "permissions")
    }

    guard let context = resolveFocusedAXContext() else {
        if let detectedApp = globalState.lastDetectedFrontApp,
           !detectedApp.isTerminated {
            logDebug("[InputField] No focused element found for \(detectedApp.localizedName ?? "frontmost app")")
            return finish(false, reason: "noFocusedElement")
        } else {
            logDebug("[InputField] No frontmost app detected")
            globalState.lastDetectedFrontApp = nil
            return finish(false, reason: "noFrontApp")
        }
    }

    let app = context.app
    let axElement = context.element

    logDebug("[InputField] Detected app: \(app.localizedName ?? "Unknown") (PID: \(app.processIdentifier))")
    globalState.lastDetectedFrontApp = app

    let cacheKey = InputFieldDetectionCacheKey(
        appPid: app.processIdentifier,
        focusedElementHash: CFHash(axElement)
    )
    if let cached = cachedInputFieldDetectionResult(for: cacheKey) {
        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0).rounded())
        logDebug(
            "[InputField] Using cached input field detection result: \(cached.result) " +
            "elapsedMs=\(elapsedMs) reason=\(cached.reason)"
        )
        return cached.result
    }

    guard pidForAXElement(axElement) != nil else {
        logDebug("[InputField] Failed to resolve focused element PID")
        return finish(false, reason: "focusedElementPid", cacheKey: cacheKey)
    }

    if let focusedApp = runningApplication(for: pidForAXElement(axElement)),
       focusedApp.processIdentifier != app.processIdentifier {
        logDebug(
            "[InputField] Focused element PID mismatch: appPID=\(app.processIdentifier) " +
            "focusedPID=\(focusedApp.processIdentifier)"
        )
    }

    logDebug("[InputField] Found focused element, checking attributes...")

    var roleValue: AnyObject?
    if AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &roleValue) == .success,
       let role = roleValue as? String {

        logDebug("[InputField] Element role: \(role)")

        let definiteInputRoles = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
        if definiteInputRoles.contains(role) {
            logDebug("[InputField] ✅ Input field detected by role: \(role)")
            return finish(true, reason: "role:\(role)", cacheKey: cacheKey)
        }
    } else {
        logDebug("[InputField] Could not get role attribute")
    }

    var subroleValue: AnyObject?
    if AXUIElementCopyAttributeValue(axElement, kAXSubroleAttribute as CFString, &subroleValue) == .success,
       let subrole = subroleValue as? String {

        logDebug("[InputField] Element subrole: \(subrole)")

        let definiteInputSubroles = ["AXSearchField", "AXSecureTextField", "AXTextInput"]
        if definiteInputSubroles.contains(subrole) {
            logDebug("[InputField] ✅ Input field detected by subrole: \(subrole)")
            return finish(true, reason: "subrole:\(subrole)", cacheKey: cacheKey)
        }
    } else {
        logDebug("[InputField] No subrole attribute found")
    }

    var editableValue: AnyObject?
    if AXUIElementCopyAttributeValue(axElement, "AXEditable" as CFString, &editableValue) == .success,
       let isEditable = editableValue as? Bool {

        logDebug("[InputField] Element editable: \(isEditable)")
        if isEditable {
            logDebug("[InputField] ✅ Input field detected by editable attribute")
            return finish(true, reason: "editable", cacheKey: cacheKey)
        }
    } else {
        logDebug("[InputField] No editable attribute found")
    }

    var actionsRef: CFArray?
    if AXUIElementCopyActionNames(axElement, &actionsRef) == .success,
       let actions = actionsRef as? [String] {

        logDebug("[InputField] Element actions: \(actions)")

        let inputActions = ["AXInsertText", "AXDelete"]
        let foundInputActions = actions.filter { inputActions.contains($0) }
        if !foundInputActions.isEmpty {
            logDebug("[InputField] ✅ Input field detected by actions: \(foundInputActions)")
            return finish(
                true,
                reason: "actions:\(foundInputActions.joined(separator: ","))",
                cacheKey: cacheKey
            )
        }
    } else {
        logInfo("[InputField] Could not get actions")
    }

    logInfo("[InputField] ❌ No input field detected")
    return finish(false, reason: "noMatch", cacheKey: cacheKey)
}

private func cachedInputFieldDetectionResult(
    for key: InputFieldDetectionCacheKey
) -> InputFieldDetectionCacheEntry? {
    inputFieldDetectionCacheQueue.sync {
        guard let cached = inputFieldDetectionCacheEntry,
              cached.key == key,
              Date().timeIntervalSince(cached.timestamp) < inputFieldDetectionCacheValidity else {
            return nil
        }
        return cached
    }
}

private func cacheInputFieldDetectionResult(
    _ result: Bool,
    reason: String,
    for key: InputFieldDetectionCacheKey
) {
    inputFieldDetectionCacheQueue.async(flags: .barrier) {
        inputFieldDetectionCacheEntry = InputFieldDetectionCacheEntry(
            key: key,
            result: result,
            reason: reason,
            timestamp: Date()
        )
    }
}

func simulateEscKeyPress(activeInsert: AppConfiguration.Insert?) {
    // First check if there's an insert-specific simEsc setting
    if let insert = activeInsert, let insertSimEsc = insert.simEsc {
        // Use the insert-specific setting if available
        if !insertSimEsc {
            logDebug("ESC key simulation disabled by insert-specific simEsc setting")
            return
        }
    }
    // Otherwise fall back to the global setting
    else if let simEsc = globalConfigManager?.config.defaults.simEsc, simEsc == false {
        logDebug("ESC key simulation disabled by global simEsc setting")
        return
    }
    
    // Simulate ESC key press
    simulateKeyDown(key: 53)
}

/// Enhanced key simulation with proper modifier handling
@discardableResult
func simulateKeyDown(key: Int, flags: CGEventFlags = [], diagnostics: PasteDiagnostics? = nil) -> Bool {
    let source = CGEventSource(stateID: .hidSystemState)
    let keyCode = CGKeyCode(key)
    
    let keyDownEvent = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
    keyDownEvent?.flags = flags

    let keyUpEvent = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
    keyUpEvent?.flags = flags

    let canPost = keyDownEvent != nil && keyUpEvent != nil
    if canPost {
        keyDownEvent?.post(tap: .cghidEventTap)
        keyUpEvent?.post(tap: .cghidEventTap)
    }
    if let diagnostics {
        diagnostics.recordDispatch(
            key: key,
            flags: flags,
            sourceCreated: source != nil,
            keyDownCreated: keyDownEvent != nil,
            keyUpCreated: keyUpEvent != nil,
            postedAt: DispatchTime.now().uptimeNanoseconds
        )
    }
    return canPost
}

// MARK: - Simple Text Typing (Complete Solution)

/// Main function to type any text
@discardableResult
func typeText(_ text: String) -> Bool {
    // Check if we have permission
    guard AXIsProcessTrusted() else {
        print("Need accessibility permission")
        return false
    }
    
    // Small delay before starting to avoid dropping first characters in some apps
    Thread.sleep(forTimeInterval: 0.03)
    
    // Type each character
    for character in text {
        guard typeUnicodeCharacter(character) else { return false }
        Thread.sleep(forTimeInterval: 0.005) // Small delay between characters
    }
    return true
}

/// Type any Unicode character (works for all languages and symbols)
private func typeUnicodeCharacter(_ character: Character) -> Bool {
    let source = CGEventSource(stateID: .hidSystemState)
    let characterString = String(character)
    
    // Convert to UTF-16 (this handles all Unicode correctly)
    let utf16Array = Array(characterString.utf16)
    var mutableArray = utf16Array
    
    // Create key down event
    let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
    keyDown?.keyboardSetUnicodeString(stringLength: utf16Array.count, unicodeString: &mutableArray)
    // Create key up event
    let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
    keyUp?.keyboardSetUnicodeString(stringLength: utf16Array.count, unicodeString: &mutableArray)
    guard let keyDown, let keyUp else { return false }
    keyDown.post(tap: .cghidEventTap)
    keyUp.post(tap: .cghidEventTap)
    return true
}

// MARK: - Selected Text Retrieval

struct InputInsertionContext {
    let leftCharacter: Character?
    let leftNonWhitespaceCharacter: Character?
    let leftLinePrefix: String
    let isDecoratedPrompt: Bool
    let rightCharacter: Character?
    let rightNonWhitespaceCharacter: Character?
    let rightMeaningfulCharacter: Character?
    let rightHasLineBreakBeforeNextNonWhitespace: Bool

    let browserAmbiguousNewlineBoundaryResolution: SmartInsertHeuristics.BrowserAmbiguousNewlineBoundaryResolution

    init(
        leftCharacter: Character?,
        leftNonWhitespaceCharacter: Character?,
        leftLinePrefix: String,
        isDecoratedPrompt: Bool = false,
        rightCharacter: Character?,
        rightNonWhitespaceCharacter: Character?,
        rightMeaningfulCharacter: Character?,
        rightHasLineBreakBeforeNextNonWhitespace: Bool,
        browserAmbiguousNewlineBoundaryResolution: SmartInsertHeuristics.BrowserAmbiguousNewlineBoundaryResolution = .unresolved
    ) {
        self.leftCharacter = leftCharacter
        self.leftNonWhitespaceCharacter = leftNonWhitespaceCharacter
        self.leftLinePrefix = leftLinePrefix
        self.isDecoratedPrompt = isDecoratedPrompt
        self.rightCharacter = rightCharacter
        self.rightNonWhitespaceCharacter = rightNonWhitespaceCharacter
        self.rightMeaningfulCharacter = rightMeaningfulCharacter
        self.rightHasLineBreakBeforeNextNonWhitespace = rightHasLineBreakBeforeNextNonWhitespace
        self.browserAmbiguousNewlineBoundaryResolution = browserAmbiguousNewlineBoundaryResolution
    }
}

private struct InputInsertionContextSnapshot {
    let element: AXUIElement
    let context: InputInsertionContext
    let role: String
    let textLength: Int
    let selectedRange: CFRange
    let depth: Int
    let neighborhood: String
    let fullText: String
    var isPlaceholderValue: Bool = false
}

private struct BrowserInsertionCandidateCacheEntry {
    let appPid: pid_t
    let rootHash: CFHashCode
    let element: AXUIElement
    let depth: Int
    let timestamp: Date
}

private enum BrowserInsertionReconciliationMethod: Int {
    case exactFragment = 2
    case caretAnchor = 1

    var label: String {
        switch self {
        case .exactFragment:
            return "exactFragment"
        case .caretAnchor:
            return "caretAnchor"
        }
    }
}

private struct BrowserInsertionReconciliation {
    let mappedRootRange: CFRange
    let deltaFromRootSelection: Int
    let matchedLength: Int
    let method: BrowserInsertionReconciliationMethod
}

private struct BrowserCaretAnchor {
    let text: String
    let caretOffset: Int
}

private func isIgnorableBoundaryCharacterForSmartInsert(_ character: Character?) -> Bool {
    guard let character = character else { return false }
    return SmartInsertBoundary.isIgnorableBoundaryCharacter(character)
}

private func isInputLikeElementForSmartInsert(_ element: AXUIElement, roleHint: String?) -> Bool {
    let inputRoles = Set(["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"])
    if let roleHint, inputRoles.contains(roleHint) {
        return true
    }

    var subroleValue: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleValue) == .success,
       let subrole = subroleValue as? String {
        let inputSubroles = Set(["AXSearchField", "AXSecureTextField", "AXTextInput"])
        if inputSubroles.contains(subrole) {
            return true
        }
    }

    var editableValue: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableValue) == .success,
       let isEditable = editableValue as? Bool,
       isEditable {
        return true
    }

    return false
}

/// A live, focused input used for a text paste and its subsequent attachments.
/// Capture and recheck on the main thread immediately before posting events.
/// Unlike general context resolution, this never uses a cached or activated app.
struct AttachmentPasteTarget {
    private let app: NSRunningApplication
    private let element: AXUIElement

    private static func readAttribute(
        _ element: AXUIElement, _ attribute: String, deadline: TimeInterval
    ) -> (AXError, CFTypeRef?) {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0,
              AXUIElementSetMessagingTimeout(element, Float(min(0.04, remaining))) == .success else {
            return (.failure, nil)
        }
        defer { AXUIElementSetMessagingTimeout(element, 0) }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard ProcessInfo.processInfo.systemUptime <= deadline else { return (.cannotComplete, nil) }
        return (error, value)
    }

    static func capture() -> AttachmentPasteTarget? {
        guard Thread.isMainThread, AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated,
              app.processIdentifier > 0 else { return nil }

        let deadline = ProcessInfo.processInfo.systemUptime + 0.15
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        let (focusError, focusedValue) = readAttribute(appElement, kAXFocusedUIElementAttribute, deadline: deadline)
        guard focusError == .success, let focusedValue,
              CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return nil }
        let focused = unsafeBitCast(focusedValue, to: AXUIElement.self)
        guard pidForAXElement(focused) == app.processIdentifier else { return nil }

        let (focusedError, focusedFlag) = readAttribute(focused, kAXFocusedAttribute, deadline: deadline)
        guard focusedError == .success, focusedFlag as? Bool == true else { return nil }
        let (roleError, roleValue) = readAttribute(focused, kAXRoleAttribute, deadline: deadline)
        guard roleError == .success, let role = roleValue as? String,
              !role.localizedCaseInsensitiveContains("secure") else { return nil }
        let (subroleError, subroleValue) = readAttribute(focused, kAXSubroleAttribute, deadline: deadline)
        if subroleError == .success {
            guard let subrole = subroleValue as? String, !subrole.isEmpty,
                  !subrole.localizedCaseInsensitiveContains("secure") else { return nil }
        } else {
            // Standard text fields and web editors may have no subrole.
            guard subroleError == .noValue || subroleError == .attributeUnsupported else {
                return nil
            }
        }
        let (protectedError, protectedValue) = readAttribute(focused, "AXProtectedContent", deadline: deadline)
        if protectedError == .success {
            guard protectedValue as? Bool == false else { return nil }
        } else {
            guard protectedError == .noValue || protectedError == .attributeUnsupported else { return nil }
        }

        // The shared input helper also recognizes editable elements and input
        // subroles. Bound any additional provider reads it needs.
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0,
              AXUIElementSetMessagingTimeout(focused, Float(min(0.025, remaining))) == .success else { return nil }
        let isInput = isInputLikeElementForSmartInsert(focused, roleHint: role)
        AXUIElementSetMessagingTimeout(focused, 0)
        guard isInput else { return nil }
        // The focused field can change within the same application during AX reads.
        let (finalFocusError, finalFocus) = readAttribute(appElement, kAXFocusedUIElementAttribute, deadline: deadline)
        guard finalFocusError == .success, let finalFocus,
              CFGetTypeID(finalFocus) == AXUIElementGetTypeID(), CFEqual(focusedValue, finalFocus),
              !app.isTerminated,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return nil }
        return AttachmentPasteTarget(app: app, element: focused)
    }

    func isStillFocused() -> Bool {
        guard Thread.isMainThread, !app.isTerminated, let current = Self.capture(),
              current.app.processIdentifier == app.processIdentifier else { return false }
        return CFEqual(element, current.element)
    }
}

/// Returns insertion boundary characters around the current cursor/selection in a focused input field.
/// The left character is immediately before selection start, and the right character is immediately after selection end.
/// Returns nil when context is unavailable or unreliable.
func getInputInsertionContext(insertionText: String? = nil, diagnostics: PasteDiagnostics? = nil) -> InputInsertionContext? {
    if Thread.isMainThread {
        return readInputInsertionContext(insertionText: insertionText, diagnostics: diagnostics)
    }

    guard let context = MainThreadRead.perform(timeout: 0.2, {
        readInputInsertionContext(insertionText: insertionText, diagnostics: diagnostics)
    }) else {
        logDebug("[SmartInsert] Timed out while reading insertion context on main thread")
        return nil
    }
    return context
}

private func readInputInsertionContext(insertionText: String?, diagnostics: PasteDiagnostics?) -> InputInsertionContext? {
    let startedAt = CFAbsoluteTimeGetCurrent()

    guard AXIsProcessTrusted() else {
        logDebug("[SmartInsert] No accessibility permissions, cannot get insertion context")
        return nil
    }

    guard let context = resolveFocusedAXContext(timeout: 0.2) else {
        if let detectedApp = globalState.lastDetectedFrontApp,
           !detectedApp.isTerminated {
            logDebug("[SmartInsert] No focused element found for app \(detectedApp.bundleIdentifier ?? "unknown")")
        } else {
            logDebug("[SmartInsert] No frontmost application found")
        }
        return nil
    }
    let frontApp = context.app
    let element = context.element

    var roleValue: CFTypeRef?
    let roleError = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
    guard roleError == .success, let roleValue = roleValue, let role = roleValue as? String else {
        logDebug("[SmartInsert] Could not get focused element role")
        return nil
    }

    guard isInputLikeElementForSmartInsert(element, roleHint: role) else {
        logDebug("[SmartInsert] Focused element role is not an input field: \(role)")
        return nil
    }

    let isBrowserApp = appVocabularyBrowserBundleIds.contains(frontApp.bundleIdentifier ?? "")
    func markerContext(supplementing snapshot: InputInsertionContextSnapshot? = nil) -> InputInsertionContext? {
        guard isBrowserApp || accessibilityActivationKind(for: frontApp) == .electron else { return nil }
        let markerStart = ProcessInfo.processInfo.systemUptime
        let markers = SmartInsertTextMarkers.read(from: element)
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - markerStart) * 1000)
        logDebug("[SmartInsert] Text marker probe available=\(markers != nil) elapsedMs=\(elapsed)")
        guard let markers else { return nil }
        if let snapshot, !markers.fillsGap(in: snapshot.fullText, selection: snapshot.selectedRange) {
            return nil
        }

        // The formatter only needs to know whether text is selected. Don't
        // fetch the selection or pass this local range to paste diagnostics.
        let gap = markers.hasSelection ? "\n" : ""
        guard let recovered = deriveInputInsertionContext(
            fullText: markers.before + gap + markers.after,
            selectedRange: CFRange(location: markers.before.utf16.count, length: gap.utf16.count)
        ) else { return nil }
        logDebug("[SmartInsert] Recovered text marker context supplement=\(snapshot != nil) " +
                 "left=\(!markers.before.isEmpty) right=\(!markers.after.isEmpty)")
        guard let original = snapshot?.context else { return recovered }
        let left = original.leftCharacter == nil ? recovered : original
        let right = original.rightCharacter == nil ? recovered : original
        return InputInsertionContext(
            leftCharacter: left.leftCharacter,
            leftNonWhitespaceCharacter: left.leftNonWhitespaceCharacter,
            leftLinePrefix: left.leftLinePrefix,
            isDecoratedPrompt: original.isDecoratedPrompt || recovered.isDecoratedPrompt,
            rightCharacter: right.rightCharacter,
            rightNonWhitespaceCharacter: right.rightNonWhitespaceCharacter,
            rightMeaningfulCharacter: right.rightMeaningfulCharacter,
            rightHasLineBreakBeforeNextNonWhitespace: right.rightHasLineBreakBeforeNextNonWhitespace,
            browserAmbiguousNewlineBoundaryResolution: original.browserAmbiguousNewlineBoundaryResolution
        )
    }

    guard let rootSnapshot = buildInputInsertionContextSnapshot(
        for: element,
        role: role,
        frontApp: frontApp,
        depth: 0
    ) else {
        return markerContext()
    }

    let rootHash = CFHash(element)
    let shouldInspectDescendants = isBrowserApp && !rootSnapshot.isPlaceholderValue && shouldInspectBrowserDescendants(rootSnapshot)

    var chosenSnapshot: InputInsertionContextSnapshot
    if shouldInspectDescendants,
       let cachedSnapshot = cachedBrowserInsertionContextSnapshot(
        appPid: frontApp.processIdentifier,
        rootHash: rootHash,
        frontApp: frontApp,
        rootSnapshot: rootSnapshot,
        insertionText: insertionText
       ) {
        chosenSnapshot = cachedSnapshot
        cacheBrowserInsertionCandidate(
            appPid: frontApp.processIdentifier,
            rootHash: rootHash,
            snapshot: cachedSnapshot
        )
    } else if shouldInspectDescendants,
              let descendantSnapshot = findBestBrowserInsertionContextSnapshot(
                from: element,
                frontApp: frontApp,
                rootSnapshot: rootSnapshot,
                insertionText: insertionText
              ) {
        chosenSnapshot = descendantSnapshot
        if descendantSnapshot.depth > 0 {
            cacheBrowserInsertionCandidate(
                appPid: frontApp.processIdentifier,
                rootHash: rootHash,
                snapshot: descendantSnapshot
            )
            if let reconciliation = reconcileBrowserInsertionSnapshot(descendantSnapshot, against: rootSnapshot) {
                logDebug(
                    "[SmartInsert] Browser subtree candidate reconciled method=\(reconciliation.method.label) " +
                    "mappedRootLocation=\(reconciliation.mappedRootRange.location) " +
                    "rootLocation=\(rootSnapshot.selectedRange.location) " +
                    "delta=\(reconciliation.deltaFromRootSelection) matchedLength=\(reconciliation.matchedLength)"
                )
            }
            logDebug(
                "[SmartInsert] Browser subtree candidate chosen depth=\(descendantSnapshot.depth) " +
                "role=\(descendantSnapshot.role) range={location=\(descendantSnapshot.selectedRange.location), " +
                "length=\(descendantSnapshot.selectedRange.length)} textLength=\(descendantSnapshot.textLength) " +
                "neighborhood=\(descendantSnapshot.neighborhood)"
            )
        } else {
            clearBrowserInsertionCandidate(appPid: frontApp.processIdentifier, rootHash: rootHash)
        }
    } else {
        clearBrowserInsertionCandidate(appPid: frontApp.processIdentifier, rootHash: rootHash)
        chosenSnapshot = rootSnapshot
    }

    if isBrowserApp && !chosenSnapshot.isPlaceholderValue && chosenSnapshot.depth == 0 && chosenSnapshot.selectedRange.length == 0 {
        if let corrected = correctBrowserOffByOneUsingDescendants(
            rootSnapshot: chosenSnapshot,
            rootElement: element,
            frontApp: frontApp
        ) {
            chosenSnapshot = corrected
        }
    }

    let effectiveSnapshot: InputInsertionContextSnapshot
    if isBrowserApp && !chosenSnapshot.isPlaceholderValue {
        effectiveSnapshot = resolvedBrowserInsertionContextSnapshot(from: chosenSnapshot)
    } else {
        effectiveSnapshot = chosenSnapshot
    }

    logDebug(
        "[SmartInsert] Live AX read app=\(frontApp.bundleIdentifier ?? "unknown") role=\(effectiveSnapshot.role) " +
        "range={location=\(effectiveSnapshot.selectedRange.location), length=\(effectiveSnapshot.selectedRange.length)} " +
        "textLength=\(effectiveSnapshot.textLength) thread=\(Thread.isMainThread ? "main" : "background") " +
        "depth=\(effectiveSnapshot.depth) neighborhood=\(effectiveSnapshot.neighborhood) " +
        "elapsedMs=\(Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0).rounded()))"
    )

    diagnostics?.captureContext(
        app: frontApp,
        element: effectiveSnapshot.element,
        focusedElement: element,
        text: effectiveSnapshot.fullText,
        range: effectiveSnapshot.selectedRange,
        role: effectiveSnapshot.role
    )
    // Only corroborate an apparent field edge. A deliberate caret correction,
    // placeholder, or a descendant's local boundary takes precedence.
    if !effectiveSnapshot.isPlaceholderValue, effectiveSnapshot.depth == 0,
       effectiveSnapshot.selectedRange.length == 0,
       effectiveSnapshot.selectedRange.location == rootSnapshot.selectedRange.location,
       effectiveSnapshot.context.leftCharacter == nil || effectiveSnapshot.context.rightCharacter == nil,
       let supplemented = markerContext(supplementing: effectiveSnapshot) {
        return supplemented
    }
    return effectiveSnapshot.context
}

private func shouldInspectBrowserDescendants(_ rootSnapshot: InputInsertionContextSnapshot) -> Bool {
    let hasLeftEvidence =
        rootSnapshot.context.leftCharacter != nil || rootSnapshot.context.leftNonWhitespaceCharacter != nil
    let hasRightEvidence =
        rootSnapshot.context.rightCharacter != nil || rootSnapshot.context.rightNonWhitespaceCharacter != nil

    let evidence = SmartInsertHeuristics.BrowserRootSelectionEvidence(
        selectionLocation: rootSnapshot.selectedRange.location,
        selectionLength: rootSnapshot.selectedRange.length,
        textLength: rootSnapshot.textLength,
        hasLeftEvidence: hasLeftEvidence,
        hasRightEvidence: hasRightEvidence
    )
    return SmartInsertHeuristics.shouldInspectBrowserDescendants(evidence)
}

private func cachedBrowserInsertionContextSnapshot(
    appPid: pid_t,
    rootHash: CFHashCode,
    frontApp: NSRunningApplication,
    rootSnapshot: InputInsertionContextSnapshot,
    insertionText: String?
) -> InputInsertionContextSnapshot? {
    guard let cacheEntry = currentBrowserInsertionCandidate(appPid: appPid, rootHash: rootHash) else {
        return nil
    }

    let role = copyAXRole(from: cacheEntry.element)
    guard shouldConsiderBrowserSelectionCandidate(cacheEntry.element, roleHint: role),
          let snapshot = buildInputInsertionContextSnapshot(
            for: cacheEntry.element,
            role: role ?? "unknown",
            frontApp: frontApp,
            depth: cacheEntry.depth
          ),
          let reconciliation = reconcileBrowserInsertionSnapshot(snapshot, against: rootSnapshot) else {
        clearBrowserInsertionCandidate(appPid: appPid, rootHash: rootHash)
        return nil
    }

    let cachedScore = browserInsertionSnapshotScore(
        snapshot,
        insertionText: insertionText,
        reconciliation: reconciliation
    )
    let rootScore = browserInsertionSnapshotScore(
        rootSnapshot,
        insertionText: insertionText,
        reconciliation: nil
    )
    guard cachedScore >= rootScore else {
        clearBrowserInsertionCandidate(appPid: appPid, rootHash: rootHash)
        return nil
    }

    logDebug(
        "[SmartInsert] Reused cached browser subtree candidate depth=\(snapshot.depth) " +
        "role=\(snapshot.role) method=\(reconciliation.method.label) " +
        "delta=\(reconciliation.deltaFromRootSelection) matchedLength=\(reconciliation.matchedLength)"
    )
    return snapshot
}

private func buildInputInsertionContextSnapshot(
    for element: AXUIElement,
    role: String,
    frontApp: NSRunningApplication,
    depth: Int
) -> InputInsertionContextSnapshot? {
    var valueRef: CFTypeRef?
    let valueError = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef)
    guard valueError == .success, let valueRef = valueRef, let fullText = valueRef as? String else {
        if depth == 0 {
            logDebug("[SmartInsert] Could not get AXValue as String")
        }
        return nil
    }

    var selectedRangeRef: CFTypeRef?
    let selectedRangeError = AXUIElementCopyAttributeValue(element, "AXSelectedTextRange" as CFString, &selectedRangeRef)
    guard selectedRangeError == .success, let selectedRangeRef = selectedRangeRef else {
        if depth == 0 {
            logDebug("[SmartInsert] Could not get AXSelectedTextRange")
        }
        return nil
    }

    guard CFGetTypeID(selectedRangeRef) == AXValueGetTypeID(),
          AXValueGetType(selectedRangeRef as! AXValue) == .cfRange else {
        if depth == 0 {
            logDebug("[SmartInsert] AXSelectedTextRange has unexpected type")
        }
        return nil
    }

    var selectedRange = CFRange(location: 0, length: 0)
    guard AXValueGetValue(selectedRangeRef as! AXValue, .cfRange, &selectedRange) else {
        if depth == 0 {
            logDebug("[SmartInsert] Failed to decode AXSelectedTextRange value")
        }
        return nil
    }

    guard selectedRange.location >= 0, selectedRange.length >= 0 else {
        if depth == 0 {
            logDebug("[SmartInsert] AXSelectedTextRange has invalid negative values")
        }
        return nil
    }

    let nsText = fullText as NSString
    let textLength = nsText.length
    let insertionStart = Int(selectedRange.location)
    let insertionEnd = insertionStart + Int(selectedRange.length)

    guard insertionStart <= textLength, insertionEnd <= textLength else {
        if depth == 0 {
            logDebug("[SmartInsert] AXSelectedTextRange is out of bounds for AXValue")
        }
        return nil
    }

    // Only the focused element's own placeholder is authoritative. Descendant
    // candidates may describe unrelated fields in a browser's accessibility tree.
    var isPlaceholderValue = false
    if depth == 0 && selectedRange.length == 0 && !fullText.isEmpty && insertionStart >= max(0, textLength - 2) {
        var placeholderRef: CFTypeRef?
        let placeholderError = AXUIElementCopyAttributeValue(element, "AXPlaceholderValue" as CFString, &placeholderRef)
        let placeholder = placeholderError == .success ? placeholderRef as? String : nil
        if let placeholder {
            isPlaceholderValue = SmartInsertHeuristics.isEmptyPlaceholderValue(
                value: fullText,
                placeholder: placeholder,
                selectionLocation: insertionStart,
                selectionLength: Int(selectedRange.length)
            )
        }
        logDebug("[SmartInsert] Focused placeholder check available=\(placeholder != nil) matched=\(isPlaceholderValue)")
    }

    let contextText = isPlaceholderValue ? "" : fullText
    let contextRange = isPlaceholderValue ? CFRange(location: 0, length: 0) : selectedRange
    guard let context = deriveInputInsertionContext(fullText: contextText, selectedRange: contextRange) else {
        if depth == 0 {
            logDebug("[SmartInsert] Failed to derive insertion context from AXValue")
        }
        return nil
    }

    return InputInsertionContextSnapshot(
        element: element,
        context: context,
        role: role,
        textLength: textLength,
        selectedRange: selectedRange,
        depth: depth,
        neighborhood: isPlaceholderValue ? "[placeholder]" : debugCaretNeighborhoodSnippet(fullText: fullText, selectedRange: selectedRange),
        fullText: fullText,
        isPlaceholderValue: isPlaceholderValue
    )
}

private func deriveInputInsertionContext(
    fullText: String,
    selectedRange: CFRange
) -> InputInsertionContext? {
    guard selectedRange.location >= 0, selectedRange.length >= 0 else {
        return nil
    }

    let nsText = fullText as NSString
    let textLength = nsText.length
    let insertionStart = Int(selectedRange.location)
    let insertionEnd = insertionStart + Int(selectedRange.length)

    guard insertionStart <= textLength, insertionEnd <= textLength else {
        return nil
    }

    var leftCharacter: Character?
    if insertionStart > 0 {
        let leftRange = nsText.rangeOfComposedCharacterSequence(at: insertionStart - 1)
        let leftString = nsText.substring(with: leftRange)
        leftCharacter = leftString.first
    }

    var leftNonWhitespaceCharacter: Character?
    if insertionStart > 0 {
        var cursor = insertionStart
        while cursor > 0 {
            let range = nsText.rangeOfComposedCharacterSequence(at: cursor - 1)
            let value = nsText.substring(with: range)
            if let character = value.first,
               !character.isWhitespace,
               !isIgnorableBoundaryCharacterForSmartInsert(character) {
                leftNonWhitespaceCharacter = character
                break
            }
            cursor = range.location
        }
    }

    var leftLinePrefix = ""
    let lineStart: Int
    if insertionStart == 0 {
        lineStart = 0
    } else {
        let searchRange = NSRange(location: 0, length: insertionStart)
        let newlineRange = nsText.range(
            of: "\n",
            options: .backwards,
            range: searchRange
        )
        lineStart = newlineRange.location == NSNotFound ? 0 : newlineRange.location + newlineRange.length
    }
    if lineStart <= insertionStart {
        leftLinePrefix = nsText.substring(with: NSRange(location: lineStart, length: insertionStart - lineStart))
    }

    var rightCharacter: Character?
    if insertionEnd < textLength {
        let rightRange = nsText.rangeOfComposedCharacterSequence(at: insertionEnd)
        let rightString = nsText.substring(with: rightRange)
        rightCharacter = rightString.first
    }

    var rightNonWhitespaceCharacter: Character?
    var rightMeaningfulCharacter: Character?
    var isDecoratedPrompt = false
    var rightHasLineBreakBeforeNextNonWhitespace = false
    if insertionEnd < textLength {
        let rightText = nsText.substring(with: NSRange(location: insertionEnd, length: textLength - insertionEnd))
        isDecoratedPrompt = SmartInsertHeuristics.isDecoratedPrompt(
            leftLinePrefix: leftLinePrefix,
            rightText: rightText,
            selectionLength: selectedRange.length
        )
        rightMeaningfulCharacter = SmartInsertBoundary.effectiveRightContextCharacter(in: rightText)

        var cursor = insertionEnd
        while cursor < textLength {
            let range = nsText.rangeOfComposedCharacterSequence(at: cursor)
            let value = nsText.substring(with: range)
            if let character = value.first,
               !character.isWhitespace,
               !isIgnorableBoundaryCharacterForSmartInsert(character) {
                rightNonWhitespaceCharacter = character
                break
            }
            if value.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }) {
                rightHasLineBreakBeforeNextNonWhitespace = true
            }
            cursor = range.location + range.length
        }
    }

    return InputInsertionContext(
        leftCharacter: leftCharacter,
        leftNonWhitespaceCharacter: leftNonWhitespaceCharacter,
        leftLinePrefix: leftLinePrefix,
        isDecoratedPrompt: isDecoratedPrompt,
        rightCharacter: rightCharacter,
        rightNonWhitespaceCharacter: rightNonWhitespaceCharacter,
        rightMeaningfulCharacter: rightMeaningfulCharacter,
        rightHasLineBreakBeforeNextNonWhitespace: rightHasLineBreakBeforeNextNonWhitespace
    )
}

private func resolvedBrowserInsertionContextSnapshot(
    from snapshot: InputInsertionContextSnapshot
) -> InputInsertionContextSnapshot {
    let inlineCorrectedSnapshot = correctedBrowserInlineCaretDriftSnapshot(from: snapshot)
    let effectiveSnapshot: InputInsertionContextSnapshot
    if inlineCorrectedSnapshot.selectedRange.location == snapshot.selectedRange.location {
        effectiveSnapshot = correctedBrowserTextPatternCaretSnapshot(from: snapshot)
    } else {
        effectiveSnapshot = inlineCorrectedSnapshot
    }
    return resolvedBrowserAmbiguousNewlineSnapshot(from: effectiveSnapshot)
}

private func correctBrowserOffByOneUsingDescendants(
    rootSnapshot: InputInsertionContextSnapshot,
    rootElement: AXUIElement,
    frontApp: NSRunningApplication
) -> InputInsertionContextSnapshot? {
    var queue: [(element: AXUIElement, depth: Int)] = [(rootElement, 0)]
    var seen = Set<CFHashCode>()
    var visited = 0
    let maxDepth = 6
    let maxNodes = 200

    while !queue.isEmpty && visited < maxNodes {
        let current = queue.removeFirst()
        visited += 1

        let hash = CFHash(current.element)
        if !seen.insert(hash).inserted { continue }

        if current.depth > 0 {
            let role = copyAXRole(from: current.element)
            if shouldConsiderBrowserSelectionCandidate(current.element, roleHint: role),
               let snapshot = buildInputInsertionContextSnapshot(
                for: current.element,
                role: role ?? "unknown",
                frontApp: frontApp,
                depth: current.depth
               ),
               let corrected = validateBrowserOffByOneDescendant(
                snapshot,
                rootSnapshot: rootSnapshot
               ) {
                return corrected
            }
        }

        guard current.depth < maxDepth else { continue }
        for child in getAXTraversalChildren(of: current.element) {
            queue.append((child, current.depth + 1))
        }
    }

    return nil
}

private func validateBrowserOffByOneDescendant(
    _ candidate: InputInsertionContextSnapshot,
    rootSnapshot: InputInsertionContextSnapshot
) -> InputInsertionContextSnapshot? {
    guard candidate.depth > 0,
          candidate.textLength >= 10,
          candidate.textLength < rootSnapshot.textLength,
          candidate.fullText != rootSnapshot.fullText else {
        return nil
    }

    guard candidate.selectedRange.location >= 3 else {
        return nil
    }

    guard let matchedRange = uniqueBrowserTextRange(
        of: candidate.fullText,
        in: rootSnapshot.fullText
    ) else {
        return nil
    }

    let mappedLocation = matchedRange.location + candidate.selectedRange.location
    let rootLocation = rootSnapshot.selectedRange.location
    guard mappedLocation > rootLocation else {
        return nil
    }

    let expectedDelta = countNewlinesBeforePosition(mappedLocation, in: rootSnapshot.fullText)
    guard expectedDelta > 0, mappedLocation == rootLocation + expectedDelta else {
        return nil
    }

    let mappedRange = CFRange(location: mappedLocation, length: rootSnapshot.selectedRange.length)
    guard let mappedContext = deriveInputInsertionContext(
        fullText: rootSnapshot.fullText,
        selectedRange: mappedRange
    ) else {
        return nil
    }

    guard browserContextsMatch(candidate.context, mappedContext) else {
        return nil
    }

    logDebug(
        "[SmartInsert] Browser newline-offset corrected via descendant rawLocation=\(rootLocation) " +
        "correctedLocation=\(mappedLocation) delta=\(expectedDelta) depth=\(candidate.depth) " +
        "matchedLength=\(matchedRange.length)"
    )

    return InputInsertionContextSnapshot(
        element: rootSnapshot.element,
        context: mappedContext,
        role: rootSnapshot.role,
        textLength: rootSnapshot.textLength,
        selectedRange: mappedRange,
        depth: rootSnapshot.depth,
        neighborhood: debugCaretNeighborhoodSnippet(
            fullText: rootSnapshot.fullText,
            selectedRange: mappedRange
        ),
        fullText: rootSnapshot.fullText
    )
}

private func countNewlinesBeforePosition(_ position: Int, in text: String) -> Int {
    let nsText = text as NSString
    let upperBound = min(position, nsText.length)
    guard upperBound > 0 else { return 0 }
    var count = 0
    var cursor = 0
    while cursor < upperBound {
        let range = nsText.rangeOfComposedCharacterSequence(at: cursor)
        let str = nsText.substring(with: range)
        if str.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }) {
            count += 1
        }
        cursor = range.location + range.length
    }
    return count
}

private func correctedBrowserTextPatternCaretSnapshot(
    from snapshot: InputInsertionContextSnapshot
) -> InputInsertionContextSnapshot {
    guard snapshot.depth == 0,
          snapshot.selectedRange.length == 0 else {
        return snapshot
    }

    let nsText = snapshot.fullText as NSString
    var currentLocation = Int(snapshot.selectedRange.location)

    guard currentLocation > 0, currentLocation < snapshot.textLength else {
        return snapshot
    }

    // Verify left is a word character (we're inside or at the end of a word)
    let initialLeftRange = nsText.rangeOfComposedCharacterSequence(at: currentLocation - 1)
    guard let initialLeftChar = nsText.substring(with: initialLeftRange).first,
          initialLeftChar.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else {
        return snapshot
    }

    // Scan right through word characters to find the next non-word character.
    // If it's terminal punctuation followed by whitespace/end, advance past it.
    var scanPos = currentLocation
    let maxScan = min(currentLocation + 5, snapshot.textLength)
    var foundTerminalPunct = false

    while scanPos < maxScan {
        let charRange = nsText.rangeOfComposedCharacterSequence(at: scanPos)
        let charStr = nsText.substring(with: charRange)
        guard let ch = charStr.first else { break }

        if ch.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
            scanPos = charRange.location + charRange.length
            continue
        }

        if ".!?".contains(ch) {
            let afterPunct = charRange.location + charRange.length
            var afterPunctOk = afterPunct >= snapshot.textLength
            if !afterPunctOk, afterPunct < snapshot.textLength {
                let afterRange = nsText.rangeOfComposedCharacterSequence(at: afterPunct)
                if let afterChar = nsText.substring(with: afterRange).first {
                    afterPunctOk = afterChar.isWhitespace
                }
            }
            if afterPunctOk {
                currentLocation = afterPunct
                foundTerminalPunct = true
            }
        }
        break
    }

    guard foundTerminalPunct else {
        return snapshot
    }

    // Optionally advance past a space at a sentence boundary (punct + space + Uppercase)
    if currentLocation < snapshot.textLength {
        let newRightRange = nsText.rangeOfComposedCharacterSequence(at: currentLocation)
        if let newRight = nsText.substring(with: newRightRange).first,
           newRight == " " || newRight == "\u{00A0}" {
            var scanCursor = newRightRange.location + newRightRange.length
            while scanCursor < snapshot.textLength {
                let scanRange = nsText.rangeOfComposedCharacterSequence(at: scanCursor)
                if let c = nsText.substring(with: scanRange).first, !c.isWhitespace {
                    if String(c).rangeOfCharacter(from: .uppercaseLetters) != nil {
                        currentLocation = newRightRange.location + newRightRange.length
                    }
                    break
                }
                scanCursor = scanRange.location + scanRange.length
            }
        }
    }

    guard currentLocation != Int(snapshot.selectedRange.location) else {
        return snapshot
    }

    let correctedRange = CFRange(location: currentLocation, length: snapshot.selectedRange.length)
    guard let correctedContext = deriveInputInsertionContext(
        fullText: snapshot.fullText,
        selectedRange: correctedRange
    ) else {
        return snapshot
    }

    logDebug(
        "[SmartInsert] Browser text-pattern caret correction rawLocation=\(snapshot.selectedRange.location) " +
        "correctedLocation=\(currentLocation)"
    )

    return InputInsertionContextSnapshot(
        element: snapshot.element,
        context: correctedContext,
        role: snapshot.role,
        textLength: snapshot.textLength,
        selectedRange: correctedRange,
        depth: snapshot.depth,
        neighborhood: debugCaretNeighborhoodSnippet(
            fullText: snapshot.fullText,
            selectedRange: correctedRange
        ),
        fullText: snapshot.fullText
    )
}

private func correctedBrowserInlineCaretDriftSnapshot(
    from snapshot: InputInsertionContextSnapshot
) -> InputInsertionContextSnapshot {
    guard snapshot.depth == 0,
          snapshot.selectedRange.length == 0,
          let correctedRange = correctedBrowserInlineCaretDriftRange(from: snapshot),
          correctedRange.location != snapshot.selectedRange.location,
          let correctedContext = deriveInputInsertionContext(
            fullText: snapshot.fullText,
            selectedRange: correctedRange
          ) else {
        return snapshot
    }

    logDebug(
        "[SmartInsert] Browser inline caret drift corrected rawLocation=\(snapshot.selectedRange.location) " +
        "correctedLocation=\(correctedRange.location)"
    )

    return InputInsertionContextSnapshot(
        element: snapshot.element,
        context: correctedContext,
        role: snapshot.role,
        textLength: snapshot.textLength,
        selectedRange: correctedRange,
        depth: snapshot.depth,
        neighborhood: debugCaretNeighborhoodSnippet(fullText: snapshot.fullText, selectedRange: correctedRange),
        fullText: snapshot.fullText
    )
}

private func correctedBrowserInlineCaretDriftRange(
    from snapshot: InputInsertionContextSnapshot
) -> CFRange? {
    let insertionLocation = Int(snapshot.selectedRange.location)
    guard insertionLocation < snapshot.textLength else {
        return nil
    }

    guard let caretBounds = copyAXBoundsForRange(
        NSRange(location: insertionLocation, length: 0),
        from: snapshot.element
    ), caretBounds.height >= 2 else {
        return nil
    }

    var correctedLocation: Int?
    var candidateLocation = insertionLocation

    while candidateLocation < snapshot.textLength,
          let candidate = browserInlineCaretDriftCandidate(
            in: snapshot,
            at: candidateLocation,
            caretBounds: caretBounds
          ),
          SmartInsertHeuristics.shouldCorrectBrowserInlineCaretDrift(candidate.evidence) {
        correctedLocation = candidate.nextLocation
        if SmartInsertHeuristics.shouldStopBrowserInlineCaretDriftAfterCorrection(candidate.evidence) {
            break
        }
        candidateLocation = candidate.nextLocation
    }

    guard let correctedLocation, correctedLocation != insertionLocation else {
        return nil
    }

    return CFRange(location: correctedLocation, length: snapshot.selectedRange.length)
}

private func browserInlineCaretDriftCandidate(
    in snapshot: InputInsertionContextSnapshot,
    at location: Int,
    caretBounds: CGRect
) -> (evidence: SmartInsertHeuristics.BrowserInlineCaretDriftEvidence, nextLocation: Int)? {
    guard location < snapshot.textLength else {
        return nil
    }

    let nsText = snapshot.fullText as NSString
    let rightRange = nsText.rangeOfComposedCharacterSequence(at: location)
    let rightString = nsText.substring(with: rightRange)
    guard let rightCharacter = rightString.first,
          let rightBounds = copyAXBoundsForRange(rightRange, from: snapshot.element),
          rightBounds.height >= 2 else {
        return nil
    }

    let nextCursor = rightRange.location + rightRange.length
    let nextCharacterAfterRight: Character?
    let nextCharacterAfterRightRange: NSRange?
    let nextCharacterAfterRightMinX: Double?
    if nextCursor < snapshot.textLength {
        let nextRange = nsText.rangeOfComposedCharacterSequence(at: nextCursor)
        nextCharacterAfterRight = nsText.substring(with: nextRange).first
        nextCharacterAfterRightRange = nextRange
        if let nextBounds = copyAXBoundsForRange(nextRange, from: snapshot.element) {
            nextCharacterAfterRightMinX = Double(nextBounds.minX)
        } else {
            nextCharacterAfterRightMinX = nil
        }
    } else {
        nextCharacterAfterRight = nil
        nextCharacterAfterRightRange = nil
        nextCharacterAfterRightMinX = nil
    }

    var hasWhitespaceBeforeNextNonWhitespaceAfterRight = false
    var hasNextNonWhitespaceAfterRight = false
    var nextNonWhitespaceAfterRightStartsUppercase = false
    var scanCursor = nextCursor
    while scanCursor < snapshot.textLength {
        let scanRange = nsText.rangeOfComposedCharacterSequence(at: scanCursor)
        let value = nsText.substring(with: scanRange)
        if let character = value.first,
           !character.isWhitespace,
           !isIgnorableBoundaryCharacterForSmartInsert(character) {
            hasNextNonWhitespaceAfterRight = true
            nextNonWhitespaceAfterRightStartsUppercase =
                String(character).rangeOfCharacter(from: .uppercaseLetters) != nil
            break
        }
        if value.contains(where: { $0.isWhitespace }) {
            hasWhitespaceBeforeNextNonWhitespaceAfterRight = true
        }
        scanCursor = scanRange.location + scanRange.length
    }

    let nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation: Bool
    if let nextCharacterAfterRight,
       ".!?".contains(nextCharacterAfterRight),
       let nextCharacterAfterRightRange {
        var hasWhitespaceBeforeNextNonWhitespaceAfterPunctuation = false
        var nextNonWhitespaceAfterPunctuationStartsUppercase = false
        var punctuationScanCursor = nextCharacterAfterRightRange.location + nextCharacterAfterRightRange.length

        while punctuationScanCursor < snapshot.textLength {
            let scanRange = nsText.rangeOfComposedCharacterSequence(at: punctuationScanCursor)
            let value = nsText.substring(with: scanRange)
            if let character = value.first,
               !character.isWhitespace,
               !isIgnorableBoundaryCharacterForSmartInsert(character) {
                nextNonWhitespaceAfterPunctuationStartsUppercase =
                    String(character).rangeOfCharacter(from: .uppercaseLetters) != nil
                break
            }
            if value.contains(where: { $0.isWhitespace }) {
                hasWhitespaceBeforeNextNonWhitespaceAfterPunctuation = true
            }
            punctuationScanCursor = scanRange.location + scanRange.length
        }

        nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation =
            hasWhitespaceBeforeNextNonWhitespaceAfterPunctuation &&
            nextNonWhitespaceAfterPunctuationStartsUppercase
    } else {
        nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation = false
    }

    return (
        SmartInsertHeuristics.BrowserInlineCaretDriftEvidence(
            caretX: Double(caretBounds.minX),
            rightCharacterMinX: Double(rightBounds.minX),
            rightCharacterMaxX: Double(rightBounds.maxX),
            caretAndRightShareLine: abs(caretBounds.midY - rightBounds.midY) < 4,
            rightCharacterIsWhitespace: rightCharacter.isWhitespace,
            rightCharacterContainsLineBreak: rightString.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }),
            rightCharacterIsWord: isSmartInsertWordCharacter(rightCharacter),
            rightCharacterIsTerminalPunctuation: ".!?".contains(rightCharacter),
            hasNextNonWhitespaceAfterRight: hasNextNonWhitespaceAfterRight,
            nextCharacterAfterRightMinX: nextCharacterAfterRightMinX,
            nextCharacterAfterRightIsWhitespace: nextCharacterAfterRight?.isWhitespace == true,
            nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation: nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation,
            rightCharacterFollowedBySentenceBoundaryBeforeNextNonWhitespace: hasWhitespaceBeforeNextNonWhitespaceAfterRight,
            nextNonWhitespaceAfterRightStartsUppercase: nextNonWhitespaceAfterRightStartsUppercase
        ),
        nextCursor
    )
}

private func resolvedBrowserAmbiguousNewlineSnapshot(
    from snapshot: InputInsertionContextSnapshot
) -> InputInsertionContextSnapshot {
    guard snapshot.depth == 0,
          snapshot.selectedRange.length == 0,
          SmartInsertHeuristics.isAmbiguousBrowserNewlineBoundary(
            leftCharacter: snapshot.context.leftCharacter,
            leftNonWhitespaceCharacter: snapshot.context.leftNonWhitespaceCharacter,
            rightCharacter: snapshot.context.rightCharacter,
            rightNonWhitespaceCharacter: snapshot.context.rightNonWhitespaceCharacter,
            rightHasLineBreakBeforeNextNonWhitespace: snapshot.context.rightHasLineBreakBeforeNextNonWhitespace
          ) else {
        return snapshot
    }

    let resolution = resolveAmbiguousBrowserNewlineBoundaryUsingGeometry(for: snapshot)
    switch resolution {
    case .lineStart:
        logDebug("[SmartInsert] Browser ambiguous newline boundary resolved via geometry as line-start")
    case .beforeNewline:
        logDebug("[SmartInsert] Browser ambiguous newline boundary resolved via geometry as before-newline")
    case .unresolved:
        logDebug("[SmartInsert] Browser ambiguous newline boundary unresolved by geometry; trusting root before-newline boundary")
    }

    return InputInsertionContextSnapshot(
        element: snapshot.element,
        context: InputInsertionContext(
            leftCharacter: snapshot.context.leftCharacter,
            leftNonWhitespaceCharacter: snapshot.context.leftNonWhitespaceCharacter,
            leftLinePrefix: snapshot.context.leftLinePrefix,
            rightCharacter: snapshot.context.rightCharacter,
            rightNonWhitespaceCharacter: snapshot.context.rightNonWhitespaceCharacter,
            rightMeaningfulCharacter: snapshot.context.rightMeaningfulCharacter,
            rightHasLineBreakBeforeNextNonWhitespace: snapshot.context.rightHasLineBreakBeforeNextNonWhitespace,
            browserAmbiguousNewlineBoundaryResolution: resolution
        ),
        role: snapshot.role,
        textLength: snapshot.textLength,
        selectedRange: snapshot.selectedRange,
        depth: snapshot.depth,
        neighborhood: snapshot.neighborhood,
        fullText: snapshot.fullText
    )
}

private func resolveAmbiguousBrowserNewlineBoundaryUsingGeometry(
    for snapshot: InputInsertionContextSnapshot
) -> SmartInsertHeuristics.BrowserAmbiguousNewlineBoundaryResolution {
    guard let geometryEvidence = browserAmbiguousNewlineGeometryEvidence(for: snapshot) else {
        return .unresolved
    }

    return SmartInsertHeuristics.resolveAmbiguousBrowserNewlineBoundaryUsingGeometry(geometryEvidence)
}

private func browserAmbiguousNewlineGeometryEvidence(
    for snapshot: InputInsertionContextSnapshot
) -> SmartInsertHeuristics.BrowserAmbiguousNewlineGeometryEvidence? {
    let insertionLocation = Int(snapshot.selectedRange.location)

    guard let previousRange = previousMeaningfulSmartInsertCharacterRange(
        in: snapshot.fullText,
        before: insertionLocation
    ),
    let nextRange = nextMeaningfulSmartInsertCharacterRange(
        in: snapshot.fullText,
        from: insertionLocation
    ),
    let caretBounds = copyAXBoundsForRange(
        NSRange(location: insertionLocation, length: 0),
        from: snapshot.element
    ),
    let previousBounds = copyAXBoundsForRange(previousRange, from: snapshot.element),
    let nextBounds = copyAXBoundsForRange(nextRange, from: snapshot.element) else {
        return nil
    }

    return SmartInsertHeuristics.BrowserAmbiguousNewlineGeometryEvidence(
        caretMidY: Double(caretBounds.midY),
        previousMidY: Double(previousBounds.midY),
        nextMidY: Double(nextBounds.midY)
    )
}

private func previousMeaningfulSmartInsertCharacterRange(
    in fullText: String,
    before location: Int
) -> NSRange? {
    let nsText = fullText as NSString
    var cursor = location

    while cursor > 0 {
        let range = nsText.rangeOfComposedCharacterSequence(at: cursor - 1)
        let value = nsText.substring(with: range)
        if let character = value.first,
           !character.isWhitespace,
           !isIgnorableBoundaryCharacterForSmartInsert(character) {
            return range
        }
        cursor = range.location
    }

    return nil
}

private func nextMeaningfulSmartInsertCharacterRange(
    in fullText: String,
    from location: Int
) -> NSRange? {
    let nsText = fullText as NSString
    let textLength = nsText.length
    var cursor = location

    while cursor < textLength {
        let range = nsText.rangeOfComposedCharacterSequence(at: cursor)
        let value = nsText.substring(with: range)
        if let character = value.first,
           !character.isWhitespace,
           !isIgnorableBoundaryCharacterForSmartInsert(character) {
            return range
        }
        cursor = range.location + range.length
    }

    return nil
}

private func copyAXBoundsForRange(
    _ range: NSRange,
    from element: AXUIElement
) -> CGRect? {
    var cfRange = CFRange(location: range.location, length: range.length)
    guard let parameter = AXValueCreate(.cfRange, &cfRange) else {
        return nil
    }

    var boundsValue: CFTypeRef?
    let error = AXUIElementCopyParameterizedAttributeValue(
        element,
        "AXBoundsForRange" as CFString,
        parameter,
        &boundsValue
    )
    guard error == .success, let boundsValue else {
        return nil
    }

    guard CFGetTypeID(boundsValue) == AXValueGetTypeID() else {
        return nil
    }

    let axValue = unsafeBitCast(boundsValue, to: AXValue.self)
    guard AXValueGetType(axValue) == .cgRect else {
        return nil
    }

    var rect = CGRect.zero
    guard AXValueGetValue(axValue, .cgRect, &rect) else {
        return nil
    }

    return rect
}

private func findBestBrowserInsertionContextSnapshot(
    from root: AXUIElement,
    frontApp: NSRunningApplication,
    rootSnapshot: InputInsertionContextSnapshot,
    insertionText: String?
) -> InputInsertionContextSnapshot? {
    var bestSnapshot: InputInsertionContextSnapshot?
    var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
    var seen = Set<CFHashCode>()
    var visited = 0
    let maxDepth = 14
    let maxNodes = 500

    while !queue.isEmpty && visited < maxNodes {
        let current = queue.removeFirst()
        visited += 1

        let hash = CFHash(current.element)
        if !seen.insert(hash).inserted {
            continue
        }

        let role = copyAXRole(from: current.element)

        if shouldConsiderBrowserSelectionCandidate(current.element, roleHint: role),
           let snapshot = buildInputInsertionContextSnapshot(
            for: current.element,
            role: role ?? "unknown",
            frontApp: frontApp,
            depth: current.depth
           ) {
            if bestSnapshot == nil || shouldPreferBrowserInsertionSnapshot(
                snapshot,
                over: bestSnapshot!,
                rootSnapshot: rootSnapshot,
                insertionText: insertionText
            ) {
                bestSnapshot = snapshot
            }
        }

        guard current.depth < maxDepth else { continue }
        for child in getAXTraversalChildren(of: current.element) {
            queue.append((child, current.depth + 1))
        }
    }

    return bestSnapshot
}

private func currentBrowserInsertionCandidate(appPid: pid_t, rootHash: CFHashCode) -> BrowserInsertionCandidateCacheEntry? {
    browserInsertionCandidateCacheQueue.sync {
        guard let cacheEntry = browserInsertionCandidateCache else {
            return nil
        }

        if cacheEntry.appPid != appPid || cacheEntry.rootHash != rootHash {
            return nil
        }

        if Date().timeIntervalSince(cacheEntry.timestamp) > browserInsertionCandidateCacheValidity {
            browserInsertionCandidateCacheQueue.async(flags: .barrier) {
                if let current = browserInsertionCandidateCache,
                   current.appPid == appPid,
                   current.rootHash == rootHash {
                    browserInsertionCandidateCache = nil
                }
            }
            return nil
        }

        return cacheEntry
    }
}

private func cacheBrowserInsertionCandidate(
    appPid: pid_t,
    rootHash: CFHashCode,
    snapshot: InputInsertionContextSnapshot
) {
    guard snapshot.depth > 0 else {
        clearBrowserInsertionCandidate(appPid: appPid, rootHash: rootHash)
        return
    }

    browserInsertionCandidateCacheQueue.sync(flags: .barrier) {
        browserInsertionCandidateCache = BrowserInsertionCandidateCacheEntry(
            appPid: appPid,
            rootHash: rootHash,
            element: snapshot.element,
            depth: snapshot.depth,
            timestamp: Date()
        )
    }
}

private func clearBrowserInsertionCandidate(appPid: pid_t, rootHash: CFHashCode) {
    browserInsertionCandidateCacheQueue.sync(flags: .barrier) {
        guard let cacheEntry = browserInsertionCandidateCache,
              cacheEntry.appPid == appPid,
              cacheEntry.rootHash == rootHash else {
            return
        }
        browserInsertionCandidateCache = nil
    }
}

private func shouldConsiderBrowserSelectionCandidate(_ element: AXUIElement, roleHint: String?) -> Bool {
    if isInputLikeElementForSmartInsert(element, roleHint: roleHint) {
        return true
    }

    if let roleHint {
        let excludedRoles = Set([
            "AXButton",
            "AXCheckBox",
            "AXDisclosureTriangle",
            "AXHeading",
            "AXImage",
            "AXLink",
            "AXMenuButton",
            "AXMenuItem",
            "AXPopUpButton",
            "AXRadioButton",
            "AXSwitch",
            "AXTab",
            "AXToolbar",
            "AXWindow"
        ])
        if excludedRoles.contains(roleHint) {
            return false
        }
    }

    var valueRef: CFTypeRef?
    let valueError = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef)
    guard valueError == .success, let value = valueRef as? String else {
        return false
    }

    if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return false
    }

    var selectedRangeRef: CFTypeRef?
    let selectedRangeError = AXUIElementCopyAttributeValue(element, "AXSelectedTextRange" as CFString, &selectedRangeRef)
    guard selectedRangeError == .success, let selectedRangeRef else {
        return false
    }

    guard CFGetTypeID(selectedRangeRef) == AXValueGetTypeID(),
          AXValueGetType(selectedRangeRef as! AXValue) == .cfRange else {
        return false
    }

    return true
}

private func shouldPreferBrowserInsertionSnapshot(
    _ candidate: InputInsertionContextSnapshot,
    over current: InputInsertionContextSnapshot,
    rootSnapshot: InputInsertionContextSnapshot,
    insertionText: String?
) -> Bool {
    let candidateReconciliation = reconcileBrowserInsertionSnapshot(candidate, against: rootSnapshot)
    let currentReconciliation = reconcileBrowserInsertionSnapshot(current, against: rootSnapshot)

    if let reconciliationPreference = shouldPreferBrowserReconciliation(
        candidateReconciliation,
        over: currentReconciliation
    ) {
        return reconciliationPreference
    }

    let candidateScore = browserInsertionSnapshotScore(
        candidate,
        insertionText: insertionText,
        reconciliation: candidateReconciliation
    )
    let currentScore = browserInsertionSnapshotScore(
        current,
        insertionText: insertionText,
        reconciliation: currentReconciliation
    )

    if candidateScore != currentScore {
        return candidateScore > currentScore
    }

    if candidate.depth != current.depth {
        return candidate.depth > current.depth
    }

    if candidate.textLength != current.textLength {
        return candidate.textLength < current.textLength
    }

    return false
}

private func browserInsertionSnapshotScore(
    _ snapshot: InputInsertionContextSnapshot,
    insertionText: String?,
    reconciliation: BrowserInsertionReconciliation?
) -> Int {
    var score = 0

    switch snapshot.role {
    case "AXTextArea":
        score += 120
    case "AXTextField", "AXSearchField", "AXComboBox":
        score += 100
    case "AXStaticText":
        score += 20
    case "AXGroup":
        score += 10
    default:
        score += 0
    }

    if snapshot.textLength >= 200 {
        score += 60
    } else if snapshot.textLength >= 80 {
        score += 30
    } else if snapshot.textLength >= 40 {
        score += 5
    } else {
        score -= 40
    }

    if snapshot.selectedRange.location > 0 || snapshot.selectedRange.length > 0 {
        score += 30
    } else {
        score -= 25
    }

    if snapshot.context.leftCharacter != nil {
        score += 10
    }
    if snapshot.context.rightCharacter != nil {
        score += 10
    }

    if snapshot.context.leftNonWhitespaceCharacter != nil {
        score += 10
    }
    if snapshot.context.rightNonWhitespaceCharacter != nil {
        score += 10
    }

    if snapshot.context.leftCharacter.map({ $0.isWhitespace }) == true ||
        snapshot.context.rightCharacter.map({ $0.isWhitespace }) == true {
        score += 5
    }

    if snapshot.role == "AXStaticText" {
        if snapshot.textLength < 80 {
            score -= 50
        }
        if snapshot.selectedRange.location == 0 && snapshot.selectedRange.length == 0 {
            score -= 40
        }

        if let reconciliation,
           reconciliation.method == .exactFragment,
           reconciliation.deltaFromRootSelection == 0 {
            let hasLocalLeftEvidence =
                snapshot.context.leftCharacter != nil || snapshot.context.leftNonWhitespaceCharacter != nil
            let hasLocalRightEvidence =
                snapshot.context.rightCharacter != nil || snapshot.context.rightNonWhitespaceCharacter != nil
            if hasLocalLeftEvidence && hasLocalRightEvidence {
                score += 80
            }
        }
    }

    if let insertionText, isSentenceLikeSmartInsertText(insertionText) {
        score += browserSentenceBoundaryScore(snapshot)
    }

    if let reconciliation {
        switch reconciliation.method {
        case .exactFragment:
            score += 120
        case .caretAnchor:
            score += 80
        }

        if reconciliation.deltaFromRootSelection == 0 {
            score += 15
        } else if reconciliation.deltaFromRootSelection <= 48 {
            score += 900 - (reconciliation.deltaFromRootSelection * 12)
        } else if reconciliation.deltaFromRootSelection <= 160 {
            score += 220 - reconciliation.deltaFromRootSelection
        }

        score += min(reconciliation.matchedLength, 120) / 4
    }

    return score
}

private func shouldPreferBrowserReconciliation(
    _ candidate: BrowserInsertionReconciliation?,
    over current: BrowserInsertionReconciliation?
) -> Bool? {
    let candidateStrong = isStrongBrowserReconciliation(candidate)
    let currentStrong = isStrongBrowserReconciliation(current)

    if candidateStrong != currentStrong {
        return candidateStrong
    }

    guard candidateStrong, let candidate, let current else {
        return nil
    }

    if candidate.deltaFromRootSelection != current.deltaFromRootSelection {
        return candidate.deltaFromRootSelection < current.deltaFromRootSelection
    }

    if candidate.method.rawValue != current.method.rawValue {
        return candidate.method.rawValue > current.method.rawValue
    }

    if candidate.matchedLength != current.matchedLength {
        return candidate.matchedLength > current.matchedLength
    }

    return nil
}

private func isStrongBrowserReconciliation(_ reconciliation: BrowserInsertionReconciliation?) -> Bool {
    guard let reconciliation else {
        return false
    }
    return reconciliation.deltaFromRootSelection > 0 && reconciliation.deltaFromRootSelection <= 48
}

private func reconcileBrowserInsertionSnapshot(
    _ snapshot: InputInsertionContextSnapshot,
    against rootSnapshot: InputInsertionContextSnapshot
) -> BrowserInsertionReconciliation? {
    guard snapshot.depth > 0 else {
        return nil
    }
    guard snapshot.textLength >= 24, snapshot.textLength < rootSnapshot.textLength else {
        return nil
    }
    guard snapshot.fullText != rootSnapshot.fullText else {
        return nil
    }

    if let matchedRange = uniqueBrowserTextRange(of: snapshot.fullText, in: rootSnapshot.fullText),
       let reconciliation = makeBrowserInsertionReconciliation(
        candidate: snapshot,
        rootSnapshot: rootSnapshot,
        matchedRootRange: matchedRange,
        caretOffsetInMatch: snapshot.selectedRange.location,
        method: .exactFragment
       ) {
        return reconciliation
    }

    guard let caretAnchor = browserCaretAnchor(for: snapshot),
          let matchedRange = uniqueBrowserTextRange(of: caretAnchor.text, in: rootSnapshot.fullText) else {
        return nil
    }

    return makeBrowserInsertionReconciliation(
        candidate: snapshot,
        rootSnapshot: rootSnapshot,
        matchedRootRange: matchedRange,
        caretOffsetInMatch: caretAnchor.caretOffset,
        method: .caretAnchor
    )
}

private func makeBrowserInsertionReconciliation(
    candidate: InputInsertionContextSnapshot,
    rootSnapshot: InputInsertionContextSnapshot,
    matchedRootRange: NSRange,
    caretOffsetInMatch: Int,
    method: BrowserInsertionReconciliationMethod
) -> BrowserInsertionReconciliation? {
    let mappedRootLocation = matchedRootRange.location + caretOffsetInMatch
    let mappedRootRange = CFRange(location: mappedRootLocation, length: candidate.selectedRange.length)

    guard let mappedContext = deriveInputInsertionContext(
        fullText: rootSnapshot.fullText,
        selectedRange: mappedRootRange
    ) else {
        return nil
    }

    guard browserContextsMatch(candidate.context, mappedContext) else {
        return nil
    }

    let hasLocalLeftEvidence =
        candidate.context.leftCharacter != nil || candidate.context.leftNonWhitespaceCharacter != nil
    let hasLocalRightEvidence =
        candidate.context.rightCharacter != nil || candidate.context.rightNonWhitespaceCharacter != nil
    let hasMappedLeftEvidence =
        mappedContext.leftCharacter != nil || mappedContext.leftNonWhitespaceCharacter != nil
    let hasMappedRightEvidence =
        mappedContext.rightCharacter != nil || mappedContext.rightNonWhitespaceCharacter != nil
    let gapContainsLineBreak = browserSelectionGapContainsLineBreak(
        rootText: rootSnapshot.fullText,
        firstLocation: mappedRootLocation,
        secondLocation: rootSnapshot.selectedRange.location
    )

    let overrideEvidence = SmartInsertHeuristics.BrowserOverrideEvidence(
        role: candidate.role,
        mappedRootLocation: mappedRootLocation,
        rootSelectionLocation: rootSnapshot.selectedRange.location,
        gapContainsLineBreak: gapContainsLineBreak,
        hasLocalLeftEvidence: hasLocalLeftEvidence,
        hasLocalRightEvidence: hasLocalRightEvidence,
        hasMappedLeftEvidence: hasMappedLeftEvidence,
        hasMappedRightEvidence: hasMappedRightEvidence,
        mappedLeftCharacter: mappedContext.leftCharacter,
        mappedLeftNonWhitespaceCharacter: mappedContext.leftNonWhitespaceCharacter,
        mappedRightNonWhitespaceCharacter: mappedContext.rightNonWhitespaceCharacter
    )
    guard SmartInsertHeuristics.shouldAllowBrowserDescendantOverride(overrideEvidence) else {
        return nil
    }

    return BrowserInsertionReconciliation(
        mappedRootRange: mappedRootRange,
        deltaFromRootSelection: abs(rootSnapshot.selectedRange.location - mappedRootLocation),
        matchedLength: matchedRootRange.length,
        method: method
    )
}

private func browserSelectionGapContainsLineBreak(
    rootText: String,
    firstLocation: Int,
    secondLocation: Int
) -> Bool {
    let lowerBound = min(firstLocation, secondLocation)
    let upperBound = max(firstLocation, secondLocation)
    guard upperBound > lowerBound else {
        return false
    }

    let nsText = rootText as NSString
    let gapRange = NSRange(location: lowerBound, length: upperBound - lowerBound)
    let gapText = nsText.substring(with: gapRange)
    return gapText.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) })
}

private func browserContextsMatch(
    _ candidateContext: InputInsertionContext,
    _ rootContext: InputInsertionContext
) -> Bool {
    if let leftCharacter = candidateContext.leftCharacter,
       rootContext.leftCharacter != leftCharacter {
        return false
    }

    if let rightCharacter = candidateContext.rightCharacter,
       rootContext.rightCharacter != rightCharacter {
        return false
    }

    if let leftNonWhitespaceCharacter = candidateContext.leftNonWhitespaceCharacter,
       rootContext.leftNonWhitespaceCharacter != leftNonWhitespaceCharacter {
        return false
    }

    if let rightNonWhitespaceCharacter = candidateContext.rightNonWhitespaceCharacter,
       rootContext.rightNonWhitespaceCharacter != rightNonWhitespaceCharacter {
        return false
    }

    return true
}

private func browserCaretAnchor(for snapshot: InputInsertionContextSnapshot) -> BrowserCaretAnchor? {
    let nsText = snapshot.fullText as NSString
    let selectionStart = Int(snapshot.selectedRange.location)
    let selectionEnd = selectionStart + Int(snapshot.selectedRange.length)
    let desiredSideLength = 24
    let maxSideLength = 40
    let minimumAnchorLength = 24

    var leftLength = min(desiredSideLength, selectionStart)
    var rightLength = min(desiredSideLength, snapshot.textLength - selectionEnd)

    if leftLength + Int(snapshot.selectedRange.length) + rightLength < minimumAnchorLength {
        var needed = minimumAnchorLength - (leftLength + Int(snapshot.selectedRange.length) + rightLength)

        let additionalRightCapacity = max(0, min(maxSideLength, snapshot.textLength - selectionEnd) - rightLength)
        let growRight = min(needed, additionalRightCapacity)
        rightLength += growRight
        needed -= growRight

        let additionalLeftCapacity = max(0, min(maxSideLength, selectionStart) - leftLength)
        let growLeft = min(needed, additionalLeftCapacity)
        leftLength += growLeft
    }

    let anchorLength = leftLength + Int(snapshot.selectedRange.length) + rightLength
    guard anchorLength >= minimumAnchorLength else {
        return nil
    }

    let anchorRange = NSRange(location: selectionStart - leftLength, length: anchorLength)
    guard anchorRange.location >= 0,
          anchorRange.location + anchorRange.length <= snapshot.textLength else {
        return nil
    }

    return BrowserCaretAnchor(
        text: nsText.substring(with: anchorRange),
        caretOffset: leftLength
    )
}

private func uniqueBrowserTextRange(of needle: String, in haystack: String) -> NSRange? {
    guard !needle.isEmpty else {
        return nil
    }

    let haystackNSString = haystack as NSString
    let firstMatch = haystackNSString.range(of: needle)
    guard firstMatch.location != NSNotFound else {
        return nil
    }

    let nextSearchLocation = firstMatch.location + 1
    if nextSearchLocation < haystackNSString.length {
        let remainingRange = NSRange(
            location: nextSearchLocation,
            length: haystackNSString.length - nextSearchLocation
        )
        let secondMatch = haystackNSString.range(of: needle, options: [], range: remainingRange)
        if secondMatch.location != NSNotFound {
            return nil
        }
    }

    return firstMatch
}

private func browserSentenceBoundaryScore(_ snapshot: InputInsertionContextSnapshot) -> Int {
    var score = 0

    let leftIsWord = snapshot.context.leftCharacter.map(isSmartInsertWordCharacter) ?? false
    let rightIsWord = snapshot.context.rightCharacter.map(isSmartInsertWordCharacter) ?? false
    let leftIsWhitespace = snapshot.context.leftCharacter?.isWhitespace == true
    let rightIsWhitespace = snapshot.context.rightCharacter?.isWhitespace == true
    let leftIsTerminalPunctuation = snapshot.context.leftNonWhitespaceCharacter.map { ".!?".contains($0) } ?? false
    let rightIsPunctuation = snapshot.context.rightCharacter.map { ".,;:!?".contains($0) } ?? false
    let rightIsClosingWrapper = snapshot.context.rightCharacter.map { ")]}>\"'”’»›".contains($0) } ?? false
    let rightIsLowercaseLetter = snapshot.context.rightCharacter.map {
        String($0).rangeOfCharacter(from: .lowercaseLetters) != nil
    } ?? false

    if leftIsWord && rightIsWord {
        score -= 180
    }
    if leftIsWhitespace || rightIsWhitespace {
        score += 40
    }
    if leftIsTerminalPunctuation {
        score += 120
    }
    if rightIsPunctuation || rightIsClosingWrapper {
        score += 240
    }
    if snapshot.context.rightCharacter == nil {
        score += 20
    }
    if leftIsWhitespace && rightIsWord {
        score -= 80
    }
    if rightIsLowercaseLetter {
        score -= 40
    }

    return score
}

private func isSentenceLikeSmartInsertText(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    guard trimmed.contains(where: { $0.isWhitespace }) else { return false }
    guard let firstLetter = trimmed.first(where: { String($0).rangeOfCharacter(from: .letters) != nil }) else {
        return false
    }
    return String(firstLetter).rangeOfCharacter(from: .uppercaseLetters) != nil
}

private func isSmartInsertWordCharacter(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
}

private func copyAXRole(from element: AXUIElement) -> String? {
    var roleRef: CFTypeRef?
    let roleError = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
    guard roleError == .success else { return nil }
    return roleRef as? String
}

private func debugCaretNeighborhoodSnippet(fullText: String, selectedRange: CFRange) -> String {
    let nsText = fullText as NSString
    let textLength = nsText.length
    let location = max(0, min(selectedRange.location, textLength))
    let length = max(0, min(selectedRange.length, textLength - location))

    let contextRadius = 80
    let snippetStart = max(0, location - contextRadius)
    let snippetEnd = min(textLength, location + length + contextRadius)
    let snippetRange = NSRange(location: snippetStart, length: snippetEnd - snippetStart)
    let snippet = nsText.substring(with: snippetRange)

    let caretOffset = location - snippetStart
    let selectionOffsetEnd = caretOffset + length
    let markedSnippet = length > 0
        ? "\(snippet.prefix(caretOffset))|<SEL>|\(snippet.dropFirst(selectionOffsetEnd))"
        : "\(snippet.prefix(caretOffset))|\(snippet.dropFirst(caretOffset))"

    let normalized = markedSnippet
        .replacingOccurrences(of: "\n", with: "⏎")
        .replacingOccurrences(of: "\t", with: "⇥")
    return summarizeForLogs(normalized, maxPreview: 220)
}

/// Gets the currently selected text from the frontmost application using accessibility APIs
/// Returns the selected text if any, or empty string if no text is selected or accessibility fails
func getSelectedText() -> String {
    // Check if we have accessibility permissions
    guard AXIsProcessTrusted() else {
        logDebug("[SelectedText] No accessibility permissions, cannot get selected text")
        return ""
    }
    
    guard let context = resolveFocusedAXContext(timeout: 0.2) else {
        if let detectedApp = globalState.lastDetectedFrontApp,
           !detectedApp.isTerminated {
            logDebug("[SelectedText] No focused element found for \(detectedApp.localizedName ?? "unknown app")")
        } else {
            logDebug("[SelectedText] No frontmost application found")
        }
        return ""
    }

    let frontApp = context.app
    let axElement = context.element
    let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
    setTargetApplicationAXTimeout(appElement, for: frontApp)

    if let selectedText = extractSelectedTextFromAXElement(axElement) {
        logDebug("[SelectedText] Found selected text from focused element.")
        return selectedText
    }

    let appBundleId = frontApp.bundleIdentifier ?? ""
    if appVocabularyBrowserBundleIds.contains(appBundleId) {
        var focusedWindow: CFTypeRef?
        let focusedWindowError = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
        if focusedWindowError == .success,
           let focusedWindow = focusedWindow,
           CFGetTypeID(focusedWindow) == AXUIElementGetTypeID() {
            let focusedWindowElement = unsafeBitCast(focusedWindow, to: AXUIElement.self)
            if let webArea = findBestWebArea(from: focusedWindowElement, maxDepth: 10, maxNodes: 2200),
               let selectedText = findSelectedTextInSubtree(from: webArea, maxDepth: 14, maxNodes: 2600) {
                logDebug("[SelectedText] Found selected text from browser web area subtree.")
                return selectedText
            }

            if let selectedText = findSelectedTextInSubtree(from: focusedWindowElement, maxDepth: 12, maxNodes: 3000) {
                logDebug("[SelectedText] Found selected text from focused browser window subtree.")
                return selectedText
            }
        }
    }

    // No reliable selection found
    logDebug("[SelectedText] No selected text found in \(frontApp.localizedName ?? "unknown app")")
    return ""
}

private func extractSelectedTextFromAXElement(_ element: AXUIElement) -> String? {
    var selectedTextValue: CFTypeRef?
    let selectedTextError = AXUIElementCopyAttributeValue(element, "AXSelectedText" as CFString, &selectedTextValue)
    if selectedTextError == .success, let selectedTextValue = selectedTextValue {
        if let selectedText = extractPlainTextFromAXValue(selectedTextValue) {
            let normalized = sanitizeContextPlaceholderValue(selectedText)
            if !normalized.isEmpty {
                return normalized
            }
        }
    }

    var selectedRangeValue: CFTypeRef?
    let selectedRangeError = AXUIElementCopyAttributeValue(element, "AXSelectedTextRange" as CFString, &selectedRangeValue)
    if selectedRangeError == .success,
       let selectedRangeValue = selectedRangeValue,
       CFGetTypeID(selectedRangeValue) == AXValueGetTypeID() {
        let selectedRangeAXValue = unsafeBitCast(selectedRangeValue, to: AXValue.self)
        if AXValueGetType(selectedRangeAXValue) == .cfRange {
            var selectedRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(selectedRangeAXValue, .cfRange, &selectedRange), selectedRange.length > 0 {
                var stringForRangeValue: CFTypeRef?
                let stringForRangeError = AXUIElementCopyParameterizedAttributeValue(
                    element,
                    "AXStringForRange" as CFString,
                    selectedRangeAXValue,
                    &stringForRangeValue
                )
                if stringForRangeError == .success,
                   let stringForRangeValue = stringForRangeValue,
                   let stringForRange = extractPlainTextFromAXValue(stringForRangeValue) {
                    let normalized = sanitizeContextPlaceholderValue(stringForRange)
                    if !normalized.isEmpty {
                        return normalized
                    }
                }

                var fullTextValue: CFTypeRef?
                let fullTextError = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &fullTextValue)
                if fullTextError == .success,
                   let fullTextValue = fullTextValue,
                   let fullText = extractPlainTextFromAXValue(fullTextValue) {
                    let utf16 = fullText.utf16
                    if selectedRange.location >= 0,
                       selectedRange.length >= 0,
                       Int(selectedRange.location) <= utf16.count,
                       Int(selectedRange.location + selectedRange.length) <= utf16.count {
                        let start = utf16.index(utf16.startIndex, offsetBy: Int(selectedRange.location))
                        let end = utf16.index(start, offsetBy: Int(selectedRange.length))
                        if let s = String.Index(start, within: fullText), let e = String.Index(end, within: fullText) {
                            let selected = sanitizeContextPlaceholderValue(String(fullText[s..<e]))
                            if !selected.isEmpty {
                                return selected
                            }
                        }
                    }
                }
            }
        }
    }

    var selectedTextMarkerRangeValue: CFTypeRef?
    let selectedTextMarkerRangeError = AXUIElementCopyAttributeValue(
        element,
        "AXSelectedTextMarkerRange" as CFString,
        &selectedTextMarkerRangeValue
    )
    if selectedTextMarkerRangeError == .success, let selectedTextMarkerRangeValue = selectedTextMarkerRangeValue {
        var markerStringValue: CFTypeRef?
        let markerStringError = AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXStringForTextMarkerRange" as CFString,
            selectedTextMarkerRangeValue,
            &markerStringValue
        )
        if markerStringError == .success,
           let markerStringValue = markerStringValue,
           let markerString = extractPlainTextFromAXValue(markerStringValue) {
            let normalized = sanitizeContextPlaceholderValue(markerString)
            if !normalized.isEmpty {
                return normalized
            }
        }
    }

    return nil
}

private func extractPlainTextFromAXValue(_ value: CFTypeRef) -> String? {
    if let text = value as? String {
        return text
    }

    if let attributedText = value as? NSAttributedString {
        return attributedText.string
    }

    return nil
}

private func findSelectedTextInSubtree(from root: AXUIElement, maxDepth: Int, maxNodes: Int) -> String? {
    var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
    var visited = 0
    var seen = Set<CFHashCode>()

    while !queue.isEmpty && visited < maxNodes {
        let current = queue.removeFirst()
        visited += 1

        let currentHash = CFHash(current.element)
        if !seen.insert(currentHash).inserted {
            continue
        }

        if let selected = extractSelectedTextFromAXElement(current.element) {
            return selected
        }

        guard current.depth < maxDepth else { continue }
        for child in getAXTraversalChildren(of: current.element) {
            queue.append((child, current.depth + 1))
        }
    }

    return nil
}

/// Gets structured app context information from a target app (or frontmost app when target is unavailable).
/// Returns formatted context with app name, window title, names, URL, and input field content
func getAppContext(targetPid: Int32? = nil, fallbackAppName: String? = nil) -> String {
    // Check if we have accessibility permissions
    guard AXIsProcessTrusted() else {
        logDebug("[AppContext] No accessibility permissions, cannot get app context")
        return ""
    }
    
    // Use frozen app when available, otherwise current frontmost app.
    guard let targetApp = resolveTargetApp(targetPid: targetPid) else {
        logDebug("[AppContext] No target application found")
        return ""
    }
    
    // Start building the context
    var contextParts: [String] = []
    
    // Active App (always included)
    let appName = (targetApp.localizedName ?? fallbackAppName ?? "Unknown").trimmingCharacters(in: .whitespacesAndNewlines)
    contextParts.append("ACTIVE APP:\n\(appName)")
    
    // Create accessibility element for the application
    let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
    // Active Window (always included)
    var windowTitle = "Unknown"
    var focusedWindow: CFTypeRef?
    let focusedWindowError = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
    
    if focusedWindowError == .success, let focusedWindow = focusedWindow {
        let windowElement = focusedWindow as! AXUIElement
        var windowTitleValue: CFTypeRef?
        let titleError = AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &windowTitleValue)
        
        if titleError == .success, let titleValue = windowTitleValue, let title = titleValue as? String, !title.isEmpty {
            windowTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    contextParts.append("ACTIVE WINDOW:\n\(windowTitle)")
    
    // Names and usernames removed for performance optimization
    
    // Active URL (optional - only for browsers)
    if let url = getBrowserURL(appElement: appElement, frontApp: targetApp) {
        contextParts.append("ACTIVE URL:\n\(url)")
    }
    
    let inputContent = getInputFieldContent(appElement: appElement)

    // Active Element Info (optional - description/label of focused element)
    if let elementDescription = getFocusedElementDescription(appElement: appElement) {
        contextParts.append("ACTIVE ELEMENT INFO:\n\(elementDescription)")
    }

    // Active Element Content (optional - only if in input field)
    // Keep this section last because it is typically the largest payload.
    if let inputContent = inputContent {
        contextParts.append("ACTIVE ELEMENT CONTENT:\n\(inputContent)")
    }

    let result = contextParts.joined(separator: "\n\n")
    logDebug("[AppContext] Generated app context with \(contextParts.count) sections")
    return result
}

private func resolveTargetApp(targetPid: Int32?) -> NSRunningApplication? {
    if let targetPid {
        if let app = NSRunningApplication(processIdentifier: targetPid), !app.isTerminated {
            return app
        }
    }
    return resolveFrontAppIdentity()
}

/// Gets active URL for the target app (or current frontmost app when pid is nil).
/// Returns nil when accessibility isn't available, app can't be resolved, or URL cannot be extracted.
func getActiveURL(targetPid: Int32? = nil, fallbackBundleId: String? = nil) -> String? {
    let startedAt = CFAbsoluteTimeGetCurrent()

    func finish(_ url: String?, bundleId: String?) -> String? {
        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0).rounded())
        let bundleDescription = bundleId ?? fallbackBundleId ?? "unknown"
        logDebug(
            "[ActiveURL] Lookup bundle=\(bundleDescription) hit=\(url != nil) elapsedMs=\(elapsedMs)"
        )
        return url
    }

    guard AXIsProcessTrusted() else {
        logDebug("[AppContext] No accessibility permissions, cannot get active URL")
        return finish(nil, bundleId: nil)
    }

    guard let targetApp = resolveTargetApp(targetPid: targetPid) else {
        logDebug("[AppContext] No target application found for active URL lookup")
        return finish(nil, bundleId: nil)
    }

    let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
    return finish(
        getBrowserURL(appElement: appElement, frontApp: targetApp, fallbackBundleId: fallbackBundleId),
        bundleId: targetApp.bundleIdentifier
    )
}

private let arcBrowserBundleId = "company.thebrowser.Browser"
private let genericBrowserURLCandidateRoles: Set<String> = [
    "AXWebArea",
    "AXTextField",
    "AXComboBox",
    "AXSearchField"
]
private let genericBrowserURLAttributes: [String] = [
    "AXURL",
    "AXDocument",
    kAXValueAttribute as String,
    "AXPlaceholderValue"
]

private enum BrowserURLSourceKind: String {
    case genericShallow
    case genericDeep
    case arcCommandBarFallback
}

private struct BrowserURLSource {
    let kind: BrowserURLSourceKind
    let attribute: String
    let element: AXUIElement
    let role: String
    let depth: Int
    let discoveryIndex: Int
}

private struct BrowserURLCandidate {
    let url: String
    let specificity: BrowserURLSpecificity
    let source: BrowserURLSource
}

private struct BrowserURLCacheEntry {
    let identity: BrowserURLCacheIdentity
    let source: BrowserURLSource
    let normalizedURL: String
    let specificity: BrowserURLSpecificity
    let timestamp: Date
}

private struct BrowserURLScanResult {
    let candidate: BrowserURLCandidate?
    let nodesVisited: Int
}

private struct BrowserURLResolutionResult {
    let candidate: BrowserURLCandidate?
    let cacheHit: Bool
    let stage: String
    let fallbackUsed: Bool
    let nodesVisited: Int
}

/// Gets the current URL from browser applications
private func getBrowserURL(appElement: AXUIElement, frontApp: NSRunningApplication, fallbackBundleId: String? = nil) -> String? {
    let bundleId = frontApp.bundleIdentifier ?? fallbackBundleId ?? "unknown"
    logDebug("[AppContext] Current app bundle ID: \(bundleId)")
    guard supportedBrowserBundleIds.contains(bundleId) else {
        logDebug("[AppContext] App with bundle ID '\(bundleId)' is not a recognized browser")
        return nil
    }
    logDebug("[AppContext] Recognized browser: \(bundleId)")
    
    // Try to get URL from address bar using accessibility
    var focusedWindow: CFTypeRef?
    let windowError = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
    
    guard windowError == .success, let focusedWindow = focusedWindow else {
        logDebug("[AppContext] Failed to get focused window for URL extraction")
        return nil
    }
    
    let windowElement = focusedWindow as! AXUIElement
    let resolution = resolveBrowserURL(
        windowElement: windowElement,
        bundleId: bundleId,
        appPid: frontApp.processIdentifier,
        windowHash: CFHash(windowElement)
    )
    logBrowserURLResolution(bundleId: bundleId, resolution: resolution)

    if let browserURL = resolution.candidate?.url {
        logDebug("[AppContext] Found browser URL via accessibility: \(redactForLogs(browserURL))")
        return browserURL
    }

    logDebug("[AppContext] No URL found in browser window")
    return nil
}

private func resolveBrowserURL(
    windowElement: AXUIElement,
    bundleId: String,
    appPid: pid_t,
    windowHash: CFHashCode
) -> BrowserURLResolutionResult {
    let cacheIdentity = BrowserURLCacheIdentity(appPid: Int32(appPid), windowHash: Int(windowHash))
    if let cachedEntry = currentBrowserURLCacheEntry(identity: cacheIdentity),
       let replayedCandidate = replayBrowserURLCacheEntry(cachedEntry) {
        return BrowserURLResolutionResult(
            candidate: replayedCandidate,
            cacheHit: true,
            stage: "cache",
            fallbackUsed: cachedEntry.source.kind == .arcCommandBarFallback,
            nodesVisited: 0
        )
    }

    var totalNodesVisited = 0
    let shallowScan = scanBrowserURLCandidates(
        from: windowElement,
        maxDepth: 4,
        maxNodes: 160,
        sourceKind: .genericShallow
    )
    totalNodesVisited += shallowScan.nodesVisited

    var bestCandidate = shallowScan.candidate
    var stage = shallowScan.candidate == nil ? "none" : "genericShallow"

    if bestCandidate == nil || bestCandidate?.specificity == .originOnly {
        let deepScan = scanBrowserURLCandidates(
            from: windowElement,
            maxDepth: 10,
            maxNodes: 800,
            sourceKind: .genericDeep
        )
        totalNodesVisited += deepScan.nodesVisited

        if let deepCandidate = deepScan.candidate,
           bestCandidate == nil || shouldPreferBrowserURLCandidateDescriptor(deepCandidate, over: bestCandidate!) {
            bestCandidate = deepCandidate
            stage = "genericDeep"
        }
    }

    var fallbackUsed = false
    if bundleId == arcBrowserBundleId {
        let fallbackScan = scanArcCommandBarFallbackCandidate(
            from: windowElement,
            maxDepth: 10,
            maxNodes: 800
        )
        totalNodesVisited += fallbackScan.nodesVisited
        if let fallbackCandidate = fallbackScan.candidate {
            fallbackUsed = true
            if bestCandidate == nil || shouldPreferBrowserURLCandidateDescriptor(fallbackCandidate, over: bestCandidate!) {
                bestCandidate = fallbackCandidate
                stage = "arcCommandBarFallback"
            }
        }
    }

    if let bestCandidate {
        cacheBrowserURLCandidate(identity: cacheIdentity, candidate: bestCandidate)
    } else {
        clearBrowserURLCacheEntry(identity: cacheIdentity)
    }

    return BrowserURLResolutionResult(
        candidate: bestCandidate,
        cacheHit: false,
        stage: stage,
        fallbackUsed: fallbackUsed,
        nodesVisited: totalNodesVisited
    )
}

private func scanBrowserURLCandidates(
    from root: AXUIElement,
    maxDepth: Int,
    maxNodes: Int,
    sourceKind: BrowserURLSourceKind
) -> BrowserURLScanResult {
    var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
    var visited = 0
    var discoveryIndex = 0
    var seenHashes = Set<CFHashCode>()
    var bestCandidate: BrowserURLCandidate?

    while !queue.isEmpty && visited < maxNodes {
        let current = queue.removeFirst()
        visited += 1

        let currentHash = CFHash(current.element)
        if !seenHashes.insert(currentHash).inserted {
            continue
        }

        let role = copyAXRole(from: current.element) ?? ""
        if genericBrowserURLCandidateRoles.contains(role) {
            for attribute in genericBrowserURLAttributes {
                let source = BrowserURLSource(
                    kind: sourceKind,
                    attribute: attribute,
                    element: current.element,
                    role: role,
                    depth: current.depth,
                    discoveryIndex: discoveryIndex
                )
                discoveryIndex += 1

                guard let url = readBrowserURLFromSource(source) else {
                    continue
                }

                let candidate = BrowserURLCandidate(
                    url: url,
                    specificity: browserURLSpecificity(for: url),
                    source: source
                )
                if bestCandidate == nil || shouldPreferBrowserURLCandidateDescriptor(candidate, over: bestCandidate!) {
                    bestCandidate = candidate
                }
            }
        }

        guard current.depth < maxDepth else {
            continue
        }

        for child in getAXTraversalChildren(of: current.element) {
            queue.append((child, current.depth + 1))
        }
    }

    return BrowserURLScanResult(candidate: bestCandidate, nodesVisited: visited)
}

private func scanArcCommandBarFallbackCandidate(
    from root: AXUIElement,
    maxDepth: Int,
    maxNodes: Int
) -> BrowserURLScanResult {
    let fallbackSearch = findElementByAXIdentifier(
        "commandBarPlaceholderTextField",
        from: root,
        maxDepth: maxDepth,
        maxNodes: maxNodes
    )
    guard let commandBarElement = fallbackSearch.element else {
        return BrowserURLScanResult(candidate: nil, nodesVisited: fallbackSearch.visitedNodes)
    }

    let source = BrowserURLSource(
        kind: .arcCommandBarFallback,
        attribute: kAXValueAttribute as String,
        element: commandBarElement,
        role: copyAXRole(from: commandBarElement) ?? "AXTextField",
        depth: 0,
        discoveryIndex: 0
    )
    guard let url = readBrowserURLFromSource(source) else {
        return BrowserURLScanResult(candidate: nil, nodesVisited: fallbackSearch.visitedNodes)
    }

    let candidate = BrowserURLCandidate(
        url: url,
        specificity: browserURLSpecificity(for: url),
        source: source
    )
    return BrowserURLScanResult(candidate: candidate, nodesVisited: fallbackSearch.visitedNodes)
}

private func readBrowserURLFromSource(_ source: BrowserURLSource) -> String? {
    var valueRef: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(source.element, source.attribute as CFString, &valueRef)
    guard error == .success, let valueRef = valueRef else {
        return nil
    }

    switch source.kind {
    case .genericShallow, .genericDeep:
        return normalizeBrowserURLCandidate(valueRef)
    case .arcCommandBarFallback:
        return normalizeArcCommandBarURLCandidate(valueRef)
    }
}

private func shouldPreferBrowserURLCandidateDescriptor(
    _ candidate: BrowserURLCandidate,
    over current: BrowserURLCandidate
) -> Bool {
    shouldPreferBrowserURLCandidate(
        BrowserURLCandidateDescriptor(
            normalizedURL: candidate.url,
            attribute: candidate.source.attribute,
            role: candidate.source.role,
            depth: candidate.source.depth,
            discoveryIndex: candidate.source.discoveryIndex,
            specificity: candidate.specificity
        ),
        over: BrowserURLCandidateDescriptor(
            normalizedURL: current.url,
            attribute: current.source.attribute,
            role: current.source.role,
            depth: current.source.depth,
            discoveryIndex: current.source.discoveryIndex,
            specificity: current.specificity
        )
    )
}

private func currentBrowserURLCacheEntry(identity: BrowserURLCacheIdentity) -> BrowserURLCacheEntry? {
    browserURLCacheQueue.sync {
        guard let cacheEntry = browserURLCacheEntry else {
            return nil
        }

        let age = Date().timeIntervalSince(cacheEntry.timestamp)
        guard shouldReuseBrowserURLCacheEntry(
            entryIdentity: cacheEntry.identity,
            requestedIdentity: identity,
            age: age,
            ttl: browserURLCacheValidity
        ) else {
            return nil
        }

        return cacheEntry
    }
}

private func cacheBrowserURLCandidate(identity: BrowserURLCacheIdentity, candidate: BrowserURLCandidate) {
    browserURLCacheQueue.sync(flags: .barrier) {
        browserURLCacheEntry = BrowserURLCacheEntry(
            identity: identity,
            source: candidate.source,
            normalizedURL: candidate.url,
            specificity: candidate.specificity,
            timestamp: Date()
        )
    }
}

private func clearBrowserURLCacheEntry(identity: BrowserURLCacheIdentity) {
    browserURLCacheQueue.sync(flags: .barrier) {
        guard let cacheEntry = browserURLCacheEntry,
              cacheEntry.identity == identity else {
            return
        }
        browserURLCacheEntry = nil
    }
}

private func replayBrowserURLCacheEntry(_ cacheEntry: BrowserURLCacheEntry) -> BrowserURLCandidate? {
    let normalizedURL = readBrowserURLFromSource(cacheEntry.source)
    switch browserURLCacheReplayDisposition(normalizedURL: normalizedURL) {
    case .useValue:
        guard let normalizedURL else {
            return nil
        }
        return BrowserURLCandidate(
            url: normalizedURL,
            specificity: browserURLSpecificity(for: normalizedURL),
            source: cacheEntry.source
        )
    case .invalidate:
        clearBrowserURLCacheEntry(identity: cacheEntry.identity)
        return nil
    }
}

private func findElementByAXIdentifier(
    _ identifier: String,
    from root: AXUIElement,
    maxDepth: Int,
    maxNodes: Int
) -> (element: AXUIElement?, visitedNodes: Int) {
    var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
    var visited = 0
    var seenHashes = Set<CFHashCode>()

    while !queue.isEmpty && visited < maxNodes {
        let current = queue.removeFirst()
        visited += 1

        let currentHash = CFHash(current.element)
        if !seenHashes.insert(currentHash).inserted {
            continue
        }

        var identifierRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(current.element, "AXIdentifier" as CFString, &identifierRef) == .success,
           let currentIdentifier = identifierRef as? String,
           currentIdentifier == identifier {
            return (current.element, visited)
        }

        guard current.depth < maxDepth else { continue }
        for child in getAXTraversalChildren(of: current.element) {
            queue.append((child, current.depth + 1))
        }
    }

    return (nil, visited)
}

private func shouldLogBrowserURLDiagnostics() -> Bool {
    return verboseLogging || !redactedLogsEnabled
}

private func logBrowserURLResolution(
    bundleId: String,
    resolution: BrowserURLResolutionResult
) {
    guard shouldLogBrowserURLDiagnostics() else { return }

    let sourceDescription = resolution.candidate?.source.kind.rawValue ?? "none"
    let attributeDescription = resolution.candidate?.source.attribute ?? "none"
    let urlDescription = resolution.candidate.map { redactForLogs($0.url) } ?? "nil"
    let specificity = resolution.candidate?.specificity.logLabel ?? "none"
    logDebug(
        "[BrowserURL] bundle=\(bundleId) stage=\(resolution.stage) source=\(sourceDescription) " +
        "attribute=\(attributeDescription) cacheHit=\(resolution.cacheHit) fallbackUsed=\(resolution.fallbackUsed) " +
        "nodesVisited=\(resolution.nodesVisited) specificity=\(specificity) url=\(urlDescription)"
    )
}

/// Validates if a string is a proper URL
private func isValidURL(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    
    // Must not be empty and reasonable length
    guard !trimmed.isEmpty && trimmed.count < 2000 else { return false }
    
    // Must start with http(s):// or be a valid domain
    if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
        // Additional validation for HTTP URLs
        return URL(string: trimmed) != nil
    }
    
    // For non-HTTP URLs, check if it's a valid domain-like structure
    let domainPattern = "^[a-zA-Z0-9]([a-zA-Z0-9\\-]{0,61}[a-zA-Z0-9])?\\.[a-zA-Z]{2,}(:[0-9]+)?(/.*)?$"
    do {
        let regex = try NSRegularExpression(pattern: domainPattern, options: [])
        let range = NSRange(location: 0, length: trimmed.utf16.count)
        return regex.firstMatch(in: trimmed, options: [], range: range) != nil
    } catch {
        return false
    }
}

/// Gets the description/label information of the currently focused element (without role)
func getFocusedElementDescription(appElement: AXUIElement) -> String? {
    // Get focused element
    var focusedElement: CFTypeRef?
    let focusedError = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)
    
    guard focusedError == .success, let focusedElement = focusedElement else {
        return nil
    }
    
    let element = focusedElement as! AXUIElement
    
    // Collect description information from various accessibility attributes
    var descriptions: [String] = []
    
    // Try to get descriptive attributes in order of preference (omit role)
    let descriptiveAttributes = [
        ("AXLabel", "Label"),
        ("AXTitle", "Title"), 
        ("AXDescription", "Description"),
        ("AXHelp", "Help"),
        ("AXPlaceholderValue", "Placeholder")
    ]
    
    for (attribute, displayName) in descriptiveAttributes {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        
        if error == .success, let value = value, let text = value as? String, !text.isEmpty {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed.count > 1 { // Skip very short text that might be UI noise
                descriptions.append("\(displayName): \(trimmed)")
            }
        }
    }
    
    // If we have no meaningful descriptions, return nil to avoid clutter
    if descriptions.isEmpty {
        return nil
    }
    
    return descriptions.joined(separator: ", ")
}

/// Gets the content of the currently focused input field
func getInputFieldContent(appElement: AXUIElement) -> String? {
    // Get focused element
    var focusedElement: CFTypeRef?
    let focusedError = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)
    
    guard focusedError == .success, let focusedElement = focusedElement else {
        return nil
    }
    
    let element = focusedElement as! AXUIElement
    
    // Check if this is an input field
    var role: CFTypeRef?
    let roleError = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    
    guard roleError == .success, let role = role, let roleString = role as? String else {
        return nil
    }
    
    // Check for input field roles
    let inputRoles = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    var isInputLike = inputRoles.contains(roleString)

    if !isInputLike {
        var subrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
           let subroleString = subrole as? String {
            let inputSubroles = ["AXSearchField", "AXSecureTextField", "AXTextInput"]
            isInputLike = inputSubroles.contains(subroleString)
        }
    }

    if !isInputLike {
        var editableValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableValue) == .success,
           let isEditable = editableValue as? Bool {
            isInputLike = isEditable
        }
    }

    guard isInputLike else {
        return nil
    }
    
    // Get the value (content) of the input field
    var value: CFTypeRef?
    let valueError = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
    
    if valueError == .success, let value = value, let content = value as? String, !content.isEmpty {
        // Return content with trimmed leading/trailing whitespace but preserve internal formatting
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    return nil
}

/// Comprehensive debugging function to log all accessibility elements with their attributes
/// Specifically designed to help debug Arc browser URL detection issues
private func debugLogAllElements(_ element: AXUIElement, depth: Int, maxDepth: Int, prefix: String) {
    // Limit recursion depth for performance
    guard depth <= maxDepth else { return }
    if redactedLogsEnabled {
        let indent = String(repeating: "  ", count: depth)
        logInfo("\(prefix) \(indent)ELEMENT[depth=\(depth)]: [REDACTED accessibility element details]")
        return
    }
    
    let indent = String(repeating: "  ", count: depth)
    
    // Get basic element info
    var role: CFTypeRef?
    var roleDescription: CFTypeRef?
    var title: CFTypeRef?
    var value: CFTypeRef?
    var description: CFTypeRef?
    var help: CFTypeRef?
    var placeholder: CFTypeRef?
    var identifier: CFTypeRef?
    var label: CFTypeRef?
    
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    AXUIElementCopyAttributeValue(element, kAXRoleDescriptionAttribute as CFString, &roleDescription)
    AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
    AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
    AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &description)
    AXUIElementCopyAttributeValue(element, kAXHelpAttribute as CFString, &help)
    AXUIElementCopyAttributeValue(element, "AXPlaceholderValue" as CFString, &placeholder)
    AXUIElementCopyAttributeValue(element, "AXIdentifier" as CFString, &identifier)
    AXUIElementCopyAttributeValue(element, "AXLabel" as CFString, &label)
    
    let roleStr = (role as? String) ?? "nil"
    let roleDescStr = (roleDescription as? String) ?? "nil"
    let titleStr = (title as? String) ?? "nil"
    let valueStr = (value as? String) ?? "nil"
    let descStr = (description as? String) ?? "nil"
    let helpStr = (help as? String) ?? "nil"
    let placeholderStr = (placeholder as? String) ?? "nil"
    let identifierStr = (identifier as? String) ?? "nil"
    let labelStr = (label as? String) ?? "nil"
    
    // Create a comprehensive log entry for this element
    var elementInfo = "\(prefix) \(indent)ELEMENT[depth=\(depth)]:"
    elementInfo += "\n\(prefix) \(indent)  Role: \(roleStr)"
    elementInfo += "\n\(prefix) \(indent)  RoleDescription: \(roleDescStr)"
    elementInfo += "\n\(prefix) \(indent)  Title: \(titleStr)"
    elementInfo += "\n\(prefix) \(indent)  Value: \(valueStr)"
    elementInfo += "\n\(prefix) \(indent)  Description: \(descStr)"
    elementInfo += "\n\(prefix) \(indent)  Help: \(helpStr)"
    elementInfo += "\n\(prefix) \(indent)  Placeholder: \(placeholderStr)"
    elementInfo += "\n\(prefix) \(indent)  Identifier: \(identifierStr)"
    elementInfo += "\n\(prefix) \(indent)  Label: \(labelStr)"
    
    // Check if value looks like a URL
    if let valueString = value as? String, !valueString.isEmpty {
        if isValidURL(valueString) {
            elementInfo += "\n\(prefix) \(indent)  *** POTENTIAL URL FOUND *** Value: \(valueString)"
        } else if valueString.contains("http") || valueString.contains("www.") || valueString.contains(".com") {
            elementInfo += "\n\(prefix) \(indent)  *** URL-LIKE TEXT *** Value: \(valueString)"
        }
    }
    
    // Check placeholder for URLs too
    if let placeholderString = placeholder as? String, !placeholderString.isEmpty {
        if isValidURL(placeholderString) {
            elementInfo += "\n\(prefix) \(indent)  *** POTENTIAL URL IN PLACEHOLDER *** Placeholder: \(placeholderString)"
        } else if placeholderString.contains("http") || placeholderString.contains("www.") || placeholderString.contains(".com") {
            elementInfo += "\n\(prefix) \(indent)  *** URL-LIKE TEXT IN PLACEHOLDER *** Placeholder: \(placeholderString)"
        }
    }
    
    logInfo(elementInfo)
    
    // Get all available attributes for this element (additional debugging)
    var attributeNames: CFArray?
    let attributesError = AXUIElementCopyAttributeNames(element, &attributeNames)
    
    if attributesError == .success, let attributeNames = attributeNames, let attributeNamesArray = attributeNames as? [String] {
        if !attributeNamesArray.isEmpty {
            var allAttributes = "\(prefix) \(indent)  Available Attributes: \(attributeNamesArray.joined(separator: ", "))"
            
            // Check for any custom attributes that might contain URL
            for attribute in attributeNamesArray {
                if attribute.lowercased().contains("url") || attribute.lowercased().contains("address") || attribute.lowercased().contains("location") {
                    var customValue: CFTypeRef?
                    let customError = AXUIElementCopyAttributeValue(element, attribute as CFString, &customValue)
                    if customError == .success, let customValue = customValue, let customString = customValue as? String {
                        allAttributes += "\n\(prefix) \(indent)  *** CUSTOM URL ATTRIBUTE *** \(attribute): \(customString)"
                    }
                }
            }

            logInfo(allAttributes)

            let selectionDiagnostics = debugSelectionDiagnostics(
                for: element,
                role: roleStr,
                attributeNames: attributeNamesArray,
                prefix: prefix,
                indent: indent
            )
            if !selectionDiagnostics.isEmpty {
                logInfo(selectionDiagnostics)
            }
        }
    }
    
    let children = getAXTraversalChildren(of: element)
    if !children.isEmpty {
        logInfo("\(prefix) \(indent)  Traversal children count: \(children.count)")
        for (index, child) in children.enumerated() {
            if index < 200 { // Keep logs bounded but avoid hiding large browser subtrees
                debugLogAllElements(child, depth: depth + 1, maxDepth: maxDepth, prefix: prefix)
            } else {
                logInfo("\(prefix) \(indent)  ... (truncated remaining \(children.count - 200) children)")
                break
            }
        }
    }
}

/// Dumps focused window/focused element accessibility trees for frontmost app.
/// Intended for diagnostics when appContext/appVocabulary pick the wrong browser subtree.
func debugDumpFrontAppAccessibilityTree(maxDepth: Int = 8) {
    guard AXIsProcessTrusted() else {
        print("Accessibility permissions are required to dump AX tree.")
        return
    }

    guard let frontApp = resolveFrontApp(timeout: 0.2) else {
        print("No frontmost application found.")
        return
    }

    let appName = frontApp.localizedName ?? "Unknown"
    let bundleId = frontApp.bundleIdentifier ?? "unknown.bundle"
    let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)

    print("Dumping AX tree for: \(appName) (\(bundleId)), depth=\(maxDepth)")
    print("Log file: ~/Library/Logs/Macrowhisper/macrowhisper.log")

    var focusedWindow: CFTypeRef?
    let focusedWindowError = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
    if focusedWindowError == .success, let focusedWindow = focusedWindow {
        logInfo("[AXDump] Focused window tree start (\(appName))")
        debugLogAllElements(focusedWindow as! AXUIElement, depth: 0, maxDepth: maxDepth, prefix: "[AXDump][Window]")
    } else {
        logWarning("[AXDump] Failed to get focused window for \(appName), error=\(focusedWindowError.rawValue)")
    }

    var focusedElement: CFTypeRef?
    let focusedElementError = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)
    if focusedElementError == .success, let focusedElement = focusedElement {
        logInfo("[AXDump] Focused element tree start (\(appName))")
        debugLogAllElements(focusedElement as! AXUIElement, depth: 0, maxDepth: maxDepth, prefix: "[AXDump][Focused]")
    } else {
        logWarning("[AXDump] Failed to get focused element for \(appName), error=\(focusedElementError.rawValue)")
    }

    if focusedWindowError == .success, let focusedWindow = focusedWindow {
        if let webArea = findBestWebArea(from: focusedWindow as! AXUIElement, maxDepth: 10, maxNodes: 2200) {
            logInfo("[AXDump] Web area tree start (\(appName))")
            debugLogAllElements(webArea, depth: 0, maxDepth: maxDepth, prefix: "[AXDump][WebArea]")
        } else {
            logInfo("[AXDump] No AXWebArea found in focused window (\(appName))")
        }
    }

    print("AX dump complete. Share lines with prefix [AXDump] from the log file.")
}

private func debugSelectionDiagnostics(
    for element: AXUIElement,
    role: String,
    attributeNames: [String],
    prefix: String,
    indent: String
) -> String {
    let selectionAttributes = [
        "AXSelectedText",
        "AXSelectedTextRange",
        "AXSelectedTextRanges",
        "AXSelectedTextMarkerRange",
        "AXVisibleCharacterRange",
        "AXInsertionPointLineNumber",
        "AXNumberOfCharacters",
        "AXStartTextMarker",
        "AXEndTextMarker",
        "AXHighestEditableAncestor",
        "AXEditableAncestor"
    ]

    let shouldLogSelectionDiagnostics =
        role == "AXTextArea" ||
        role == "AXTextField" ||
        role == "AXSearchField" ||
        selectionAttributes.contains(where: attributeNames.contains)

    guard shouldLogSelectionDiagnostics else {
        return ""
    }

    var lines: [String] = []
    lines.append("\(prefix) \(indent)  Selection Diagnostics:")

    for attribute in selectionAttributes where attributeNames.contains(attribute) {
        lines.append("\(prefix) \(indent)    \(attribute): \(debugStringForAXAttribute(element, attribute: attribute))")
    }

    if attributeNames.contains("AXSelectedTextMarkerRange") {
        lines.append(
            "\(prefix) \(indent)    AXStringForTextMarkerRange: \(debugStringForAXParameterizedAttribute(element, attribute: "AXStringForTextMarkerRange", parameterAttribute: "AXSelectedTextMarkerRange"))"
        )
    }

    if attributeNames.contains("AXSelectedTextRange") {
        lines.append(
            "\(prefix) \(indent)    AXStringForRange(selected): \(debugStringForAXParameterizedAttribute(element, attribute: "AXStringForRange", parameterAttribute: "AXSelectedTextRange"))"
        )
    }

    if let caretNeighborhood = debugCaretNeighborhood(
        for: element,
        attributeNames: attributeNames
    ) {
        lines.append("\(prefix) \(indent)    CaretNeighborhood: \(caretNeighborhood)")
    }

    return lines.joined(separator: "\n")
}

private func debugStringForAXAttribute(_ element: AXUIElement, attribute: String) -> String {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    guard error == .success else {
        return "error=\(error.rawValue)"
    }
    guard let value else {
        return "nil"
    }

    return debugDescribeAXValue(value)
}

private func debugStringForAXParameterizedAttribute(
    _ element: AXUIElement,
    attribute: String,
    parameterAttribute: String
) -> String {
    var parameterValue: CFTypeRef?
    let parameterError = AXUIElementCopyAttributeValue(element, parameterAttribute as CFString, &parameterValue)
    guard parameterError == .success else {
        return "parameterError=\(parameterError.rawValue)"
    }
    guard let parameterValue else {
        return "parameter=nil"
    }

    var value: CFTypeRef?
    let error = AXUIElementCopyParameterizedAttributeValue(
        element,
        attribute as CFString,
        parameterValue,
        &value
    )
    guard error == .success else {
        return "error=\(error.rawValue)"
    }
    guard let value else {
        return "nil"
    }

    return debugDescribeAXValue(value)
}

private func debugDescribeAXValue(_ value: CFTypeRef) -> String {
    if let stringValue = value as? String {
        return summarizeForLogs(stringValue, maxPreview: 200)
    }

    if let attributedString = value as? NSAttributedString {
        return summarizeForLogs(attributedString.string, maxPreview: 200)
    }

    if let numberValue = value as? NSNumber {
        return numberValue.stringValue
    }

    if let boolValue = value as? Bool {
        return String(boolValue)
    }

    if CFGetTypeID(value) == AXValueGetTypeID() {
        let axValue = unsafeBitCast(value, to: AXValue.self)
        switch AXValueGetType(axValue) {
        case .cfRange:
            var range = CFRange()
            if AXValueGetValue(axValue, .cfRange, &range) {
                return "{location=\(range.location), length=\(range.length)}"
            }
            return "AXValue(cfRange decode failed)"
        case .cgPoint:
            var point = CGPoint.zero
            if AXValueGetValue(axValue, .cgPoint, &point) {
                return "{x=\(point.x), y=\(point.y)}"
            }
            return "AXValue(cgPoint decode failed)"
        case .cgRect:
            var rect = CGRect.zero
            if AXValueGetValue(axValue, .cgRect, &rect) {
                return "{x=\(rect.origin.x), y=\(rect.origin.y), w=\(rect.size.width), h=\(rect.size.height)}"
            }
            return "AXValue(cgRect decode failed)"
        case .cgSize:
            var size = CGSize.zero
            if AXValueGetValue(axValue, .cgSize, &size) {
                return "{w=\(size.width), h=\(size.height)}"
            }
            return "AXValue(cgSize decode failed)"
        default:
            return "AXValue(type=\(AXValueGetType(axValue).rawValue))"
        }
    }

    if CFGetTypeID(value) == CFArrayGetTypeID(), let arrayValue = value as? [Any] {
        let rendered = arrayValue.prefix(5).map { item -> String in
            if let itemValue = item as CFTypeRef? {
                return debugDescribeAXValue(itemValue)
            }
            return String(describing: item)
        }
        let suffix = arrayValue.count > 5 ? ", … total=\(arrayValue.count)" : ""
        return "[\(rendered.joined(separator: ", "))\(suffix)]"
    }

    if CFGetTypeID(value) == AXUIElementGetTypeID() {
        return debugDescribeAXElementSummary(unsafeBitCast(value, to: AXUIElement.self))
    }

    let typeDescription = CFCopyTypeIDDescription(CFGetTypeID(value)) as String? ?? "unknown"
    return "<\(typeDescription)>"
}

private func debugDescribeAXElementSummary(_ element: AXUIElement) -> String {
    var role: CFTypeRef?
    var title: CFTypeRef?
    var description: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
    AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &description)

    let roleText = (role as? String) ?? "unknown"
    let titleText = summarizeForLogs((title as? String) ?? "", maxPreview: 80)
    let descriptionText = summarizeForLogs((description as? String) ?? "", maxPreview: 80)
    return "{role=\(roleText), title=\(titleText), description=\(descriptionText)}"
}

private func debugCaretNeighborhood(
    for element: AXUIElement,
    attributeNames: [String]
) -> String? {
    guard attributeNames.contains("AXValue"), attributeNames.contains("AXSelectedTextRange") else {
        return nil
    }

    var valueRef: CFTypeRef?
    let valueError = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef)
    guard valueError == .success, let fullText = valueRef as? String else {
        return "valueError=\(valueError.rawValue)"
    }

    var rangeRef: CFTypeRef?
    let rangeError = AXUIElementCopyAttributeValue(element, "AXSelectedTextRange" as CFString, &rangeRef)
    guard rangeError == .success, let rangeRef else {
        return "selectedTextRangeError=\(rangeError.rawValue)"
    }

    guard CFGetTypeID(rangeRef) == AXValueGetTypeID() else {
        return "selectedTextRangeTypeMismatch"
    }

    let axRange = unsafeBitCast(rangeRef, to: AXValue.self)
    guard AXValueGetType(axRange) == .cfRange else {
        return "selectedTextRangeNotCFRange"
    }

    var selectedRange = CFRange()
    guard AXValueGetValue(axRange, .cfRange, &selectedRange) else {
        return "selectedTextRangeDecodeFailed"
    }

    let nsText = fullText as NSString
    let textLength = nsText.length
    let location = max(0, min(selectedRange.location, textLength))
    let length = max(0, min(selectedRange.length, textLength - location))

    let contextRadius = 80
    let snippetStart = max(0, location - contextRadius)
    let snippetEnd = min(textLength, location + length + contextRadius)
    let snippetRange = NSRange(location: snippetStart, length: snippetEnd - snippetStart)
    let snippet = nsText.substring(with: snippetRange)

    let caretOffset = location - snippetStart
    let selectionOffsetEnd = caretOffset + length
    let marker = length > 0
        ? "\(snippet.prefix(caretOffset))|<SEL>|\(snippet.dropFirst(selectionOffsetEnd))"
        : "\(snippet.prefix(caretOffset))|\(snippet.dropFirst(caretOffset))"

    let normalized = marker
        .replacingOccurrences(of: "\n", with: "⏎")
        .replacingOccurrences(of: "\t", with: "⇥")

    return "location=\(location) length=\(length) snippet=\(summarizeForLogs(normalized, maxPreview: 260))"
}
