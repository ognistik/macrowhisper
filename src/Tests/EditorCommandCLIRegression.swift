import Foundation

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    guard actual == expected else {
        fputs("FAIL: \(label)\nExpected: \(expected)\nActual:   \(actual)\n", stderr)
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
        "--editor opens the browser"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["-e"]),
        .open,
        "-e remains an alias for --editor"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["--get-editor-url"]),
        .printURL,
        "--get-editor-url prints the authenticated URL"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["-eu"]),
        .printURL,
        "-eu is an alias for --get-editor-url"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["--editor-url"]),
        nil,
        "the unreleased --editor-url flag is not recognized"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["-u"]),
        nil,
        "-eu is an exact alias rather than a clustered -e -u spelling"
    )
    assertEqual(
        EditorCommandCLI.recognizedFlags,
        ["--editor", "-e", "--get-editor-url", "-eu"],
        "only the current editor command flags are recognized"
    )
    assertEqual(
        try EditorCommandCLI.parse(arguments: ["--verbose", "-e"]),
        .open,
        "verbose output may accompany an editor opening command"
    )

    assertThrows(.multipleCommands, "conflicting open aliases fail") {
        _ = try EditorCommandCLI.parse(arguments: ["--editor", "-e"])
    }
    assertThrows(.multipleCommands, "open and print URL commands cannot be combined") {
        _ = try EditorCommandCLI.parse(arguments: ["--editor", "--get-editor-url"])
    }
    assertThrows(.multipleCommands, "conflicting print URL aliases fail") {
        _ = try EditorCommandCLI.parse(arguments: ["--get-editor-url", "-eu"])
    }
    assertThrows(.unexpectedArguments, "unknown arguments do not silently open the editor") {
        _ = try EditorCommandCLI.parse(arguments: ["-e", "--bogus"])
    }
    assertThrows(.unexpectedArguments, "another command cannot be silently ignored") {
        _ = try EditorCommandCLI.parse(arguments: ["--get-editor-url", "--get-config"])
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
