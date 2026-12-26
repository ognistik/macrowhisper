import Foundation
import Darwin

private struct EditorBootstrapResponse: Decodable {
    let address: String
    let bootstrapURL: String
    let expiresAt: TimeInterval
}

private struct EditorSessionResponse: Decodable {
    let sessionToken: String
    let expiresAt: TimeInterval
}

private struct EditorEditRequest: Encodable {
    let expectedRevision: ConfigurationRevision
    let edits: [ConfigurationEdit]
}

private struct EditorFolderPickerResponse: Decodable {
    let operationID: String
    let status: String
    let path: String?
}

private struct EditorConfigurationRevealResponse: Decodable {
    let success: Bool
}

private struct EditorPinnedActionsResponse: Decodable {
    let pins: [EditorPinnedActionRef]
}

private struct EditorPinnedActionsRequest: Encodable {
    let configPath: String
    let pins: [EditorPinnedActionRef]
}

private struct EditorAPIErrorResponse: Decodable {
    let code: String
    let message: String
}

private struct RegexValidationTestRequest: Encodable {
    let pattern: String
}

private struct RegexValidationTestResponse: Decodable {
    let valid: Bool
    let message: String?
}

private final class ControlledDirectoryPicker: EditorDirectoryPicking {
    private let lock = NSLock()
    private var completion: ((Result<String?, Error>) -> Void)?
    private(set) var purposes: [EditorFolderPickerPurpose] = []

    func chooseDirectory(
        purpose: EditorFolderPickerPurpose,
        completion: @escaping (Result<String?, Error>) -> Void
    ) {
        lock.lock()
        purposes.append(purpose)
        self.completion = completion
        lock.unlock()
    }

    func complete(path: String?) {
        lock.lock()
        let callback = completion
        completion = nil
        lock.unlock()
        callback?(.success(path))
    }
}

private final class ControlledConfigurationRevealer: EditorConfigurationRevealing {
    private let lock = NSLock()
    private(set) var paths: [String] = []
    private var shouldFail = false

    func revealConfiguration(at path: String) throws {
        lock.lock()
        paths.append(path)
        let fail = shouldFail
        lock.unlock()
        if fail {
            throw NSError(domain: "EditorServerRegression", code: 14)
        }
    }

    func setFailure(_ enabled: Bool) {
        lock.lock()
        shouldFail = enabled
        lock.unlock()
    }
}

private struct HTTPTestResponse {
    let status: Int
    let body: Data
}

private func fail(_ label: String, details: String = "") -> Never {
    let suffix = details.isEmpty ? "" : "\n\(details)"
    fputs("FAIL: \(label)\(suffix)\n", stderr)
    exit(1)
}

private func assertTrue(_ condition: Bool, _ label: String, details: String = "") {
    guard condition else { fail(label, details: details) }
    print("PASS: \(label)")
}

private func makeTemporaryRoot() throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("macrowhisper-editor-server-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func occupyLoopbackPort() throws -> (socket: Int32, port: UInt16) {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { throw NSError(domain: "EditorServerRegression", code: 20) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    var loopback = in_addr()
    guard inet_pton(AF_INET, "127.0.0.1", &loopback) == 1 else {
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 21)
    }
    address.sin_addr = loopback
    let bindResult = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bindResult == 0 else {
        let error = errno
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 22, userInfo: [NSLocalizedDescriptionKey: "bind failed with errno \(error)"])
    }
    guard Darwin.listen(socket, 1) == 0 else {
        let error = errno
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 30, userInfo: [NSLocalizedDescriptionKey: "listen failed with errno \(error)"])
    }
    var boundAddress = sockaddr_in()
    var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &boundAddress) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            getsockname(socket, $0, &boundLength)
        }
    }
    guard nameResult == 0 else {
        let error = errno
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 23, userInfo: [NSLocalizedDescriptionKey: "getsockname failed with errno \(error)"])
    }
    return (socket, UInt16(bigEndian: boundAddress.sin_port))
}

private func canConnectToLoopback(port: UInt16) -> Bool {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { return false }
    defer { close(socket) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    var loopback = in_addr()
    guard inet_pton(AF_INET, "127.0.0.1", &loopback) == 1 else { return false }
    address.sin_addr = loopback
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
    }
}

private func openPartialEditorRequest(port: UInt16, writeRequest: Bool = false) throws -> Int32 {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { throw NSError(domain: "EditorServerRegression", code: 24) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    var loopback = in_addr()
    guard inet_pton(AF_INET, "127.0.0.1", &loopback) == 1 else {
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 25)
    }
    address.sin_addr = loopback
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard connected == 0 else {
        let error = errno
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 26, userInfo: [NSLocalizedDescriptionKey: "connect failed with errno \(error)"])
    }
    let prefix = writeRequest
        ? "POST /api/config/edits HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: application/json\r\nContent-Length: 200\r\n\r\n{"
        : "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
    try sendAll(Data(prefix.utf8), to: socket)
    return socket
}

private func openPartialEditorEditRequest(
    port: UInt16,
    headers: [String: String],
    body: Data,
    sentBodyBytes: Int
) throws -> Int32 {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { throw NSError(domain: "EditorServerRegression", code: 33) }
    var noSignal: Int32 = 1
    _ = withUnsafePointer(to: &noSignal) {
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, $0, socklen_t(MemoryLayout<Int32>.size))
    }

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    var loopback = in_addr()
    guard inet_pton(AF_INET, "127.0.0.1", &loopback) == 1 else {
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 34)
    }
    address.sin_addr = loopback
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard connected == 0 else {
        let error = errno
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 35, userInfo: [NSLocalizedDescriptionKey: "connect failed with errno \(error)"])
    }
    guard sentBodyBytes > 0, sentBodyBytes < body.count else {
        close(socket)
        throw NSError(domain: "EditorServerRegression", code: 36)
    }

    var requestText = "POST /api/config/edits HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n"
    for (name, value) in headers {
        requestText += "\(name): \(value)\r\n"
    }
    requestText += "Content-Length: \(body.count)\r\n\r\n"
    try sendAll(Data(requestText.utf8), to: socket)
    try sendAll(Data(body.prefix(sentBodyBytes)), to: socket)
    return socket
}

private final class DrainResultBox {
    private let lock = NSLock()
    private var result: DrainOutcome?

    func set(_ result: DrainOutcome) {
        lock.lock()
        self.result = result
        lock.unlock()
    }

    func get() -> DrainOutcome? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

private enum DrainOutcome {
    case succeeded
    case failed(String)
}

private func pinnedActionsPath(configPath: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    let encoded = configPath.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    return "/api/config/pins?configPath=\(encoded)"
}

private func write(_ contents: String, to url: URL) throws {
    try Data(contents.utf8).write(to: url)
}

private func sendAll(_ data: Data, to socket: Int32) throws {
    try data.withUnsafeBytes { buffer in
        guard let baseAddress = buffer.baseAddress else { return }
        var offset = 0
        while offset < data.count {
            let written = Darwin.send(socket, baseAddress.advanced(by: offset), data.count - offset, 0)
            guard written > 0 else { throw NSError(domain: "EditorServerRegression", code: 1) }
            offset += written
        }
    }
}

private func request(
    port: UInt16,
    method: String,
    path: String,
    headers: [String: String] = [:],
    body: Data = Data(),
    declaredContentLength: Int? = nil
) throws -> HTTPTestResponse {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { throw NSError(domain: "EditorServerRegression", code: 2) }
    defer { close(socket) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    _ = withUnsafePointer(to: &timeout) {
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
    }

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    var loopback = in_addr()
    guard inet_pton(AF_INET, "127.0.0.1", &loopback) == 1 else {
        throw NSError(domain: "EditorServerRegression", code: 3)
    }
    address.sin_addr = loopback
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard connected == 0 else { throw NSError(domain: "EditorServerRegression", code: 4) }

    let suppliesHost = headers.keys.contains { $0.caseInsensitiveCompare("Host") == .orderedSame }
    var requestText = "\(method) \(path) HTTP/1.1\r\n"
    if !suppliesHost {
        requestText += "Host: 127.0.0.1:\(port)\r\n"
    }
    requestText += "Connection: close\r\n"
    for (name, value) in headers {
        requestText += "\(name): \(value)\r\n"
    }
    requestText += "Content-Length: \(declaredContentLength ?? body.count)\r\n\r\n"
    var requestData = Data(requestText.utf8)
    requestData.append(body)
    try sendAll(requestData, to: socket)

    var responseData = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = Darwin.recv(socket, &chunk, chunk.count, 0)
        if count == 0 { break }
        guard count > 0 else {
            throw NSError(domain: "EditorServerRegression", code: 5, userInfo: [NSLocalizedDescriptionKey: "recv failed with errno \(errno)"])
        }
        responseData.append(contentsOf: chunk.prefix(count))
    }
    guard let separator = responseData.range(of: Data([13, 10, 13, 10])),
          let headerText = String(data: responseData.prefix(upTo: separator.lowerBound), encoding: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 6)
    }
    let statusLine = headerText.components(separatedBy: "\r\n").first ?? ""
    guard let status = Int(statusLine.split(separator: " ").dropFirst().first ?? "") else {
        throw NSError(domain: "EditorServerRegression", code: 7)
    }
    return HTTPTestResponse(status: status, body: Data(responseData.suffix(from: separator.upperBound)))
}

private func decode<T: Decodable>(_ type: T.Type, _ response: HTTPTestResponse) throws -> T {
    try JSONDecoder().decode(type, from: response.body)
}

private func bootstrapToken(from url: String) -> String? {
    guard let fragment = URL(string: url)?.fragment,
          fragment.hasPrefix("bootstrap=") else { return nil }
    return String(fragment.dropFirst("bootstrap=".count))
}

private func encoded<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(value)
}

/// Exercise the same generic HTTP transaction used by the connected editor.
/// Script source travels as a JSON string throughout, including literal
/// backslash escapes and real source line breaks.
private func runScriptActionEditingRegression(
    port: UInt16,
    authorization: String,
    configPath: URL
) throws {
    let headers = [
        "Authorization": authorization,
        "Origin": "http://127.0.0.1:\(port)",
        "Content-Type": "application/json"
    ]
    func snapshot() throws -> ConfigurationSnapshot {
        let response = try request(
            port: port, method: "GET", path: "/api/config",
            headers: ["Authorization": authorization]
        )
        assertTrue(response.status == 200, "script action snapshot is available")
        return try decode(ConfigurationSnapshot.self, response)
    }
    func edit(_ edits: [ConfigurationEdit], revision: ConfigurationRevision) throws -> HTTPTestResponse {
        try request(
            port: port, method: "POST", path: "/api/config/edits",
            headers: headers,
            body: encoded(EditorEditRequest(expectedRevision: revision, edits: edits))
        )
    }
    func set(_ path: [String], _ value: ConfigurationJSONValue) -> ConfigurationEdit {
        ConfigurationEdit(path: path, operation: .set, value: value)
    }
    func remove(_ path: [String]) -> ConfigurationEdit {
        ConfigurationEdit(path: path, operation: .remove)
    }

    let shell = #"""
    #!/bin/zsh
    printf '%s\n' '{"pattern":"\\d+","quote":"a\"b"}'
    echo "{{swResult}}"
    """#
    let appleScript = #"""
    set message to "quoted \"text\" and \\n"
    return {message, "{{swResult}}"}
    """#
    let shortcut = "Open Notes — \"Daily\""
    let shortcutName = "shortcut.with.dots"
    let shellName = "shell: \"quoted\""
    let appleName = "AppleScript / test"
    let initial = try snapshot()
    let creation = try edit([
        set(["shortcuts", shortcutName], .object([
            "action": .string(shortcut),
            "nextAction": .string(shellName),
            "scriptAsync": .boolean(false),
            "scriptWaitTimeout": .number(0.5)
        ])),
        set(["scriptsShell", shellName], .object([
            "action": .string(shell),
            "nextAction": .string(appleName),
            "triggerVoice": .string("run shell"),
            "restoreClipboard": .boolean(false)
        ])),
        set(["scriptsAS", appleName], .object([
            "action": .string(appleScript),
            "nextAction": .string("paste"),
            "scriptAsync": .boolean(false)
        ]))
    ], revision: initial.revision)
    assertTrue(creation.status == 200, "all script action types can be created in one transaction")
    let created = try decode(ConfigurationSnapshot.self, creation)
    assertTrue(created.config.shortcuts[shortcutName]?.action == shortcut, "Shortcut payload round trips")
    assertTrue(created.config.scriptsShell[shellName]?.action == shell, "shell source preserves line breaks, JSON and backslashes")
    assertTrue(created.config.scriptsAS[appleName]?.action == appleScript, "AppleScript source preserves quotes and escapes")
    assertTrue(created.config.shortcuts[shortcutName]?.scriptAsync == false, "script async false survives")
    assertTrue(created.config.scriptsShell[shellName]?.restoreClipboard == false, "script override false survives")
    assertTrue(created.config.scriptsAS[appleName]?.nextAction == "paste", "cross-group script references survive")
    let reloaded = try snapshot()
    assertTrue(reloaded.config.scriptsShell[shellName]?.action == shell, "script source survives a fresh HTTP snapshot")
    let disk = try JSONSerialization.jsonObject(with: Data(contentsOf: configPath)) as? [String: Any]
    let diskShells = disk?["scriptsShell"] as? [String: [String: Any]]
    let diskAppleScripts = disk?["scriptsAS"] as? [String: [String: Any]]
    assertTrue(diskShells?[shellName]?["action"] as? String == shell, "shell source is stored exactly on disk")
    assertTrue(diskAppleScripts?[appleName]?["action"] as? String == appleScript, "AppleScript source is stored exactly on disk")

    let bytesBeforeRejection = try Data(contentsOf: configPath)
    let invalid = try edit([
        set(["scriptsShell", shellName, "action"], .boolean(false))
    ], revision: created.revision)
    assertTrue(invalid.status == 422, "script payload rejects non-string values")
    let invalidError = try decode(ConfigurationTransactionError.self, invalid)
    assertTrue(invalidError.code == .typeMismatch && invalidError.path == ["scriptsShell", shellName, "action"], "script validation reports structured paths")
    let unknownKey = try edit([
        set(["scriptsShell", "unknown field"], .object([
            "action": .string(shell),
            "editorOnly": .string("unsupported")
        ]))
    ], revision: created.revision)
    assertTrue(unknownKey.status == 422, "script action creation preserves the unknown-field guard")
    let unknownKeyError = try decode(ConfigurationTransactionError.self, unknownKey)
    assertTrue(unknownKeyError.code == .unknownKey, "unknown script fields return the stable unknownKey code")
    let unknown = try edit([
        set(["scriptsAS", appleName, "openWith"], .string("Finder"))
    ], revision: created.revision)
    assertTrue(unknown.status == 422, "script actions reject URL-only fields")
    let missingReference = try edit([
        set(["shortcuts", shortcutName, "nextAction"], .string("missing action"))
    ], revision: created.revision)
    assertTrue(missingReference.status == 422, "script actions reject missing chain targets")
    let cycle = try edit([
        set(["scriptsAS", appleName, "nextAction"], .string(shortcutName))
    ], revision: created.revision)
    assertTrue(cycle.status == 422, "cross-group script chain cycles are rejected")
    assertTrue(try Data(contentsOf: configPath) == bytesBeforeRejection, "invalid script edits never change the file")
    let stale = try edit([set(["scriptsShell", shellName, "action"], .string("stale"))], revision: initial.revision)
    assertTrue(stale.status == 409, "stale script edits cannot overwrite a newer revision")

    let renamedName = "renamed.shell"
    let rename = try edit([
        set(["scriptsShell", renamedName], .object([
            "action": .string(shell),
            "nextAction": .string(appleName),
            "triggerVoice": .string("run shell"),
            "restoreClipboard": .boolean(false)
        ])),
        set(["shortcuts", shortcutName, "nextAction"], .string(renamedName)),
        remove(["scriptsShell", shellName])
    ], revision: created.revision)
    assertTrue(rename.status == 200, "script rename and incoming reference update commit together")
    let renamed = try decode(ConfigurationSnapshot.self, rename)
    assertTrue(renamed.config.scriptsShell[shellName] == nil && renamed.config.scriptsShell[renamedName]?.action == shell, "renaming preserves shell source")
    let duplicateName = "duplicate shell"
    let duplicate = try edit([
        set(["scriptsShell", duplicateName], .object([
            "action": .string(renamed.config.scriptsShell[renamedName]!.action),
            "nextAction": .string(appleName),
            "triggerVoice": .string("run shell"),
            "restoreClipboard": .boolean(false)
        ]))
    ], revision: renamed.revision)
    assertTrue(duplicate.status == 200, "script action duplication commits through the same endpoint")
    let duplicated = try decode(ConfigurationSnapshot.self, duplicate)
    assertTrue(duplicated.config.scriptsShell[duplicateName]?.action == shell, "duplicated script source is unchanged")
    let blockedDelete = try edit([remove(["scriptsShell", renamedName])], revision: duplicated.revision)
    assertTrue(blockedDelete.status == 422, "deleting a referenced script is rejected")
    let deletion = try edit([
        set(["shortcuts", shortcutName, "nextAction"], .null),
        remove(["scriptsShell", renamedName]),
        remove(["scriptsShell", duplicateName]),
        remove(["scriptsAS", appleName]),
        remove(["shortcuts", shortcutName])
    ], revision: duplicated.revision)
    assertTrue(deletion.status == 200, "script actions can be deleted after removing references")
    let deleted = try decode(ConfigurationSnapshot.self, deletion)
    assertTrue(
        deleted.config.shortcuts[shortcutName] == nil &&
        deleted.config.scriptsShell[renamedName] == nil &&
        deleted.config.scriptsShell[duplicateName] == nil &&
        deleted.config.scriptsAS[appleName] == nil,
        "script deletion removes all requested actions"
    )
}

private func runEditorServerDisableRegression(resourceRoot: URL) throws {
    let root = try makeTemporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let configPath = root.appendingPathComponent("disable-config.json")
    try write(
        """
        {
          "configVersion": 3,
          "defaults": {
            "watch": "/tmp/macrowhisper-editor-disable-watch",
            "actionDelay": 0.25
          },
          "inserts": { "paste": { "action": ".autoPaste" } }
        }
        """,
        to: configPath
    )

    let reservedPort = try occupyLoopbackPort()
    let preferredPort = reservedPort.port
    close(reservedPort.socket)

    let manager = ConfigurationManager(configPath: configPath.path)
    let server = EditorServer(
        configManager: manager,
        resourceResolver: EditorResourceResolver(roots: [resourceRoot]),
        preferredPort: preferredPort,
        connectionDrainTimeout: 2
    )
    try server.start()
    defer { server.stop() }
    guard server.port == preferredPort,
          let bootstrapJSON = server.issueBootstrapPayloadJSON(),
          let bootstrapData = bootstrapJSON.data(using: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 37, userInfo: [NSLocalizedDescriptionKey: "test listener did not bind its preferred port"])
    }
    let bootstrap = try JSONDecoder().decode(EditorBootstrapResponse.self, from: bootstrapData)
    guard let oldBootstrapToken = bootstrapToken(from: bootstrap.bootstrapURL) else {
        throw NSError(domain: "EditorServerRegression", code: 38)
    }
    let sessionResponse = try request(
        port: preferredPort,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": oldBootstrapToken]
    )
    let session = try decode(EditorSessionResponse.self, sessionResponse)
    guard let pendingBootstrapJSON = server.issueBootstrapPayloadJSON(),
          let pendingBootstrapData = pendingBootstrapJSON.data(using: .utf8),
          let pendingBootstrapToken = bootstrapToken(
            from: try JSONDecoder().decode(EditorBootstrapResponse.self, from: pendingBootstrapData).bootstrapURL
          ) else {
        throw NSError(domain: "EditorServerRegression", code: 44)
    }

    let snapshot = manager.configurationSnapshot()
    let saveBody = try encoded(EditorEditRequest(
        expectedRevision: snapshot.revision,
        edits: [ConfigurationEdit(
            path: ["defaults", "actionDelay"],
            operation: .set,
            value: .number(4.5)
        )]
    ))
    let saveHeaders = [
        "Authorization": "Bearer \(session.sessionToken)",
        "Origin": "http://127.0.0.1:\(preferredPort)",
        "Content-Type": "application/json"
    ]
    let partialSaveSocket = try openPartialEditorEditRequest(
        port: preferredPort,
        headers: saveHeaders,
        body: saveBody,
        sentBodyBytes: 1
    )

    let drainResult = DrainResultBox()
    let drainFinished = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
        do {
            try server.stopAfterDraining()
            drainResult.set(.succeeded)
        } catch {
            drainResult.set(.failed(error.localizedDescription))
        }
        drainFinished.signal()
    }
    Thread.sleep(forTimeInterval: 0.05)
    try sendAll(Data(saveBody.dropFirst()), to: partialSaveSocket)
    guard drainFinished.wait(timeout: .now() + 4) == .success else {
        close(partialSaveSocket)
        throw NSError(domain: "EditorServerRegression", code: 39, userInfo: [NSLocalizedDescriptionKey: "listener disable did not finish draining the accepted save"])
    }
    close(partialSaveSocket)
    guard let result = drainResult.get() else {
        throw NSError(domain: "EditorServerRegression", code: 40)
    }
    if case .failed(let message) = result {
        throw NSError(domain: "EditorServerRegression", code: 41, userInfo: [NSLocalizedDescriptionKey: "listener disable failed while draining the save: \(message)"])
    }
    assertTrue(!server.isRunning && server.port == nil, "successful drain disables the listener")
    assertTrue(
        manager.configurationSnapshot().config.defaults.actionDelay == 4.5,
        "an accepted configuration save completes before disable returns"
    )
    assertTrue(!canConnectToLoopback(port: preferredPort), "disabled listener releases its preferred port")
    assertTrue(server.issueBootstrapPayloadJSON() == nil, "disabled listener issues no new bootstrap token")

    try server.start()
    assertTrue(server.port == preferredPort, "immediate re-enable reclaims the same preferred port")
    let staleBootstrap = try request(
        port: preferredPort,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": pendingBootstrapToken]
    )
    assertTrue(staleBootstrap.status == 401, "disable invalidates unused bootstrap tokens across re-enable")
    let staleSession = try request(
        port: preferredPort,
        method: "GET",
        path: "/api/config",
        headers: ["Authorization": "Bearer \(session.sessionToken)"]
    )
    assertTrue(staleSession.status == 401, "disable invalidates bearer sessions across re-enable")

    guard let freshBootstrapJSON = server.issueBootstrapPayloadJSON(),
          let freshBootstrapData = freshBootstrapJSON.data(using: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 42)
    }
    let freshBootstrap = try JSONDecoder().decode(EditorBootstrapResponse.self, from: freshBootstrapData)
    guard let freshToken = bootstrapToken(from: freshBootstrap.bootstrapURL) else {
        throw NSError(domain: "EditorServerRegression", code: 43)
    }
    let freshSessionResponse = try request(
        port: preferredPort,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": freshToken]
    )
    let freshSession = try decode(EditorSessionResponse.self, freshSessionResponse)

    let partialRequestSocket = try openPartialEditorRequest(port: preferredPort)
    Thread.sleep(forTimeInterval: 0.05)
    var disableTimedOut = false
    do {
        try server.stopAfterDraining()
    } catch {
        disableTimedOut = error.localizedDescription.contains("disable deadline")
    }
    assertTrue(disableTimedOut, "disable reports a drain timeout for an incomplete accepted request")
    assertTrue(server.isRunning && server.port == preferredPort, "failed disable retains the active listener")
    close(partialRequestSocket)
    let preservedSession = try request(
        port: preferredPort,
        method: "GET",
        path: "/api/config",
        headers: ["Authorization": "Bearer \(freshSession.sessionToken)"]
    )
    assertTrue(preservedSession.status == 200, "failed disable preserves existing bearer sessions")
    try server.stopAfterDraining()
    assertTrue(!server.isRunning, "listener can be disabled after the incomplete request closes")
}

private func runEditorServerRegression() throws {
    let developmentEditorRoot = EditorResourceResolver.developmentEditorRoot(
        sourceFilePath: "/workspace/macrowhisper-editor/src/macrowhisper/Networking/EditorServer.swift"
    )
    assertTrue(
        developmentEditorRoot.path == "/workspace/macrowhisper-editor/.build/editor",
        "development editor resources resolve from the repository root"
    )

    let root = try makeTemporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let configPath = root.appendingPathComponent("config.json")
    try write(
        """
        {
          "configVersion": 3,
          "defaults": { "watch": "/tmp/macrowhisper-editor-server-watch" },
          "inserts": { "paste": { "action": ".autoPaste" } }
        }
        """,
        to: configPath
    )
    let resourceRoot = root.appendingPathComponent("editor", isDirectory: true)
    let assetsRoot = resourceRoot.appendingPathComponent("assets", isDirectory: true)
    try FileManager.default.createDirectory(at: assetsRoot, withIntermediateDirectories: true)
    try write(
        "<!doctype html><title>editor</title><script type=\"module\" src=\"/assets/app.js\"></script><link rel=\"stylesheet\" href=\"/assets/app.css\">",
        to: resourceRoot.appendingPathComponent("index.html")
    )
    try write("console.log('editor')", to: assetsRoot.appendingPathComponent("app.js"))
    try write("body { color: black; }", to: assetsRoot.appendingPathComponent("app.css"))
    let outside = root.appendingPathComponent("outside.txt")
    try write("outside", to: outside)
    try FileManager.default.createSymbolicLink(
        at: assetsRoot.appendingPathComponent("leak.js"),
        withDestinationURL: outside
    )

    let manager = ConfigurationManager(configPath: configPath.path)
    let missingIndexServer = EditorServer(
        configManager: manager,
        resourceResolver: EditorResourceResolver(roots: [root.appendingPathComponent("missing-editor")]),
        preferredPort: 0
    )
    defer { missingIndexServer.stop() }
    var missingIndexError = ""
    do { try missingIndexServer.start() } catch { missingIndexError = error.localizedDescription }
    assertTrue(!missingIndexServer.isRunning, "missing editor entry page prevents listener startup")
    assertTrue(missingIndexError.contains("index.html"), "missing entry page gives a specific startup error")
    let missingIndexCLIResponse = missingIndexServer.bootstrapCLIResponse()
    assertTrue(
        missingIndexCLIResponse.contains("ERROR:") && missingIndexCLIResponse.contains("index.html"),
        "missing entry page gives the CLI a specific error instead of a link"
    )

    let incompleteRoot = root.appendingPathComponent("incomplete-editor", isDirectory: true)
    try FileManager.default.createDirectory(at: incompleteRoot, withIntermediateDirectories: true)
    try write(
        "<!doctype html><script type=\"module\" src=\"/assets/missing.js\"></script>",
        to: incompleteRoot.appendingPathComponent("index.html")
    )
    let missingAssetServer = EditorServer(
        configManager: manager,
        resourceResolver: EditorResourceResolver(roots: [incompleteRoot]),
        preferredPort: 0
    )
    defer { missingAssetServer.stop() }
    var missingAssetError = ""
    do { try missingAssetServer.start() } catch { missingAssetError = error.localizedDescription }
    assertTrue(!missingAssetServer.isRunning, "missing referenced script prevents listener startup")
    assertTrue(missingAssetError.contains("/assets/missing.js"), "missing script is named in the startup error")
    assertTrue(
        missingAssetServer.bootstrapCLIResponse().contains("/assets/missing.js"),
        "missing script is named in the CLI error"
    )

    let directoryPicker = ControlledDirectoryPicker()
    let configurationRevealer = ControlledConfigurationRevealer()
    let server = EditorServer(
        configManager: manager,
        resourceResolver: EditorResourceResolver(roots: [resourceRoot]),
        preferredPort: 0,
        connectionDrainTimeout: 0.2,
        directoryPicker: directoryPicker,
        configurationRevealer: configurationRevealer
    )
    try server.start()
    defer { server.stop() }
    guard let port = server.port else { throw NSError(domain: "EditorServerRegression", code: 8) }
    assertTrue(server.cleanAddress == "http://127.0.0.1:\(port)/", "server binds explicit loopback address")

    guard let bootstrapJSON = server.issueBootstrapPayloadJSON(),
          let bootstrapData = bootstrapJSON.data(using: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 9)
    }
    let bootstrap = try JSONDecoder().decode(EditorBootstrapResponse.self, from: bootstrapData)
    guard let token = bootstrapToken(from: bootstrap.bootstrapURL) else {
        throw NSError(domain: "EditorServerRegression", code: 10)
    }
    assertTrue(bootstrap.address == "http://127.0.0.1:\(port)/", "bootstrap keeps credential URL separate from clean address")
    assertTrue(bootstrap.expiresAt > Date().timeIntervalSince1970, "bootstrap has an expiry")

    let sessionResponse = try request(
        port: port,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": token]
    )
    assertTrue(sessionResponse.status == 200, "valid bootstrap token creates a session")
    let session = try decode(EditorSessionResponse.self, sessionResponse)
    assertTrue(session.expiresAt > Date().timeIntervalSince1970, "session has an expiry")

    let replayResponse = try request(
        port: port,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": token]
    )
    assertTrue(replayResponse.status == 401, "bootstrap token is single-use")

    let unauthenticated = try request(port: port, method: "GET", path: "/api/config")
    assertTrue(unauthenticated.status == 401, "configuration reads require bearer authentication")

    let authorization = "Bearer \(session.sessionToken)"
    let snapshotResponse = try request(
        port: port,
        method: "GET",
        path: "/api/config",
        headers: ["Authorization": authorization]
    )
    assertTrue(snapshotResponse.status == 200, "authenticated snapshot succeeds")
    let snapshot = try decode(ConfigurationSnapshot.self, snapshotResponse)
    assertTrue(snapshot.diskIsValid, "snapshot carries valid disk state")

    let regexValidationHeaders = [
        "Authorization": authorization,
        "Origin": "http://127.0.0.1:\(port)",
        "Content-Type": "application/json"
    ]
    let validDotAllPattern = try request(
        port: port,
        method: "POST",
        path: "/api/regex/validate",
        headers: regexValidationHeaders,
        body: try encoded(RegexValidationTestRequest(pattern: "(?s)^(.*)$"))
    )
    assertTrue(validDotAllPattern.status == 200, "regex validation accepts a valid dot-all pattern")
    assertTrue(try decode(RegexValidationTestResponse.self, validDotAllPattern).valid, "dot-all regex validation returns valid true")

    let validMultilinePattern = try request(
        port: port,
        method: "POST",
        path: "/api/regex/validate",
        headers: regexValidationHeaders,
        body: try encoded(RegexValidationTestRequest(pattern: "(?im)^hello$"))
    )
    assertTrue(try decode(RegexValidationTestResponse.self, validMultilinePattern).valid, "regex validation accepts inline case-insensitive and multiline flags")

    let invalidPattern = try request(
        port: port,
        method: "POST",
        path: "/api/regex/validate",
        headers: regexValidationHeaders,
        body: try encoded(RegexValidationTestRequest(pattern: "private-input("))
    )
    let invalidPatternResult = try decode(RegexValidationTestResponse.self, invalidPattern)
    assertTrue(invalidPattern.status == 200 && !invalidPatternResult.valid, "regex syntax errors return valid false")
    assertTrue(
        invalidPatternResult.message == "Regular expression syntax is invalid." && !(invalidPatternResult.message?.contains("private-input") ?? true),
        "regex syntax errors return generic feedback without echoing the pattern"
    )

    let unauthenticatedRegex = try request(
        port: port,
        method: "POST",
        path: "/api/regex/validate",
        headers: [
            "Origin": "http://127.0.0.1:\(port)",
            "Content-Type": "application/json"
        ],
        body: try encoded(RegexValidationTestRequest(pattern: "^hello$"))
    )
    assertTrue(unauthenticatedRegex.status == 401, "regex validation requires a bearer session")

    let malformedRegex = try request(
        port: port,
        method: "POST",
        path: "/api/regex/validate",
        headers: regexValidationHeaders,
        body: Data("{".utf8)
    )
    assertTrue(malformedRegex.status == 400, "regex validation rejects malformed JSON")
    assertTrue(try decode(EditorAPIErrorResponse.self, malformedRegex).code == "malformedRegex", "malformed regex requests return a stable error code")

    var foreignOriginHeaders = regexValidationHeaders
    foreignOriginHeaders["Origin"] = "http://attacker.example"
    let foreignOriginRegex = try request(
        port: port,
        method: "POST",
        path: "/api/regex/validate",
        headers: foreignOriginHeaders,
        body: try encoded(RegexValidationTestRequest(pattern: "^hello$"))
    )
    assertTrue(foreignOriginRegex.status == 403, "regex validation rejects cross-origin requests")

    let oversizedRegex = try request(
        port: port,
        method: "POST",
        path: "/api/regex/validate",
        headers: regexValidationHeaders,
        body: try encoded(RegexValidationTestRequest(pattern: String(repeating: "a", count: 16 * 1024 + 1)))
    )
    assertTrue(oversizedRegex.status == 413, "regex validation bounds pattern size")

    let pinHeaders = [
        "Authorization": authorization,
        "Origin": "http://127.0.0.1:\(port)",
        "Content-Type": "application/json"
    ]
    let unauthenticatedPins = try request(port: port, method: "GET", path: "/api/config/pins")
    assertTrue(unauthenticatedPins.status == 401, "pinned action reads require bearer authentication")
    let missingConfigPathPins = try request(
        port: port,
        method: "GET",
        path: "/api/config/pins",
        headers: ["Authorization": authorization]
    )
    assertTrue(missingConfigPathPins.status == 400, "pinned action reads require an expected config path")
    let initialPins = try request(
        port: port,
        method: "GET",
        path: pinnedActionsPath(configPath: configPath.path),
        headers: ["Authorization": authorization]
    )
    assertTrue(initialPins.status == 200, "authenticated pinned action read succeeds")
    assertTrue(try decode(EditorPinnedActionsResponse.self, initialPins).pins.isEmpty, "new configurations start with no pins")

    let pins: [EditorPinnedActionRef] = [
        EditorPinnedActionRef(group: .scriptsAS, name: "sayIt"),
        EditorPinnedActionRef(group: .inserts, name: "paste"),
        EditorPinnedActionRef(group: .urls, name: "open"),
        EditorPinnedActionRef(group: .shortcuts, name: "openNotes"),
        EditorPinnedActionRef(group: .scriptsShell, name: "notify")
    ]
    let pinBody = try encoded(EditorPinnedActionsRequest(configPath: configPath.path, pins: pins))
    let missingPinOrigin = try request(
        port: port,
        method: "PUT",
        path: "/api/config/pins",
        headers: ["Authorization": authorization, "Content-Type": "application/json"],
        body: pinBody
    )
    assertTrue(missingPinOrigin.status == 403, "pinned action writes require the editor origin")
    let malformedPins = try request(
        port: port,
        method: "PUT",
        path: "/api/config/pins",
        headers: pinHeaders,
        body: Data("{\"configPath\":\"\(configPath.path)\",\"pins\":[{\"group\":\"unknown\",\"name\":\"bad\"}]}".utf8)
    )
    assertTrue(malformedPins.status == 400, "pinned action writes reject unknown groups")
    let invalidPins = try request(
        port: port,
        method: "PUT",
        path: "/api/config/pins",
        headers: pinHeaders,
        body: Data("{\"configPath\":\"\(configPath.path)\",\"pins\":[{\"group\":\"inserts\",\"name\":\"   \"}]}".utf8)
    )
    assertTrue(invalidPins.status == 422, "pinned action writes reject blank names")
    let savedPins = try request(
        port: port,
        method: "PUT",
        path: "/api/config/pins",
        headers: pinHeaders,
        body: pinBody
    )
    assertTrue(savedPins.status == 200, "authenticated same-origin pin replacement succeeds")
    assertTrue(try decode(EditorPinnedActionsResponse.self, savedPins).pins == pins, "pin replacement preserves all groups and order")
    let loadedPins = try request(
        port: port,
        method: "GET",
        path: pinnedActionsPath(configPath: configPath.path),
        headers: ["Authorization": authorization]
    )
    assertTrue(try decode(EditorPinnedActionsResponse.self, loadedPins).pins == pins, "pinned action read returns the saved order")
    let configBytes = try Data(contentsOf: configPath)
    assertTrue(!String(decoding: configBytes, as: UTF8.self).contains("pinned"), "pinned actions stay outside the configuration file")

    // Exercise the explicit migration route against a separate legacy file so
    // the rest of this regression can continue to cover ordinary v3 edits.
    let legacyConfigPath = root.appendingPathComponent("legacy-config.json")
    try write(
        """
        {
          "configVersion": 2,
          "defaults": {
            "watch": "/tmp/macrowhisper-editor-server-legacy-watch",
            "autoUpdateConfig": false
          },
          "inserts": { "paste": { "action": ".autoPaste" } }
        }
        """,
        to: legacyConfigPath
    )
    let legacyManager = ConfigurationManager(configPath: legacyConfigPath.path)
    let legacyServer = EditorServer(
        configManager: legacyManager,
        resourceResolver: EditorResourceResolver(roots: [resourceRoot]),
        preferredPort: 0
    )
    try legacyServer.start()
    defer { legacyServer.stop() }
    guard let legacyPort = legacyServer.port,
          let legacyBootstrapJSON = legacyServer.issueBootstrapPayloadJSON(),
          let legacyBootstrapData = legacyBootstrapJSON.data(using: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 14)
    }
    let legacyBootstrap = try JSONDecoder().decode(EditorBootstrapResponse.self, from: legacyBootstrapData)
    guard let legacyBootstrapToken = bootstrapToken(from: legacyBootstrap.bootstrapURL) else {
        throw NSError(domain: "EditorServerRegression", code: 15)
    }
    let legacySessionResponse = try request(
        port: legacyPort,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": legacyBootstrapToken]
    )
    assertTrue(legacySessionResponse.status == 200, "legacy server creates an authenticated session")
    let legacySession = try decode(EditorSessionResponse.self, legacySessionResponse)
    let legacyAuthorization = "Bearer \(legacySession.sessionToken)"
    let legacyOrigin = "http://127.0.0.1:\(legacyPort)"
    let legacyUpdateHeaders = [
        "Authorization": legacyAuthorization,
        "Origin": legacyOrigin,
        "Content-Type": "application/json"
    ]

    let legacyMethodResponse = try request(
        port: legacyPort,
        method: "GET",
        path: "/api/config/update",
        headers: legacyUpdateHeaders
    )
    assertTrue(legacyMethodResponse.status == 405, "configuration update requires POST")
    let legacyUnauthenticated = try request(
        port: legacyPort,
        method: "POST",
        path: "/api/config/update",
        headers: ["Origin": legacyOrigin, "Content-Type": "application/json"]
    )
    assertTrue(legacyUnauthenticated.status == 401, "configuration update requires bearer authentication")
    let legacyForeignOrigin = try request(
        port: legacyPort,
        method: "POST",
        path: "/api/config/update",
        headers: ["Authorization": legacyAuthorization, "Origin": "http://example.invalid", "Content-Type": "application/json"]
    )
    assertTrue(legacyForeignOrigin.status == 403, "configuration update rejects a foreign origin")
    let legacyMissingContentType = try request(
        port: legacyPort,
        method: "POST",
        path: "/api/config/update",
        headers: ["Authorization": legacyAuthorization, "Origin": legacyOrigin]
    )
    assertTrue(legacyMissingContentType.status == 415, "configuration update requires JSON content type")
    let legacyBodyResponse = try request(
        port: legacyPort,
        method: "POST",
        path: "/api/config/update",
        headers: legacyUpdateHeaders,
        body: Data("{}".utf8)
    )
    assertTrue(legacyBodyResponse.status == 400, "configuration update rejects a request body")
    let legacyMissingOrigin = try request(
        port: legacyPort,
        method: "POST",
        path: "/api/config/update",
        headers: ["Authorization": legacyAuthorization, "Content-Type": "application/json"]
    )
    assertTrue(legacyMissingOrigin.status == 403, "configuration update requires the editor origin")

    let legacyUpdateResponse = try request(
        port: legacyPort,
        method: "POST",
        path: "/api/config/update",
        headers: legacyUpdateHeaders
    )
    assertTrue(legacyUpdateResponse.status == 200, "authenticated same-origin update migrates the legacy configuration")
    let migratedLegacy = try decode(ConfigurationSnapshot.self, legacyUpdateResponse)
    assertTrue(migratedLegacy.config.configVersion == AppConfiguration.currentConfigVersion, "update response reports the current configuration version")
    assertTrue(!migratedLegacy.isLegacyOnDisk, "update response reports a writable nonlegacy snapshot")
    assertTrue(!migratedLegacy.config.defaults.autoUpdateConfig, "explicit update preserves autoUpdateConfig false")
    assertTrue(FileManager.default.fileExists(atPath: legacyConfigPath.path + ".backup.pre-v3"), "editor migration keeps a pre-v3 backup")
    assertTrue(!FileManager.default.fileExists(atPath: legacyConfigPath.path + ".macrowhisper-backup"), "editor migration creates no rolling backup")

    let revealHeaders = [
        "Authorization": authorization,
        "Origin": "http://127.0.0.1:\(port)"
    ]
    let unauthenticatedReveal = try request(
        port: port,
        method: "POST",
        path: "/api/config/reveal",
        headers: ["Origin": "http://127.0.0.1:\(port)"]
    )
    assertTrue(unauthenticatedReveal.status == 401, "configuration reveal requires bearer authentication")
    let foreignReveal = try request(
        port: port,
        method: "POST",
        path: "/api/config/reveal",
        headers: ["Authorization": authorization, "Origin": "http://example.invalid"]
    )
    assertTrue(foreignReveal.status == 403, "configuration reveal rejects a foreign origin")
    let clientPathReveal = try request(
        port: port,
        method: "POST",
        path: "/api/config/reveal",
        headers: revealHeaders,
        body: Data("{\"path\":\"/tmp/client-supplied-path\"}".utf8)
    )
    assertTrue(clientPathReveal.status == 400, "configuration reveal rejects client-supplied paths")
    assertTrue(configurationRevealer.paths.isEmpty, "rejected reveal does not invoke Finder")
    let revealResponse = try request(
        port: port,
        method: "POST",
        path: "/api/config/reveal",
        headers: revealHeaders
    )
    assertTrue(revealResponse.status == 200, "authenticated same-origin configuration reveal succeeds")
    let revealPayload = try decode(EditorConfigurationRevealResponse.self, revealResponse)
    assertTrue(revealPayload.success, "configuration reveal returns a stable success payload")
    assertTrue(configurationRevealer.paths == [configPath.path], "configuration reveal uses the manager's current selected path")
    configurationRevealer.setFailure(true)
    let failedReveal = try request(
        port: port,
        method: "POST",
        path: "/api/config/reveal",
        headers: revealHeaders
    )
    assertTrue(failedReveal.status == 500, "Finder failure returns an internal error")
    let revealError = try decode(EditorAPIErrorResponse.self, failedReveal)
    assertTrue(revealError.code == "revealFailed", "Finder failure uses a stable error code")
    assertTrue(!revealError.message.isEmpty, "Finder failure returns an error message")

    let pickerHeaders = [
        "Authorization": authorization,
        "Origin": "http://127.0.0.1:\(port)",
        "Content-Type": "application/json"
    ]
    let pickerBody = Data("{\"purpose\":\"watch\"}".utf8)
    let unauthenticatedPicker = try request(
        port: port,
        method: "POST",
        path: "/api/folder-picker",
        headers: ["Origin": "http://127.0.0.1:\(port)", "Content-Type": "application/json"],
        body: pickerBody
    )
    assertTrue(unauthenticatedPicker.status == 401, "folder picker requires bearer authentication")
    let foreignPicker = try request(
        port: port,
        method: "POST",
        path: "/api/folder-picker",
        headers: ["Authorization": authorization, "Origin": "http://example.invalid", "Content-Type": "application/json"],
        body: pickerBody
    )
    assertTrue(foreignPicker.status == 403, "folder picker rejects a foreign origin")
    let malformedPicker = try request(
        port: port,
        method: "POST",
        path: "/api/folder-picker",
        headers: pickerHeaders,
        body: Data("{\"purpose\":\"file\"}".utf8)
    )
    assertTrue(malformedPicker.status == 400, "folder picker rejects unsupported purposes")

    let pickerStart = try request(
        port: port,
        method: "POST",
        path: "/api/folder-picker",
        headers: pickerHeaders,
        body: pickerBody
    )
    assertTrue(pickerStart.status == 202, "folder picker starts without blocking the HTTP worker")
    let pendingPicker = try decode(EditorFolderPickerResponse.self, pickerStart)
    assertTrue(pendingPicker.status == "pending", "folder picker start returns a pending operation")
    assertTrue(directoryPicker.purposes == [.watch], "folder picker receives the requested purpose")
    let busyPicker = try request(
        port: port,
        method: "POST",
        path: "/api/folder-picker",
        headers: pickerHeaders,
        body: Data("{\"purpose\":\"moveTo\"}".utf8)
    )
    assertTrue(busyPicker.status == 409, "only one native folder picker can be active")
    let pendingStatus = try request(
        port: port,
        method: "GET",
        path: "/api/folder-picker/\(pendingPicker.operationID)",
        headers: ["Authorization": authorization]
    )
    assertTrue(try decode(EditorFolderPickerResponse.self, pendingStatus).status == "pending", "folder picker status can be polled")

    directoryPicker.complete(path: "~/Documents/superwhisper")
    let selectedStatus = try request(
        port: port,
        method: "GET",
        path: "/api/folder-picker/\(pendingPicker.operationID)",
        headers: ["Authorization": authorization]
    )
    let selectedPicker = try decode(EditorFolderPickerResponse.self, selectedStatus)
    assertTrue(selectedPicker.status == "selected" && selectedPicker.path == "~/Documents/superwhisper", "selected folder path is returned without filesystem access")

    let cancelledStart = try request(
        port: port,
        method: "POST",
        path: "/api/folder-picker",
        headers: pickerHeaders,
        body: Data("{\"purpose\":\"moveTo\"}".utf8)
    )
    let cancelledPicker = try decode(EditorFolderPickerResponse.self, cancelledStart)
    directoryPicker.complete(path: nil)
    let cancelledStatus = try request(
        port: port,
        method: "GET",
        path: "/api/folder-picker/\(cancelledPicker.operationID)",
        headers: ["Authorization": authorization]
    )
    assertTrue(try decode(EditorFolderPickerResponse.self, cancelledStatus).status == "cancelled", "cancelling the native picker is not an error")

    let editRequest = try encoded(EditorEditRequest(
        expectedRevision: snapshot.revision,
        edits: [ConfigurationEdit(
            path: ["defaults", "actionDelay"],
            operation: .set,
            value: .number(1.25)
        )]
    ))
    let commitResponse = try request(
        port: port,
        method: "POST",
        path: "/api/config/edits",
        headers: [
            "Authorization": authorization,
            "Origin": "http://127.0.0.1:\(port)",
            "Content-Type": "application/json"
        ],
        body: editRequest
    )
    assertTrue(commitResponse.status == 200, "authenticated JSON edit commits")
    let committed = try decode(ConfigurationSnapshot.self, commitResponse)
    assertTrue(committed.config.defaults.actionDelay == 1.25, "edit response contains committed configuration")
    assertTrue(!FileManager.default.fileExists(atPath: configPath.path + ".macrowhisper-backup"), "editor save creates no rolling backup")

    let staleResponse = try request(
        port: port,
        method: "POST",
        path: "/api/config/edits",
        headers: [
            "Authorization": authorization,
            "Origin": "http://127.0.0.1:\(port)",
            "Content-Type": "application/json"
        ],
        body: editRequest
    )
    assertTrue(staleResponse.status == 409, "stale revision returns conflict")
    let staleError = try decode(ConfigurationTransactionError.self, staleResponse)
    assertTrue(staleError.code == .staleRevision, "stale response preserves transaction error code")

    try runScriptActionEditingRegression(
        port: port,
        authorization: authorization,
        configPath: configPath
    )

    let foreignOriginResponse = try request(
        port: port,
        method: "POST",
        path: "/api/config/edits",
        headers: [
            "Authorization": authorization,
            "Origin": "http://example.invalid",
            "Content-Type": "application/json"
        ],
        body: editRequest
    )
    assertTrue(foreignOriginResponse.status == 403, "foreign mutation origin is rejected")

    let missingOriginResponse = try request(
        port: port,
        method: "POST",
        path: "/api/config/edits",
        headers: [
            "Authorization": authorization,
            "Content-Type": "application/json"
        ],
        body: editRequest
    )
    assertTrue(missingOriginResponse.status == 403, "mutation without an Origin is rejected")

    let badContentTypeResponse = try request(
        port: port,
        method: "POST",
        path: "/api/config/edits",
        headers: [
            "Authorization": authorization,
            "Origin": "http://127.0.0.1:\(port)",
            "Content-Type": "application/x-www-form-urlencoded"
        ],
        body: editRequest
    )
    assertTrue(badContentTypeResponse.status == 415, "non-JSON mutation content type is rejected")

    let badHostResponse = try request(
        port: port,
        method: "GET",
        path: "/api/config",
        headers: ["Host": "127.0.0.1:1", "Authorization": authorization]
    )
    assertTrue(badHostResponse.status == 400, "unexpected Host is rejected")

    let preflightResponse = try request(port: port, method: "OPTIONS", path: "/api/config")
    assertTrue(preflightResponse.status == 405, "cross-origin preflight is not enabled")

    let oversizedResponse = try request(
        port: port,
        method: "POST",
        path: "/api/session",
        headers: ["Content-Type": "application/json"],
        declaredContentLength: EditorServer.maxBodyBytes + 1
    )
    assertTrue(oversizedResponse.status == 413, "oversized request bodies are rejected before decoding")

    let traversalResponse = try request(
        port: port,
        method: "GET",
        path: "/assets/../outside.txt"
    )
    assertTrue(traversalResponse.status == 404, "path traversal cannot read outside resources")
    let symlinkResponse = try request(port: port, method: "GET", path: "/assets/leak.js")
    assertTrue(symlinkResponse.status == 404, "resource symlink escape is rejected")
    let indexResponse = try request(port: port, method: "GET", path: "/")
    assertTrue(indexResponse.status == 200, "static index resource is served")
    let assetResponse = try request(port: port, method: "GET", path: "/assets/app.js")
    assertTrue(assetResponse.status == 200, "static asset is served from the packaged assets directory")
    assertTrue(
        String(data: assetResponse.body, encoding: .utf8) == "console.log('editor')",
        "static asset response preserves its contents"
    )
    let missingAssetResponse = try request(port: port, method: "GET", path: "/assets/missing.js")
    assertTrue(missingAssetResponse.status == 404, "missing static resources fail clearly")

    try FileManager.default.removeItem(at: assetsRoot.appendingPathComponent("app.css"))
    assertTrue(
        server.bootstrapCLIResponse().contains("/assets/app.css"),
        "CLI reports a stylesheet removed after listener startup"
    )
    try write("body { color: black; }", to: assetsRoot.appendingPathComponent("app.css"))
    try FileManager.default.removeItem(at: assetsRoot.appendingPathComponent("app.js"))
    assertTrue(server.issueBootstrapPayloadJSON() == nil, "removed editor script cannot receive a fresh bootstrap link")
    assertTrue(
        server.bootstrapCLIResponse().contains("/assets/app.js"),
        "CLI reports an editor script removed after listener startup"
    )
    try write("console.log('editor')", to: assetsRoot.appendingPathComponent("app.js"))
    assertTrue(
        server.bootstrapCLIResponse().hasPrefix("{"),
        "restoring editor files allows a fresh bootstrap link without restarting automation"
    )

    let switchedConfigPath = root.appendingPathComponent("switched config.json")
    assertTrue(manager.switchConfigPath(to: switchedConfigPath.path), "test manager switches to a second configuration")
    let stalePinsRead = try request(
        port: port,
        method: "GET",
        path: pinnedActionsPath(configPath: configPath.path),
        headers: ["Authorization": authorization]
    )
    assertTrue(stalePinsRead.status == 409, "pinned action reads reject the previously selected config path")
    let stalePinsReadError = try decode(EditorAPIErrorResponse.self, stalePinsRead)
    assertTrue(stalePinsReadError.code == "configChanged", "stale pinned action reads return a stable configChanged code")

    let stalePinBody = try encoded(EditorPinnedActionsRequest(
        configPath: configPath.path,
        pins: [EditorPinnedActionRef(group: .inserts, name: "stale")]
    ))
    let stalePinsWrite = try request(
        port: port,
        method: "PUT",
        path: "/api/config/pins",
        headers: pinHeaders,
        body: stalePinBody
    )
    assertTrue(stalePinsWrite.status == 409, "pinned action writes reject a previous config path after selection changes")
    let stalePinsWriteError = try decode(EditorAPIErrorResponse.self, stalePinsWrite)
    assertTrue(stalePinsWriteError.code == "configChanged", "stale pinned action writes return a stable configChanged code")
    assertTrue(
        UserDefaultsManager.shared.getEditorPinnedActions(for: configPath.path) == pins,
        "stale pinned action writes leave the previous config's pins unchanged"
    )
    let switchedPins = try request(
        port: port,
        method: "GET",
        path: pinnedActionsPath(configPath: switchedConfigPath.path),
        headers: ["Authorization": authorization]
    )
    assertTrue(try decode(EditorPinnedActionsResponse.self, switchedPins).pins.isEmpty, "the newly selected config starts with no pins")

    server.stop()
    Thread.sleep(forTimeInterval: 0.05)
    try server.start()
    guard let restartedPort = server.port else { throw NSError(domain: "EditorServerRegression", code: 11) }
    let invalidatedSession = try request(
        port: restartedPort,
        method: "GET",
        path: "/api/config",
        headers: ["Authorization": authorization]
    )
    assertTrue(invalidatedSession.status == 401, "server restart invalidates bearer sessions")

    let shortLivedServer = EditorServer(
        configManager: manager,
        resourceResolver: EditorResourceResolver(roots: [resourceRoot]),
        preferredPort: 0,
        bootstrapLifetime: 0.01,
        sessionLifetime: 0.01
    )
    try shortLivedServer.start()
    defer { shortLivedServer.stop() }
    guard let shortPort = shortLivedServer.port,
          let shortBootstrapJSON = shortLivedServer.issueBootstrapPayloadJSON(),
          let shortBootstrapData = shortBootstrapJSON.data(using: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 12)
    }
    let shortBootstrap = try JSONDecoder().decode(EditorBootstrapResponse.self, from: shortBootstrapData)
    guard let shortToken = bootstrapToken(from: shortBootstrap.bootstrapURL) else {
        throw NSError(domain: "EditorServerRegression", code: 13)
    }
    Thread.sleep(forTimeInterval: 0.03)
    let expiredResponse = try request(
        port: shortPort,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": shortToken]
    )
    assertTrue(expiredResponse.status == 401, "expired bootstrap token is rejected")

    guard let currentPort = server.port else { throw NSError(domain: "EditorServerRegression", code: 27) }
    let unchangedPort = try server.changePreferredPort(to: currentPort)
    assertTrue(unchangedPort.actualPort == currentPort, "requesting the bound port does not move the listener")
    assertTrue(!unchangedPort.addressChanged, "requesting the bound port preserves the editor origin")
    assertTrue(server.preferredEditorPort == currentPort, "requesting the bound port updates the preference")

    guard let currentBootstrapJSON = server.issueBootstrapPayloadJSON(),
          let currentBootstrapData = currentBootstrapJSON.data(using: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 28)
    }
    let currentBootstrap = try JSONDecoder().decode(EditorBootstrapResponse.self, from: currentBootstrapData)
    guard let currentToken = bootstrapToken(from: currentBootstrap.bootstrapURL) else {
        throw NSError(domain: "EditorServerRegression", code: 29)
    }
    let currentSessionResponse = try request(
        port: currentPort,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": currentToken]
    )
    let currentSession = try decode(EditorSessionResponse.self, currentSessionResponse)

    let occupied = try occupyLoopbackPort()
    defer { close(occupied.socket) }
    let previousAddress = server.cleanAddress
    let fallbackChange = try server.changePreferredPort(to: occupied.port)
    assertTrue(fallbackChange.usedFallback, "an occupied preferred editor port uses an available fallback")
    assertTrue(fallbackChange.actualPort != occupied.port, "fallback reports the actual bound port")
    assertTrue(fallbackChange.previousAddress == previousAddress, "port change reports the previous clean address")
    assertTrue(fallbackChange.addressChanged, "moving to the fallback changes the editor origin")
    assertTrue(server.cleanAddress == fallbackChange.address, "server publishes the new clean address after rebind")
    assertTrue(
        try request(port: fallbackChange.actualPort, method: "GET", path: "/").status == 200,
        "fallback listener serves editor requests"
    )
    let oldSessionResponse = try request(
        port: fallbackChange.actualPort,
        method: "GET",
        path: "/api/config",
        headers: ["Authorization": "Bearer \(currentSession.sessionToken)"]
    )
    assertTrue(oldSessionResponse.status == 401, "port rebind invalidates sessions from the old origin")

    let stablePort = fallbackChange.actualPort
    let stableAddress = server.cleanAddress
    let partialRequestSocket = try openPartialEditorRequest(port: stablePort)
    Thread.sleep(forTimeInterval: 0.05)
    var drainTimedOut = false
    do {
        _ = try server.changePreferredPort(to: occupied.port)
    } catch {
        drainTimedOut = error.localizedDescription.contains("accepted editor requests")
    }
    assertTrue(drainTimedOut, "a port change rolls back when an accepted request does not drain")
    assertTrue(server.port == stablePort, "failed port rebind retains the old listener")
    assertTrue(server.cleanAddress == stableAddress, "failed port rebind retains the published address")
    assertTrue(canConnectToLoopback(port: stablePort), "old listener resumes accepting after drain rollback")
    close(partialRequestSocket)

    let partialWriteSocket = try openPartialEditorRequest(port: stablePort, writeRequest: true)
    Thread.sleep(forTimeInterval: 0.05)
    var writeDrainTimedOut = false
    do {
        _ = try server.changePreferredPort(to: occupied.port)
    } catch {
        writeDrainTimedOut = error.localizedDescription.contains("accepted editor requests")
    }
    assertTrue(writeDrainTimedOut, "a port change also rolls back while a mutation request is incomplete")
    assertTrue(server.port == stablePort, "in-flight mutation rollback retains the old editor listener")
    close(partialWriteSocket)

    let idleSessionServer = EditorServer(
        configManager: manager,
        resourceResolver: EditorResourceResolver(roots: [resourceRoot]),
        preferredPort: 0,
        sessionLifetime: 1
    )
    try idleSessionServer.start()
    defer { idleSessionServer.stop() }
    guard let idlePort = idleSessionServer.port,
          let idleBootstrapJSON = idleSessionServer.issueBootstrapPayloadJSON(),
          let idleBootstrapData = idleBootstrapJSON.data(using: .utf8) else {
        throw NSError(domain: "EditorServerRegression", code: 31)
    }
    let idleBootstrap = try JSONDecoder().decode(EditorBootstrapResponse.self, from: idleBootstrapData)
    guard let idleToken = bootstrapToken(from: idleBootstrap.bootstrapURL) else {
        throw NSError(domain: "EditorServerRegression", code: 32)
    }
    let idleSessionResponse = try request(
        port: idlePort,
        method: "POST",
        path: "/api/session",
        headers: ["X-Macrowhisper-Bootstrap": idleToken]
    )
    let idleSession = try decode(EditorSessionResponse.self, idleSessionResponse)
    let bearer = ["Authorization": "Bearer \(idleSession.sessionToken)"]
    Thread.sleep(forTimeInterval: 0.6)
    assertTrue(
        try request(port: idlePort, method: "GET", path: "/api/config", headers: bearer).status == 200,
        "an active editor session remains valid before its idle deadline"
    )
    Thread.sleep(forTimeInterval: 0.6)
    assertTrue(
        try request(port: idlePort, method: "GET", path: "/api/config", headers: bearer).status == 200,
        "authenticated activity extends the editor session past its initial deadline"
    )
    Thread.sleep(forTimeInterval: 1.2)
    assertTrue(
        try request(port: idlePort, method: "GET", path: "/api/config", headers: bearer).status == 401,
        "an idle editor session still expires"
    )

    try runEditorServerDisableRegression(resourceRoot: resourceRoot)
}

@main
struct EditorServerRegressionRunner {
    static func main() {
        do {
            try runEditorServerRegression()
        } catch {
            fail("editor server regression", details: error.localizedDescription)
        }
    }
}
