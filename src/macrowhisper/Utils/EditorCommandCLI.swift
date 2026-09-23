import Foundation

enum EditorCommandCLIAction: Equatable {
    case open
    case printURL
}

enum EditorCommandCLIError: LocalizedError, Equatable {
    case multipleCommands

    var errorDescription: String? {
        switch self {
        case .multipleCommands:
            return "Use only one of --editor, -e, --get-editor-url, or -eu."
        }
    }
}

enum EditorCommandCLI {
    static let openFlags = ["--editor", "-e"]
    static let printURLFlags = ["--get-editor-url", "-eu"]
    static let recognizedFlags = openFlags + printURLFlags

    static func parse(arguments: [String]) throws -> EditorCommandCLIAction? {
        let actions = arguments.compactMap { argument -> EditorCommandCLIAction? in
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
        return actions.first
    }
}
