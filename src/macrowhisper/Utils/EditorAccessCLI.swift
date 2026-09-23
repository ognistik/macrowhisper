import Foundation

enum EditorAccessCLICommand: Equatable {
    case disable
    case enable
    case status

    enum ParseError: LocalizedError {
        case multipleCommands
        case unexpectedArguments

        var errorDescription: String? {
            switch self {
            case .multipleCommands:
                return "Use only one of --disable-editor, --enable-editor, or --get-editor-status."
            case .unexpectedArguments:
                return "Editor access commands do not accept extra arguments."
            }
        }
    }

    static let recognizedFlags = ["--disable-editor", "--enable-editor", "--get-editor-status"]

    static func parse(arguments: [String]) throws -> EditorAccessCLICommand? {
        let filtered = arguments.filter { $0 != "--verbose" }
        let selected = filtered.compactMap { argument -> EditorAccessCLICommand? in
            switch argument {
            case "--disable-editor": return .disable
            case "--enable-editor": return .enable
            case "--get-editor-status": return .status
            default: return nil
            }
        }
        guard !selected.isEmpty else { return nil }
        guard selected.count == 1 else { throw ParseError.multipleCommands }
        guard filtered.count == 1 else { throw ParseError.unexpectedArguments }
        return selected[0]
    }
}

protocol EditorAccessCLIPreferences {
    func isEditorEnabled() -> Bool
    func setEditorEnabled(_ enabled: Bool)
}

protocol EditorAccessCLIDaemon {
    func probeDaemonStatus() -> EditorPortCLIDaemonStatus
    func getEditorAccessStatus() -> String?
    func setEditorEnabled(_ enabled: Bool) -> String?
}

enum EditorAccessCLIOutcome: Equatable {
    case success(String)
    case failure(String)
}

/// A running daemon owns the listener transition and persists the preference
/// only after success. With no daemon, change only the saved startup choice.
struct EditorAccessCLIHandler {
    private let preferences: () -> EditorAccessCLIPreferences
    private let daemon: () -> EditorAccessCLIDaemon

    init(
        preferences: @escaping () -> EditorAccessCLIPreferences,
        daemon: @escaping () -> EditorAccessCLIDaemon
    ) {
        self.preferences = preferences
        self.daemon = daemon
    }

    func execute(arguments: [String]) throws -> EditorAccessCLIOutcome? {
        guard let command = try EditorAccessCLICommand.parse(arguments: arguments) else {
            return nil
        }
        let preferences = preferences()
        let daemon = daemon()
        let running: Bool
        switch daemon.probeDaemonStatus() {
        case .running:
            running = true
        case .stopped:
            running = false
        case .ambiguous(let detail):
            return .failure("\(detail) The editor preference was not changed; try again when the daemon responds.")
        }

        if running {
            let response: String?
            switch command {
            case .status: response = daemon.getEditorAccessStatus()
            case .disable: response = daemon.setEditorEnabled(false)
            case .enable: response = daemon.setEditorEnabled(true)
            }
            guard let response else {
                return .failure("The running daemon did not respond to the editor access command.")
            }
            if response.hasPrefix("ERROR:") {
                return .failure(String(response.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces))
            }
            guard response.hasPrefix("Editor status:") else {
                return .failure("The daemon did not acknowledge the editor access command.")
            }
            return .success(response)
        }

        switch command {
        case .status:
            let state = preferences.isEditorEnabled() ? "enabled" : "disabled"
            return .success("Editor status: \(state) (saved; daemon is not running)\nEditor address: unavailable")
        case .disable:
            preferences.setEditorEnabled(false)
            return .success("Editor status: disabled (saved for next daemon start)\nEditor address: unavailable")
        case .enable:
            preferences.setEditorEnabled(true)
            return .success("Editor status: enabled (saved for next daemon start)\nEditor address: unavailable")
        }
    }
}

extension UserDefaultsManager: EditorAccessCLIPreferences {}
