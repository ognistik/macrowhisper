import Foundation

enum EditorPortCLIDaemonStatus: Equatable {
    case running
    case stopped
    case ambiguous(String)
}

protocol EditorPortCLIPreferences {
    func getSavedEditorPort() -> UInt16?
    @discardableResult func setEditorPort(_ port: UInt16) -> Bool
    func resetEditorPort()
}

protocol EditorPortCLIDaemon {
    func probeDaemonStatus() -> EditorPortCLIDaemonStatus
    func getEditorPortStatus() -> String?
    func setEditorPort(_ port: UInt16) -> String?
    func resetEditorPort() -> String?
}

enum EditorPortCLIOutcome: Equatable {
    case success(String)
    case failure(String)
}

/// Routes editor-port quick commands without starting the daemon. Providers are
/// lazy so unrelated invocations do not open preferences or probe the socket.
struct EditorPortCLIHandler {
    private let preferences: () -> EditorPortCLIPreferences
    private let daemon: () -> EditorPortCLIDaemon

    init(
        preferences: @escaping () -> EditorPortCLIPreferences,
        daemon: @escaping () -> EditorPortCLIDaemon
    ) {
        self.preferences = preferences
        self.daemon = daemon
    }

    func execute(arguments: [String]) throws -> EditorPortCLIOutcome? {
        guard let command = try EditorPortCLICommand.parse(arguments: arguments) else {
            return nil
        }

        let preferences = preferences()
        let daemon = daemon()
        let daemonIsRunning: Bool
        switch daemon.probeDaemonStatus() {
        case .running:
            daemonIsRunning = true
        case .stopped:
            daemonIsRunning = false
        case .ambiguous(let detail):
            return .failure("\(detail) The editor port preference was not changed; try again when the daemon responds.")
        }

        switch command {
        case .set(let port):
            if daemonIsRunning {
                guard let response = daemon.setEditorPort(port) else {
                    return .failure("Could not apply the editor port change to the running daemon.")
                }
                if response.hasPrefix("ERROR:") {
                    return .failure(String(response.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces))
                }
                guard response.hasPrefix("Preferred editor port saved as ") else {
                    return .failure("The daemon did not acknowledge the editor port change. It may need to be restarted.")
                }
                return .success(response)
            }

            guard preferences.setEditorPort(port) else {
                return .failure("Editor port must be a decimal integer from 1024 through 65535.")
            }
            return .success(
                "Preferred editor port saved as \(port) for the next daemon start.\n" +
                "Actual bound port: unavailable (daemon is not running)\n" +
                "Editor address: unavailable"
            )

        case .get:
            if daemonIsRunning {
                guard let response = daemon.getEditorPortStatus() else {
                    return .failure("Could not read the editor port from the running daemon.")
                }
                guard response.hasPrefix("Preferred editor port:") else {
                    return .failure("The daemon did not return editor port status. It may need to be restarted.")
                }
                return .success(response)
            }

            let saved = preferences.getSavedEditorPort()
            let preferred = saved ?? UserDefaultsManager.defaultEditorPort
            let source = saved == nil ? "default" : "saved"
            return .success(
                "Preferred editor port: \(preferred) (\(source))\n" +
                "Actual bound port: unavailable (daemon is not running)\n" +
                "Editor address: unavailable"
            )

        case .reset:
            if daemonIsRunning {
                guard let response = daemon.resetEditorPort() else {
                    return .failure("Could not apply the editor port reset to the running daemon.")
                }
                if response.hasPrefix("ERROR:") {
                    return .failure(String(response.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces))
                }
                guard response.hasPrefix("Preferred editor port reset to the built-in default ") else {
                    return .failure("The daemon did not acknowledge the editor port reset. It may need to be restarted.")
                }
                return .success(response)
            }

            preferences.resetEditorPort()
            return .success(
                "Preferred editor port reset to the built-in default \(UserDefaultsManager.defaultEditorPort) for the next daemon start.\n" +
                "Actual bound port: unavailable (daemon is not running)\n" +
                "Editor address: unavailable"
            )
        }
    }
}

extension UserDefaultsManager: EditorPortCLIPreferences {}
