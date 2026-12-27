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

private func assertThrows(_ expected: EditorCommandCLIError, _ label: String, operation: () throws -> Void) {
    do {
        try operation()
        fputs("FAIL: \(label)\nExpected error: \(expected)\n", stderr)
        exit(1)
    } catch let error as EditorCommandCLIError {
        assertEqual(error, expected, label)
    } catch {
        fputs("FAIL: \(label)\nUnexpected error: \(error)\n", stderr)
        exit(1)
    }
}

private func runEditorCommandCLIRegression() throws {
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["--editor"]),
        .open,
        "--editor opens the browser editor"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["-e"]),
        .open,
        "-e remains an alias for opening the editor"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["--editor", "url"]),
        .printURL,
        "--editor url prints a fresh authenticated URL"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["-eu"]),
        .printURL,
        "-eu is the short form for a fresh authenticated URL"
    )

    for arguments in [
        ["--editor", "status"],
        ["--editor", "disable"],
        ["--editor", "enable"],
        ["--editor", "port"],
        ["--editor", "port", "5200"],
        ["--editor", "port", "reset"],
        ["-ep"]
    ] {
        assertEqual(
            try EditorCommandCLI.parse(arguments: arguments),
            nil,
            "opening parser leaves \(arguments.joined(separator: " ")) to its subcommand handler"
        )
    }

    for oldFlag in ["--get-editor-url", "--editor-url"] {
        assertEqual(
            try EditorCommandCLI.parse(arguments: [oldFlag]),
            nil,
            "removed URL flag \(oldFlag) is not recognized"
        )
    }
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["-u"]),
        nil,
        "-eu is an exact alias rather than a clustered -e -u spelling"
    )
    assertTrue(
        ["--editor", "-e", "-eu"].allSatisfy(EditorCommandCLI.recognizedFlags.contains),
        "recognized flags include the opening and URL command spellings"
    )
    assertTrue(
        ["--get-editor-url", "--editor-url"].allSatisfy { !EditorCommandCLI.recognizedFlags.contains($0) },
        "recognized flags omit the removed standalone URL flags"
    )

    assertEqual(
        try EditorCommandCLI.parse(arguments: ["--verbose", "-e"]),
        .open,
        "verbose output may accompany an editor opening command"
    )
    assertThrows(.multipleCommands, "opening and URL subcommands cannot be combined") {
        _ = try EditorCommandCLI.parse(arguments: ["--editor", "url", "--editor"])
    }
    assertThrows(.unexpectedArguments, "unknown editor subcommands are rejected by the opening parser") {
        _ = try EditorCommandCLI.parse(arguments: ["--editor", "bogus"])
    }
    assertThrows(.unexpectedArguments, "URL output rejects trailing arguments") {
        _ = try EditorCommandCLI.parse(arguments: ["--editor", "url", "extra"])
    }
    assertThrows(.unexpectedArguments, "open commands reject unrelated arguments") {
        _ = try EditorCommandCLI.parse(arguments: ["-e", "--bogus"])
    }
    assertThrows(.unexpectedArguments, "URL-only output cannot enable console diagnostics") {
        _ = try EditorCommandCLI.parse(arguments: ["-eu", "--verbose"])
    }
}

@main
struct EditorCommandCLIRegressionRunner {
    static func main() {
        do {
            try runEditorCommandCLIRegression()
        } catch {
            fputs("FAIL: editor command CLI regression: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
