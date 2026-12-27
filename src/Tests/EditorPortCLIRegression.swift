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

private final class MockEditorPortPreferences: EditorPortCLIPreferences {
    var savedPort: UInt16?
    private(set) var setCalls: [UInt16] = []
    private(set) var resetCallCount = 0

    init(savedPort: UInt16? = nil) {
        self.savedPort = savedPort
    }

    func getSavedEditorPort() -> UInt16? {
        savedPort
    }

    func setEditorPort(_ port: UInt16) -> Bool {
        setCalls.append(port)
        savedPort = port
        return true
    }

    func resetEditorPort() {
        resetCallCount += 1
        savedPort = nil
    }
}

private final class MockEditorPortDaemon: EditorPortCLIDaemon {
    var probeResult: EditorPortCLIDaemonStatus
    var statusResponse: String?
    var setResponse: String?
    var resetResponse: String?
    private(set) var calls: [String] = []

    init(
        probeResult: EditorPortCLIDaemonStatus,
        statusResponse: String? = nil,
        setResponse: String? = nil,
        resetResponse: String? = nil
    ) {
        self.probeResult = probeResult
        self.statusResponse = statusResponse
        self.setResponse = setResponse
        self.resetResponse = resetResponse
    }

    func probeDaemonStatus() -> EditorPortCLIDaemonStatus {
        calls.append("probe")
        return probeResult
    }

    func getEditorPortStatus() -> String? {
        calls.append("get")
        return statusResponse
    }

    func setEditorPort(_ port: UInt16) -> String? {
        calls.append("set:\(port)")
        return setResponse
    }

    func resetEditorPort() -> String? {
        calls.append("reset")
        return resetResponse
    }
}

private func makeHandler(
    preferences: MockEditorPortPreferences,
    daemon: MockEditorPortDaemon
) -> EditorPortCLIHandler {
    EditorPortCLIHandler(preferences: { preferences }, daemon: { daemon })
}

private func expectOutcome(
    _ actual: EditorPortCLIOutcome?,
    _ expected: EditorPortCLIOutcome,
    _ label: String
) {
    assertEqual(actual, expected, label)
}

private func assertParseThrows(
    _ arguments: [String],
    _ label: String,
    matches: (EditorPortCLICommand.ParseError) -> Bool
) {
    do {
        _ = try EditorPortCLICommand.parse(arguments: arguments)
        fputs("FAIL: \(label)\nExpected a parser error\n", stderr)
        exit(1)
    } catch let error as EditorPortCLICommand.ParseError where matches(error) {
        print("PASS: \(label)")
    } catch {
        fputs("FAIL: \(label)\nUnexpected error: \(error)\n", stderr)
        exit(1)
    }
}

private func runEditorPortCLIRegression() throws {
    var providerCalls = 0
    let unusedHandler = EditorPortCLIHandler(
        preferences: {
            providerCalls += 1
            return MockEditorPortPreferences()
        },
        daemon: {
            providerCalls += 1
            return MockEditorPortDaemon(probeResult: .stopped)
        }
    )
    assertEqual(try unusedHandler.execute(arguments: ["--help"]), nil, "non-port commands are not handled")
    for arguments in [
        ["--editor"],
        ["--editor", "url"],
        ["--editor", "status"],
        ["--editor", "disable"],
        ["--editor", "enable"],
        ["-e"],
        ["-eu"]
    ] {
        assertEqual(
            try unusedHandler.execute(arguments: arguments),
            nil,
            "port handler leaves \(arguments.joined(separator: " ")) to another command handler"
        )
    }
    for oldFlag in ["--get-editor-port", "--set-editor-port", "--reset-editor-port"] {
        assertEqual(
            try EditorPortCLICommand.parse(arguments: [oldFlag]),
            nil,
            "removed port flag \(oldFlag) is not recognized"
        )
    }
    assertEqual(
        try EditorPortCLICommand.parse(arguments: ["--editor", "port"]),
        .get,
        "--editor port gets the preferred and bound port"
    )
    assertEqual(
        try EditorPortCLICommand.parse(arguments: ["-ep"]),
        .get,
        "-ep is an alias for --editor port"
    )
    assertEqual(
        try EditorPortCLICommand.parse(arguments: ["--editor", "port", "5200"]),
        .set(5200),
        "--editor port <number> sets the preferred port"
    )
    assertEqual(
        try EditorPortCLICommand.parse(arguments: ["--editor", "port", "reset"]),
        .reset,
        "--editor port reset restores the built-in preference"
    )
    assertParseThrows(["--editor", "port", "nope"], "port parser rejects a nonnumeric value") {
        if case .invalidPort = $0 { return true }
        return false
    }
    assertParseThrows(["--editor", "port", "5200", "extra"], "port set rejects extra arguments") {
        if case .unexpectedArguments = $0 { return true }
        return false
    }
    assertParseThrows(["--editor", "port", "reset", "5200"], "port reset rejects an extra value") {
        if case .unexpectedArguments = $0 { return true }
        return false
    }
    assertParseThrows(["-ep", "5200"], "-ep does not accept a value") {
        if case .unexpectedArguments = $0 { return true }
        return false
    }
    assertEqual(providerCalls, 0, "non-port commands do not access preferences or the daemon")

    let defaultPreferences = MockEditorPortPreferences()
    let stoppedDaemon = MockEditorPortDaemon(probeResult: .stopped)
    expectOutcome(
        try makeHandler(preferences: defaultPreferences, daemon: stoppedDaemon)
            .execute(arguments: ["--editor", "port"]),
        .success(
            "Preferred editor port: 49172 (default)\n" +
            "Actual bound port: unavailable (daemon is not running)\n" +
            "Editor address: unavailable"
        ),
        "stopped daemon reports the default preference"
    )
    assertEqual(stoppedDaemon.calls, ["probe"], "stopped get does not send a daemon command")

    let shortGetDaemon = MockEditorPortDaemon(probeResult: .stopped)
    expectOutcome(
        try makeHandler(preferences: MockEditorPortPreferences(), daemon: shortGetDaemon)
            .execute(arguments: ["-ep"]),
        .success(
            "Preferred editor port: 49172 (default)\n" +
            "Actual bound port: unavailable (daemon is not running)\n" +
            "Editor address: unavailable"
        ),
        "-ep is an alias for --editor port"
    )
    assertEqual(shortGetDaemon.calls, ["probe"], "short get does not send a daemon command")

    let savedPreferences = MockEditorPortPreferences(savedPort: 52010)
    let savedGetDaemon = MockEditorPortDaemon(probeResult: .stopped)
    expectOutcome(
        try makeHandler(preferences: savedPreferences, daemon: savedGetDaemon)
            .execute(arguments: ["--editor", "port"]),
        .success(
            "Preferred editor port: 52010 (saved)\n" +
            "Actual bound port: unavailable (daemon is not running)\n" +
            "Editor address: unavailable"
        ),
        "stopped daemon reports a saved preference"
    )

    let setPreferences = MockEditorPortPreferences()
    let stoppedSetDaemon = MockEditorPortDaemon(probeResult: .stopped)
    expectOutcome(
        try makeHandler(preferences: setPreferences, daemon: stoppedSetDaemon)
            .execute(arguments: ["--editor", "port", "52011"]),
        .success(
            "Preferred editor port saved as 52011 for the next daemon start.\n" +
            "Actual bound port: unavailable (daemon is not running)\n" +
            "Editor address: unavailable"
        ),
        "stopped daemon saves the requested preference"
    )
    assertEqual(setPreferences.setCalls, [52011], "stopped set writes only to the injected preference store")
    assertEqual(stoppedSetDaemon.calls, ["probe"], "stopped set does not send a daemon command")

    let resetPreferences = MockEditorPortPreferences(savedPort: 52012)
    let stoppedResetDaemon = MockEditorPortDaemon(probeResult: .stopped)
    expectOutcome(
        try makeHandler(preferences: resetPreferences, daemon: stoppedResetDaemon)
            .execute(arguments: ["--editor", "port", "reset"]),
        .success(
            "Preferred editor port reset to the built-in default 49172 for the next daemon start.\n" +
            "Actual bound port: unavailable (daemon is not running)\n" +
            "Editor address: unavailable"
        ),
        "stopped daemon resets the saved preference"
    )
    assertEqual(resetPreferences.resetCallCount, 1, "stopped reset clears the injected preference store")
    assertEqual(stoppedResetDaemon.calls, ["probe"], "stopped reset does not send a daemon command")

    let runningGetPreferences = MockEditorPortPreferences(savedPort: 52020)
    let runningGetDaemon = MockEditorPortDaemon(
        probeResult: .running,
        statusResponse: "Preferred editor port: 52020 (saved)\nActual bound port: 52020\nEditor address: http://127.0.0.1:52020"
    )
    expectOutcome(
        try makeHandler(preferences: runningGetPreferences, daemon: runningGetDaemon)
            .execute(arguments: ["--verbose", "--editor", "port"]),
        .success(
            "Preferred editor port: 52020 (saved)\n" +
            "Actual bound port: 52020\n" +
            "Editor address: http://127.0.0.1:52020"
        ),
        "running get forwards actual listener status"
    )
    assertEqual(runningGetDaemon.calls, ["probe", "get"], "running get forwards the status command")

    let runningSetPreferences = MockEditorPortPreferences(savedPort: 52021)
    let runningSetDaemon = MockEditorPortDaemon(
        probeResult: .running,
        setResponse: "Preferred editor port saved as 52022. The preferred port is occupied, so the listener is using the available fallback port.\n" +
            "Actual bound port: 52023\n" +
            "Editor address: http://127.0.0.1:52023\n" +
            "Open tabs at the previous address may disconnect if the bound port changed; leave them open until any drafts are recovered."
    )
    let fallbackSetOutput = "Preferred editor port saved as 52022. The preferred port is occupied, so the listener is using the available fallback port.\n" +
        "Actual bound port: 52023\n" +
        "Editor address: http://127.0.0.1:52023\n" +
        "Open tabs at the previous address may disconnect if the bound port changed; leave them open until any drafts are recovered."
    expectOutcome(
        try makeHandler(preferences: runningSetPreferences, daemon: runningSetDaemon)
            .execute(arguments: ["--editor", "port", "52022"]),
        .success(fallbackSetOutput),
        "running set prints actual address and fallback guidance from the daemon"
    )
    assertEqual(runningSetDaemon.calls, ["probe", "set:52022"], "running set forwards the requested port")
    assertEqual(runningSetPreferences.savedPort, 52021, "running set leaves persistence to the daemon")
    assertEqual(runningSetPreferences.setCalls, [], "running set does not write local preferences")

    let runningResetPreferences = MockEditorPortPreferences(savedPort: 52030)
    let runningResetDaemon = MockEditorPortDaemon(
        probeResult: .running,
        resetResponse: "Preferred editor port reset to the built-in default 49172.\nActual bound port: 49172\nEditor address: http://127.0.0.1:49172"
    )
    expectOutcome(
        try makeHandler(preferences: runningResetPreferences, daemon: runningResetDaemon)
            .execute(arguments: ["--editor", "port", "reset"]),
        .success("Preferred editor port reset to the built-in default 49172.\nActual bound port: 49172\nEditor address: http://127.0.0.1:49172"),
        "running reset prints the daemon's actual address"
    )
    assertEqual(runningResetDaemon.calls, ["probe", "reset"], "running reset forwards the reset command")
    assertEqual(runningResetPreferences.resetCallCount, 0, "running reset leaves persistence to the daemon")

    let failedSetPreferences = MockEditorPortPreferences(savedPort: 52040)
    let failedSetDaemon = MockEditorPortDaemon(probeResult: .running, setResponse: "ERROR: listener could not rebind")
    expectOutcome(
        try makeHandler(preferences: failedSetPreferences, daemon: failedSetDaemon)
            .execute(arguments: ["--editor", "port", "52041"]),
        .failure("listener could not rebind"),
        "running set returns daemon errors"
    )
    assertEqual(failedSetPreferences.savedPort, 52040, "failed running set leaves preferences unchanged")
    assertEqual(failedSetDaemon.calls, ["probe", "set:52041"], "failed running set still forwards the command")

    let missingSetResponse = MockEditorPortDaemon(probeResult: .running)
    expectOutcome(
        try makeHandler(preferences: MockEditorPortPreferences(savedPort: 52042), daemon: missingSetResponse)
            .execute(arguments: ["--editor", "port", "52043"]),
        .failure("Could not apply the editor port change to the running daemon."),
        "running set reports a missing daemon response"
    )

    let unexpectedSetResponse = MockEditorPortDaemon(probeResult: .running, setResponse: "Port changed")
    expectOutcome(
        try makeHandler(preferences: MockEditorPortPreferences(savedPort: 52044), daemon: unexpectedSetResponse)
            .execute(arguments: ["--editor", "port", "52045"]),
        .failure("The daemon did not acknowledge the editor port change. It may need to be restarted."),
        "running set rejects an unexpected acknowledgment"
    )

    let missingGetResponse = MockEditorPortDaemon(probeResult: .running)
    expectOutcome(
        try makeHandler(preferences: MockEditorPortPreferences(), daemon: missingGetResponse)
            .execute(arguments: ["--editor", "port"]),
        .failure("Could not read the editor port from the running daemon."),
        "running get reports a missing daemon response"
    )

    let unexpectedGetResponse = MockEditorPortDaemon(probeResult: .running, statusResponse: "not a status")
    expectOutcome(
        try makeHandler(preferences: MockEditorPortPreferences(), daemon: unexpectedGetResponse)
            .execute(arguments: ["--editor", "port"]),
        .failure("The daemon did not return editor port status. It may need to be restarted."),
        "running get rejects an unexpected response"
    )

    let failedResetPreferences = MockEditorPortPreferences(savedPort: 52050)
    let failedResetDaemon = MockEditorPortDaemon(probeResult: .running, resetResponse: "ERROR: reset failed")
    expectOutcome(
        try makeHandler(preferences: failedResetPreferences, daemon: failedResetDaemon)
            .execute(arguments: ["--editor", "port", "reset"]),
        .failure("reset failed"),
        "running reset returns daemon errors"
    )
    assertEqual(failedResetPreferences.savedPort, 52050, "failed running reset leaves preferences unchanged")
    assertEqual(failedResetDaemon.calls, ["probe", "reset"], "failed running reset forwards the command")

    let missingResetResponse = MockEditorPortDaemon(probeResult: .running)
    expectOutcome(
        try makeHandler(preferences: MockEditorPortPreferences(), daemon: missingResetResponse)
            .execute(arguments: ["--editor", "port", "reset"]),
        .failure("Could not apply the editor port reset to the running daemon."),
        "running reset reports a missing daemon response"
    )

    let unexpectedResetResponse = MockEditorPortDaemon(probeResult: .running, resetResponse: "Port reset")
    expectOutcome(
        try makeHandler(preferences: MockEditorPortPreferences(), daemon: unexpectedResetResponse)
            .execute(arguments: ["--editor", "port", "reset"]),
        .failure("The daemon did not acknowledge the editor port reset. It may need to be restarted."),
        "running reset rejects an unexpected acknowledgment"
    )

    let ambiguousPreferences = MockEditorPortPreferences(savedPort: 52060)
    let ambiguousDaemon = MockEditorPortDaemon(probeResult: .ambiguous("The owned daemon socket is unhealthy."))
    expectOutcome(
        try makeHandler(preferences: ambiguousPreferences, daemon: ambiguousDaemon)
            .execute(arguments: ["--editor", "port", "52061"]),
        .failure("The owned daemon socket is unhealthy. The editor port preference was not changed; try again when the daemon responds."),
        "ambiguous daemon probe refuses a local preference write"
    )
    assertEqual(ambiguousPreferences.savedPort, 52060, "ambiguous probe leaves preferences unchanged")
    assertEqual(ambiguousPreferences.setCalls, [], "ambiguous probe does not call the preference setter")
    assertEqual(ambiguousDaemon.calls, ["probe"], "ambiguous probe sends no daemon command")
}

func logDebug(_ message: String) { _ = message }
func logInfo(_ message: String) { _ = message }
func logWarning(_ message: String) { _ = message }

@main
struct EditorPortCLIRegressionRunner {
    static func main() {
        do {
            try runEditorPortCLIRegression()
        } catch {
            fputs("FAIL: editor port CLI regression: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
