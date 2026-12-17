import Foundation
import Security
import Darwin

/// The launch agent uses a stable, user-owned path even when the CLI is replaced by a package manager.
enum ServiceRuntime {
    static var runtimeDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Macrowhisper/runtime", isDirectory: true)
    }

    static var executableURL: URL {
        runtimeDirectory.appendingPathComponent("bin/macrowhisper")
    }

    private static let markerName = ".macrowhisper-managed-runtime"
    private static let markerData = Data("Macrowhisper managed runtime v1\n".utf8)
    private static let identity = """
        anchor apple generic and identifier "macrowhisper" and certificate leaf[subject.OU] = T25AGZF6DS
        """
    private static let fileManager = FileManager.default

    struct RuntimeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Stage and verify the complete installation before atomically replacing the managed directory.
    /// The optional directory supports isolated tests without touching the user's service.
    static func synchronize(from source: URL, at directory: URL? = nil) throws -> (url: URL, changed: Bool) {
        let directory = (directory ?? runtimeDirectory).standardizedFileURL
        let destination = directory.appendingPathComponent("bin/macrowhisper")
        let originalSource = source.standardizedFileURL
        let source = originalSource.resolvingSymlinksInPath()
        let sourceRequirement = try validateExecutable(at: source)
        if itemType(at: directory) != nil {
            try requireManagedDirectory(directory)
        }
        if source == destination.resolvingSymlinksInPath() {
            _ = try tree(at: directory) // Do not accept symlinks inside the managed runtime.
            guard itemType(at: destination) == .typeRegular else {
                throw RuntimeError(message: "The managed executable is not a regular file.")
            }
            return (destination, false)
        }

        let stage = directory.deletingLastPathComponent()
            .appendingPathComponent(".runtime-stage-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory.deletingLastPathComponent(),
                                        withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: stage) }
        try fileManager.createDirectory(at: stage.appendingPathComponent("bin", isDirectory: true),
                                        withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])

        let stagedExecutable = stage.appendingPathComponent("bin/macrowhisper")
        try fileManager.copyItem(at: source, to: stagedExecutable)
        let stagedRequirement = try validateExecutable(at: stagedExecutable)
        guard try requirementString(sourceRequirement) == requirementString(stagedRequirement) else {
            throw RuntimeError(message: "The staged executable has a different designated requirement.")
        }
        try copyResources(for: source, original: originalSource, into: stage)
        try markerData.write(to: stage.appendingPathComponent(markerName))

        if itemType(at: directory) != nil {
            let oldExecutable = directory.appendingPathComponent("bin/macrowhisper")
            // A valid previous installation must remain compatible with its own designated requirement.
            if let oldRequirement = try? validateExecutable(at: oldExecutable) {
                try validateExecutable(at: stagedExecutable, against: oldRequirement)
            }
            if try equalContents(of: stage, and: directory) {
                return (destination, false)
            }
            guard renamex_np(stage.path, directory.path, UInt32(RENAME_SWAP)) == 0 else {
                throw posixError("Could not atomically replace the managed runtime")
            }
        } else {
            guard renamex_np(stage.path, directory.path, UInt32(RENAME_EXCL)) == 0 else {
                throw posixError("Could not install the managed runtime")
            }
        }
        return (destination, true)
    }

    /// Remove only a directory bearing the marker written by this helper.
    static func remove(at directory: URL? = nil) throws {
        let directory = (directory ?? runtimeDirectory).standardizedFileURL
        guard itemType(at: directory) != nil else { return }
        try requireManagedDirectory(directory)
        let retired = directory.deletingLastPathComponent()
            .appendingPathComponent(".runtime-retired-\(UUID().uuidString)", isDirectory: true)
        guard renamex_np(directory.path, retired.path, UInt32(RENAME_EXCL)) == 0 else {
            throw posixError("Could not retire the managed runtime")
        }
        try fileManager.removeItem(at: retired)
    }

    private static func itemType(at url: URL) -> FileAttributeType? {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType
    }

    private static func requireManagedDirectory(_ directory: URL) throws {
        let marker = directory.appendingPathComponent(markerName)
        guard itemType(at: directory) == .typeDirectory,
              itemType(at: marker) == .typeRegular,
              (try? Data(contentsOf: marker)) == markerData else {
            throw RuntimeError(message: "Refusing to change an unrecognized runtime directory at \(directory.path).")
        }
    }

    private static func validateExecutable(at url: URL) throws -> SecRequirement {
        guard itemType(at: url) == .typeRegular, fileManager.isExecutableFile(atPath: url.path) else {
            throw RuntimeError(message: "The service executable is missing or not executable at \(url.path).")
        }
        var requirement: SecRequirement?
        let status = SecRequirementCreateWithString(identity as CFString, SecCSFlags(rawValue: 0), &requirement)
        guard status == errSecSuccess, let requirement else {
            throw RuntimeError(message: "Could not create the service signing requirement (\(status)).")
        }
        try validateExecutable(at: url, against: requirement)
        let code = try staticCode(at: url)
        var designated: SecRequirement?
        let result = SecCodeCopyDesignatedRequirement(code, SecCSFlags(rawValue: 0), &designated)
        guard result == errSecSuccess, let designated else {
            throw RuntimeError(message: "Could not read the executable's designated requirement (\(result)).")
        }
        try validateExecutable(at: url, against: designated)
        return designated
    }

    private static func validateExecutable(at url: URL, against requirement: SecRequirement) throws {
        let code = try staticCode(at: url)
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate))
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            throw RuntimeError(message: "The service executable's signature or signing requirement is invalid at \(url.path) (\(status)).")
        }
    }

    private static func staticCode(at url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(rawValue: 0), &code)
        guard status == errSecSuccess, let code else {
            throw RuntimeError(message: "Could not inspect the service executable at \(url.path) (\(status)).")
        }
        return code
    }

    private static func requirementString(_ requirement: SecRequirement) throws -> String {
        var string: CFString?
        let status = SecRequirementCopyString(requirement, SecCSFlags(rawValue: 0), &string)
        guard status == errSecSuccess, let string else {
            throw RuntimeError(message: "Could not read the signing requirement (\(status)).")
        }
        return string as String
    }

    private static func copyResources(for executable: URL, original: URL, into stage: URL) throws {
        let bins = [executable, original].map { $0.deletingLastPathComponent() }
        let shared = bins.map {
            $0.deletingLastPathComponent().appendingPathComponent("share/macrowhisper", isDirectory: true)
        }
        let schemaName = "macrowhisper-schema.json"
        let schemas = shared.map { $0.appendingPathComponent(schemaName) }
            + bins.map { $0.appendingPathComponent(schemaName) }
        let editors = shared.map { $0.appendingPathComponent("editor", isDirectory: true) }
            + bins.filter { $0.path.contains("/.build/") }
                .map { $0.appendingPathComponent("editor", isDirectory: true) }
        let schema = schemas.first { itemType(at: $0.resolvingSymlinksInPath()) == .typeRegular }
        let editor = editors.first { itemType(at: $0.resolvingSymlinksInPath()) == .typeDirectory }
        guard schema != nil || editor != nil else { return } // A standalone binary is supported.

        let target = stage.appendingPathComponent("share/macrowhisper", isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        if let schema {
            try fileManager.copyItem(at: schema.resolvingSymlinksInPath(), to: target.appendingPathComponent(schemaName))
        }
        if let editor {
            let resolved = editor.resolvingSymlinksInPath()
            guard itemType(at: resolved.appendingPathComponent("index.html")) == .typeRegular else {
                throw RuntimeError(message: "The editor resources are incomplete at \(resolved.path).")
            }
            _ = try tree(at: resolved) // Reject links and special files before copying.
            let stagedEditor = target.appendingPathComponent("editor", isDirectory: true)
            try fileManager.copyItem(at: resolved, to: stagedEditor)
            _ = try tree(at: stagedEditor)
        }
    }

    private static func tree(at root: URL) throws -> [String: FileAttributeType] {
        var result: [String: FileAttributeType] = [:]
        func visit(_ directory: URL, prefix: String) throws {
            for child in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let name = prefix + child.lastPathComponent
                guard let type = itemType(at: child), type == .typeDirectory || type == .typeRegular else {
                    throw RuntimeError(message: "Unsupported file in runtime resources at \(child.path).")
                }
                result[name] = type
                if type == .typeDirectory { try visit(child, prefix: name + "/") }
            }
        }
        try visit(root, prefix: "")
        return result
    }

    private static func equalContents(of first: URL, and second: URL) throws -> Bool {
        let firstTree = try tree(at: first)
        guard firstTree == (try tree(at: second)) else { return false }
        for (path, type) in firstTree where type == .typeRegular {
            if !fileManager.contentsEqual(atPath: first.appendingPathComponent(path).path,
                                          andPath: second.appendingPathComponent(path).path) {
                return false
            }
        }
        return fileManager.isExecutableFile(atPath: second.appendingPathComponent("bin/macrowhisper").path)
    }

    private static func posixError(_ message: String) -> RuntimeError {
        RuntimeError(message: "\(message): \(String(cString: strerror(errno))).")
    }
}
