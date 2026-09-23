import Foundation

enum EditorCommandCLIAction: Equatable {
    case open
    case printURL
}

enum EditorCommandCLIError: LocalizedError, Equatable {
    case multipleCommands
    case unexpectedArguments

    var errorDescription: String? {
        switch self {
        case .multipleCommands:
            return "Use only one of --editor, -e, --get-editor-url, or -eu."
        case .unexpectedArguments:
            return "Editor opening commands do not accept extra arguments."
        }
    }
}

enum EditorCommandCLI {
    static let openFlags = ["--editor", "-e"]
    static let printURLFlags = ["--get-editor-url", "-eu"]
    static let recognizedFlags = openFlags + printURLFlags

    static func parse(arguments: [String]) throws -> EditorCommandCLIAction? {
        // Match the editor-port quick commands in allowing only --verbose
        // besides the selected command.
        let filtered = arguments.filter { $0 != "--verbose" }
        let actions = filtered.compactMap { argument -> EditorCommandCLIAction? in
            if openFlags.contains(argument) {
                return .open
            }
            if printURLFlags.contains(argument) {
                return .printURL
            }
            return nil
        }

        guard actions.count <= 1 else {
            throw EditorCommandCLIError.multipleCommands
        }
        guard !actions.isEmpty else { return nil }
        guard filtered.count == 1 else {
            throw EditorCommandCLIError.unexpectedArguments
        }
        // A URL-only command must not enable console diagnostics on a TTY.
        guard actions.first != .printURL || !arguments.contains("--verbose") else {
            throw EditorCommandCLIError.unexpectedArguments
        }
        return actions.first
    }
}
