import Foundation
import Darwin

/// Manages macOS launchd service operations for macrowhisper
class ServiceManager {
    private let serviceName = "com.aft.macrowhisper"
    private let serviceFileName = "com.aft.macrowhisper.plist"
    private var launchAgentsPath: String {
        return ("~/Library/LaunchAgents" as NSString).expandingTildeInPath
    }
    private var servicePlistPath: String {
        return "\(launchAgentsPath)/\(serviceFileName)"
    }
    
    init() {
        // No logger parameter needed - uses global logging functions
    }
    
    /// Check if the service is installed (plist file exists)
    func isServiceInstalled() -> Bool {
        return FileManager.default.fileExists(atPath: servicePlistPath)
    }
    
    /// Check if the service is currently running
    func isServiceRunning() -> Bool {
        let task = Process()
        task.launchPath = "/bin/launchctl"
        task.arguments = ["list", serviceName]
        
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            logError("Failed to check service status: \(error)")
            return false
        }
    }
    
    // Resolve the running image, including when invoked through a Homebrew link
    // or by a relative path that shares a name with a different binary on PATH.
    private var sourceURL: URL {
        (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .standardizedFileURL
    }

    private var logDirectory: String {
        ("~/Library/Logs/Macrowhisper" as NSString).expandingTildeInPath
    }

    private var serviceDefinition: [String: Any] {
        let executable = ServiceRuntime.executableURL
        var arguments = [executable.path]
        if let configPath = ConfigurationManager.getSavedConfigPath() {
            arguments += ["--config", configPath]
        }
        return [
            "Label": serviceName,
            "ProgramArguments": arguments,
            "EnvironmentVariables": ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "StandardOutPath": logDirectory + "/service.log",
            "StandardErrorPath": logDirectory + "/service.log",
            "WorkingDirectory": executable.deletingLastPathComponent().path
        ]
    }

    private var installedDefinition: NSDictionary? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: servicePlistPath)) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary
    }

    private typealias ResultMessage = (success: Bool, message: String)

    // Serialize CLI operations across processes, including the launchctl steps.
    private func withServiceLock(_ operation: () throws -> ResultMessage) -> ResultMessage {
        do {
            let directory = ServiceRuntime.runtimeDirectory.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else {
                return (false, "Cannot open service directory: \(String(cString: strerror(errno)))")
            }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                return (false, "Cannot lock service directory: \(String(cString: strerror(errno)))")
            }
            return try operation()
        } catch {
            return (false, "Service operation failed: \(error.localizedDescription)")
        }
    }

    func installService() -> (success: Bool, message: String) {
        withServiceLock { try prepareService(restart: false) }
    }

    private func prepareService(restart: Bool) throws -> ResultMessage {
        for path in [launchAgentsPath, logDirectory] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        let definition = serviceDefinition
        let updatePlist = installedDefinition?.isEqual(to: definition) != true
        let data = try PropertyListSerialization.data(fromPropertyList: definition, format: .xml, options: 0)
        let runtime = try ServiceRuntime.synchronize(from: sourceURL)
        if updatePlist {
            try data.write(to: URL(fileURLWithPath: servicePlistPath), options: .atomic)
        }
        if (restart || updatePlist || runtime.changed) && isServiceRunning() {
            let stopped = stopLoadedService()
            guard stopped.success else { return stopped }
            Thread.sleep(forTimeInterval: 1)
        }
        return (true, "Service installed at \(runtime.url.path)")
    }

    private func launchService(restart: Bool, stopForeground: Bool) throws -> ResultMessage {
        let prepared = try prepareService(restart: restart)
        guard prepared.success else { return prepared }
        if isServiceRunning() {
            return (true, "Service is already running")
        }
        if stopForeground, let response = socketCommunication.sendCommand(.quit) {
            logInfo("Stopped existing daemon instance: \(response)")
            Thread.sleep(forTimeInterval: 1)
        }
        let action = restart ? "restart" : "start"
        ServiceLifecycleDiagnostics.shared.recordLaunchIntent(
            "service \(action) requested via CLI or socket command"
        )

        // Bootstrap the service
        let task = Process()
        task.launchPath = "/bin/launchctl"
        task.arguments = ["bootstrap", "gui/\(getuid())", servicePlistPath]
        
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        
        do {
            try task.run()
            task.waitUntilExit()
            
            if task.terminationStatus == 0 {
                logInfo("Service started successfully")
                return (true, "Service started successfully")
            } else {
                ServiceLifecycleDiagnostics.shared.clearPendingLaunchIntent()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? "Unknown error"
                let message = "Failed to start service: \(output)"
                logError(message)
                return (false, message)
            }
        } catch {
            ServiceLifecycleDiagnostics.shared.clearPendingLaunchIntent()
            let message = "Failed to execute launchctl bootstrap: \(error)"
            logError(message)
            return (false, message)
        }
    }

    /// Start the service
    func startService(stopForeground: Bool = false) -> (success: Bool, message: String) {
        withServiceLock { try launchService(restart: false, stopForeground: stopForeground) }
    }

    /// Stop the service
    func stopService() -> (success: Bool, message: String) {
        withServiceLock { stopLoadedService() }
    }

    private func stopLoadedService() -> ResultMessage {
        if !isServiceRunning() {
            return (true, "Service is not running")
        }
        
        // Bootout the service
        let task = Process()
        task.launchPath = "/bin/launchctl"
        task.arguments = ["bootout", "gui/\(getuid())/\(serviceName)"]
        
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        
        do {
            try task.run()
            task.waitUntilExit()
            
            if task.terminationStatus == 0 {
                logInfo("Service stopped successfully")
                return (true, "Service stopped successfully")
            } else {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? "Unknown error"
                let message = "Failed to stop service: \(output)"
                logError(message)
                return (false, message)
            }
        } catch {
            let message = "Failed to execute launchctl bootout: \(error)"
            logError(message)
            return (false, message)
        }
    }
    
    func restartService() -> (success: Bool, message: String) {
        withServiceLock { try launchService(restart: true, stopForeground: false) }
    }

    func uninstallService() -> (success: Bool, message: String) {
        withServiceLock {
            let stopped = stopLoadedService()
            guard stopped.success else { return stopped }
            if isServiceInstalled() {
                try FileManager.default.removeItem(atPath: servicePlistPath)
            }
            try ServiceRuntime.remove()
            return (true, "Service uninstalled successfully")
        }
    }

    func getServiceStatus(queryDaemon: Bool = false) -> String {
        let installed = isServiceInstalled()
        let running = isServiceRunning()
        var status = "Service Status:\n"
        status += "  Installed: \(installed ? "Yes" : "No")\n"
        status += "  Running: \(running ? "Yes" : "No")\n"
        status += "  Binary Path: \(sourceURL.path)\n"
        status += "  CLI version: \(APP_VERSION)\n"
        if running {
            // A socket handler cannot query itself.
            let version = queryDaemon ? socketCommunication.sendCommand(.version) : "macrowhisper version \(APP_VERSION)"
            status += "  Running daemon: \(version ?? "unavailable")\n"
        }
        if installed {
            status += "  Service File: \(servicePlistPath)\n"
            let definition = installedDefinition
            let arguments = definition?["ProgramArguments"] as? [String]
            status += "  Current Service Binary: \(arguments?.first ?? "unknown")\n"
            if definition?.isEqual(to: serviceDefinition) != true ||
                !FileManager.default.contentsEqual(atPath: sourceURL.resolvingSymlinksInPath().path, andPath: ServiceRuntime.executableURL.path) {
                status += "  Status: Run macrowhisper --restart-service to update the service.\n"
            } else {
                status += "  Status: Service files are up to date\n"
            }
        }

        if let configPath = ConfigurationManager.getSavedConfigPath() {
            status += "  Config Path: \(configPath)\n"
        }
        
        return status
    }
    
    /// Stop any running daemon instance (for use when service management takes over)
    func stopRunningDaemon() -> (success: Bool, message: String) {
        let uid = getuid()
        let socketPath = "/tmp/macrowhisper-\(uid).sock"
        let socketCommunication = SocketCommunication(socketPath: socketPath)
        
        if let response = socketCommunication.sendCommand(.quit) {
            return (true, response)
        } else {
            return (true, "No running daemon instance found")
        }
    }
} 
