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
            return "Use one editor command at a time."
        case .unexpectedArguments:
            return "Unknown editor command or extra arguments. Run --help to see editor commands."
        }
    }
}

enum EditorCommandCLI {
    static let openFlags = ["--editor", "-e"]
    static let printURLFlags = ["-eu"]
    static let recognizedFlags = openFlags + printURLFlags

    static func parse(arguments: [String]) throws -> EditorCommandCLIAction? {
        let filtered = arguments.filter { $0 != "--verbose" }
        guard let first = filtered.first else { return nil }
        let editorFlags = filtered.filter { recognizedFlags.contains($0) }
        guard editorFlags.count <= 1 else {
            throw EditorCommandCLIError.multipleCommands
        }
        switch first {
        case "-e":
            guard filtered.count == 1 else { throw EditorCommandCLIError.unexpectedArguments }
            return .open
        case "-eu":
            guard filtered.count == 1, !arguments.contains("--verbose") else {
                throw EditorCommandCLIError.unexpectedArguments
            }
            return .printURL
        case "--editor":
            if filtered.count == 1 { return .open }
            switch filtered[1] {
            case "url":
                guard filtered.count == 2, !arguments.contains("--verbose") else {
                    throw EditorCommandCLIError.unexpectedArguments
                }
                return .printURL
            case "disable", "enable", "status", "port":
                // The access and port handlers own these subcommands.
                return nil
            default:
                throw EditorCommandCLIError.unexpectedArguments
            }
        default:
            return nil
        }
    }
}
