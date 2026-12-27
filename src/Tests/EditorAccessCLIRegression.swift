import Foundation

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    guard actual == expected else {
        fputs("FAIL: \(label)\nExpected: \(expected)\nActual:   \(actual)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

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

private final class MockEditorAccessPreferences: EditorAccessCLIPreferences {
    private(set) var enabled: Bool
    private(set) var writes: [Bool] = []

    init(enabled: Bool = true) {
        self.enabled = enabled
    }

    func isEditorEnabled() -> Bool {
        enabled
    }

    func setEditorEnabled(_ enabled: Bool) {
        writes.append(enabled)
        self.enabled = enabled
    }
}

private final class MockEditorAccessDaemon: EditorAccessCLIDaemon {
    var probeResult: EditorPortCLIDaemonStatus
    var statusResponse: String?
    var updateResponse: String?
    private(set) var calls: [String] = []

    init(
        probeResult: EditorPortCLIDaemonStatus,
        statusResponse: String? = nil,
        updateResponse: String? = nil
    ) {
        self.probeResult = probeResult
        self.statusResponse = statusResponse
        self.updateResponse = updateResponse
    }

    func probeDaemonStatus() -> EditorPortCLIDaemonStatus {
        calls.append("probe")
        return probeResult
    }

    func getEditorAccessStatus() -> String? {
        calls.append("status")
        return statusResponse
    }

    func setEditorEnabled(_ enabled: Bool) -> String? {
        calls.append(enabled ? "enable" : "disable")
        return updateResponse
    }
}

private func makeHandler(
    preferences: MockEditorAccessPreferences,
    daemon: MockEditorAccessDaemon
) -> EditorAccessCLIHandler {
    EditorAccessCLIHandler(preferences: { preferences }, daemon: { daemon })
}

private func runEditorAccessCLIRegression() throws {
    assertEqual(
        try EditorAccessCLICommand.parse(arguments: ["--editor", "disable"]),
        .disable,
        "--editor disable parses"
    )
    assertEqual(
        try EditorAccessCLICommand.parse(arguments: ["--verbose", "--editor", "enable"]),
        .enable,
        "--editor enable accepts verbose logging"
    )
    assertEqual(
        try EditorAccessCLICommand.parse(arguments: ["--editor", "status"]),
        .status,
        "--editor status parses"
    )
    assertEqual(
        try EditorAccessCLICommand.parse(arguments: ["--help"]),
        nil,
        "unrelated commands are not handled"
    )
    for arguments in [
        ["--editor"],
        ["--editor", "url"],
        ["--editor", "port"],
        ["--editor", "port", "5200"],
        ["--editor", "port", "reset"],
        ["-e"],
        ["-eu"],
        ["-ep"]
    ] {
        assertEqual(
            try EditorAccessCLICommand.parse(arguments: arguments),
            nil,
            "access parser leaves \(arguments.joined(separator: " ")) to another command handler"
        )
    }
    do {
        _ = try EditorAccessCLICommand.parse(arguments: ["--editor", "status", "extra"])
        fail("status rejects extra arguments")
    } catch EditorAccessCLICommand.ParseError.unexpectedArguments {
        print("PASS: status rejects extra arguments")
    }
    do {
        _ = try EditorAccessCLICommand.parse(arguments: ["--editor", "status", "--editor", "disable"])
        fail("conflicting access subcommands are rejected")
    } catch EditorAccessCLICommand.ParseError.unexpectedArguments {
        print("PASS: conflicting access subcommands are rejected")
    }
    for oldFlag in ["--disable-editor", "--enable-editor", "--get-editor-status"] {
        assertEqual(
            try EditorAccessCLICommand.parse(arguments: [oldFlag]),
            nil,
            "removed access flag \(oldFlag) is not recognized"
        )
    }

    var providerCalls = 0
    let unusedHandler = EditorAccessCLIHandler(
        preferences: {
            providerCalls += 1
            return MockEditorAccessPreferences()
        },
        daemon: {
            providerCalls += 1
            return MockEditorAccessDaemon(probeResult: .stopped)
        }
    )
    assertEqual(try unusedHandler.execute(arguments: ["--help"]), nil, "non-editor commands are not routed")
    for arguments in [
        ["--editor"],
        ["--editor", "url"],
        ["--editor", "port"],
        ["--editor", "port", "5200"],
        ["--editor", "port", "reset"],
        ["-e"],
        ["-eu"],
        ["-ep"]
    ] {
        assertEqual(
            try unusedHandler.execute(arguments: arguments),
            nil,
            "access handler leaves \(arguments.joined(separator: " ")) to another command handler"
        )
    }
    assertEqual(providerCalls, 0, "unrelated commands do not access preferences or daemon")

    let stoppedPreferences = MockEditorAccessPreferences()
    let stoppedDaemon = MockEditorAccessDaemon(probeResult: .stopped)
    assertEqual(
        try makeHandler(preferences: stoppedPreferences, daemon: stoppedDaemon)
            .execute(arguments: ["--editor", "disable"]),
        .success("Editor status: disabled (saved for next daemon start)\nEditor address: unavailable"),
        "stopped daemon saves disabled state"
    )
    assertEqual(stoppedPreferences.enabled, false, "stopped disable writes the saved preference")
    assertEqual(stoppedPreferences.writes, [false], "stopped disable writes once")
    assertEqual(stoppedDaemon.calls, ["probe"], "stopped disable does not send a socket command")
    assertEqual(
        try makeHandler(preferences: stoppedPreferences, daemon: stoppedDaemon)
            .execute(arguments: ["--editor", "status"]),
        .success("Editor status: disabled (saved; daemon is not running)\nEditor address: unavailable"),
        "stopped status reports saved disabled state"
    )
    assertEqual(stoppedDaemon.calls, ["probe", "probe"], "stopped status reads preferences locally")
    assertEqual(
        try makeHandler(preferences: stoppedPreferences, daemon: stoppedDaemon)
            .execute(arguments: ["--editor", "enable"]),
        .success("Editor status: enabled (saved for next daemon start)\nEditor address: unavailable"),
        "stopped daemon saves enabled state"
    )
    assertEqual(stoppedPreferences.enabled, true, "stopped enable writes the saved preference")
    assertEqual(stoppedPreferences.writes, [false, true], "stopped enable writes once")

    let runningPreferences = MockEditorAccessPreferences(enabled: false)
    let statusDaemon = MockEditorAccessDaemon(
        probeResult: .running,
        statusResponse: "Editor status: enabled\nEditor address: http://127.0.0.1:49172"
    )
    assertEqual(
        try makeHandler(preferences: runningPreferences, daemon: statusDaemon)
            .execute(arguments: ["--editor", "status"]),
        .success("Editor status: enabled\nEditor address: http://127.0.0.1:49172"),
        "running status uses the daemon's actual state"
    )
    assertEqual(statusDaemon.calls, ["probe", "status"], "running status is fetched over the socket")

    let runningDisablePreferences = MockEditorAccessPreferences(enabled: true)
    let runningDisableDaemon = MockEditorAccessDaemon(
        probeResult: .running,
        updateResponse: "Editor status: disabled\nEditor address: unavailable"
    )
    assertEqual(
        try makeHandler(preferences: runningDisablePreferences, daemon: runningDisableDaemon)
            .execute(arguments: ["--editor", "disable"]),
        .success("Editor status: disabled\nEditor address: unavailable"),
        "running disable returns the daemon acknowledgment"
    )
    assertEqual(runningDisableDaemon.calls, ["probe", "disable"], "running disable is sent to the daemon")
    assertEqual(runningDisablePreferences.enabled, true, "running daemon owns preference persistence")
    assertEqual(runningDisablePreferences.writes, [], "running disable does not write a competing local preference")

    let runningEnablePreferences = MockEditorAccessPreferences(enabled: false)
    let runningEnableDaemon = MockEditorAccessDaemon(
        probeResult: .running,
        updateResponse: "Editor status: enabled\nEditor address: http://127.0.0.1:49172"
    )
    assertEqual(
        try makeHandler(preferences: runningEnablePreferences, daemon: runningEnableDaemon)
            .execute(arguments: ["--editor", "enable"]),
        .success("Editor status: enabled\nEditor address: http://127.0.0.1:49172"),
        "running enable returns the daemon acknowledgment"
    )
    assertEqual(runningEnableDaemon.calls, ["probe", "enable"], "running enable is sent to the daemon")
    assertEqual(runningEnablePreferences.enabled, false, "running daemon owns preference persistence")
    assertEqual(runningEnablePreferences.writes, [], "running enable does not write a competing local preference")

    let failedEnablePreferences = MockEditorAccessPreferences(enabled: false)
    let failedEnableDaemon = MockEditorAccessDaemon(
        probeResult: .running,
        updateResponse: "ERROR: could not bind editor listener"
    )
    assertEqual(
        try makeHandler(preferences: failedEnablePreferences, daemon: failedEnableDaemon)
            .execute(arguments: ["--editor", "enable"]),
        .failure("could not bind editor listener"),
        "failed running enable reports the bind error"
    )
    assertEqual(failedEnablePreferences.enabled, false, "failed running enable leaves editor disabled")
    assertEqual(failedEnablePreferences.writes, [], "failed running enable does not persist enabled state")

    let failedDisablePreferences = MockEditorAccessPreferences(enabled: true)
    let failedDisableDaemon = MockEditorAccessDaemon(
        probeResult: .running,
        updateResponse: "ERROR: accepted editor requests did not finish before the disable deadline"
    )
    assertEqual(
        try makeHandler(preferences: failedDisablePreferences, daemon: failedDisableDaemon)
            .execute(arguments: ["--editor", "disable"]),
        .failure("accepted editor requests did not finish before the disable deadline"),
        "failed running disable reports the drain error"
    )
    assertEqual(failedDisablePreferences.enabled, true, "failed running disable leaves editor enabled")
    assertEqual(failedDisablePreferences.writes, [], "failed running disable does not persist disabled state")

    let ambiguousPreferences = MockEditorAccessPreferences(enabled: true)
    let ambiguousDaemon = MockEditorAccessDaemon(probeResult: .ambiguous("daemon status is ambiguous."))
    guard case .failure(let ambiguousMessage)? = try makeHandler(
        preferences: ambiguousPreferences,
        daemon: ambiguousDaemon
    ).execute(arguments: ["--editor", "disable"]) else {
        fail("ambiguous daemon state must fail without changing the preference")
    }
    assertTrue(ambiguousMessage.contains("preference was not changed"), "ambiguous probe explains no preference change")
    assertEqual(ambiguousPreferences.enabled, true, "ambiguous probe leaves the saved state unchanged")
    assertEqual(ambiguousPreferences.writes, [], "ambiguous probe performs no preference write")
}

@main
struct EditorAccessCLIRegressionRunner {
    static func main() {
        do {
            try runEditorAccessCLIRegression()
        } catch {
            fputs("FAIL: editor access CLI regression: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

func logDebug(_ message: String) { _ = message }
func logInfo(_ message: String) { _ = message }
func logWarning(_ message: String) { _ = message }
