import Foundation
import Darwin

private func assertTrue(_ condition: Bool, _ label: String) {
    guard condition else {
        fputs("FAIL: \(label)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

private func makeTemporaryDirectory() throws -> URL {
    let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
        .appendingPathComponent("mwsp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func makeUnixSocket(at path: String, listen: Bool) throws -> Int32 {
    guard path.utf8.count < 104 else {
        throw NSError(domain: "UnixSocketConnectionProbeRegression", code: 4, userInfo: [NSLocalizedDescriptionKey: "temporary Unix socket path is too long"])
    }
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw NSError(domain: "UnixSocketConnectionProbeRegression", code: 1) }

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    _ = withUnsafeMutablePointer(to: &address.sun_path.0) { pointer in
        path.withCString { strncpy(pointer, $0, 103) }
    }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else {
        let error = errno
        close(descriptor)
        throw NSError(
            domain: "UnixSocketConnectionProbeRegression",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "bind failed with errno \(error)"]
        )
    }
    if listen && Darwin.listen(descriptor, 1) != 0 {
        let error = errno
        close(descriptor)
        throw NSError(
            domain: "UnixSocketConnectionProbeRegression",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "listen failed with errno \(error)"]
        )
    }
    return descriptor
}

private func runUnixSocketConnectionProbeRegression() throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let missingPath = root.appendingPathComponent("missing.sock").path
    if case .missing = UnixSocketConnectionProbe.connect(path: missingPath) {
        assertTrue(true, "missing socket path is classified as stopped")
    } else {
        assertTrue(false, "missing socket path is classified as stopped")
    }

    let regularFilePath = root.appendingPathComponent("regular-file.sock").path
    try Data("not a socket".utf8).write(to: URL(fileURLWithPath: regularFilePath))
    if case .notOwnedSocket = UnixSocketConnectionProbe.connect(path: regularFilePath) {
        assertTrue(true, "non-socket endpoint is rejected as ambiguous")
    } else {
        assertTrue(false, "non-socket endpoint is rejected as ambiguous")
    }

    let stalePath = root.appendingPathComponent("stale.sock").path
    let staleSocket = try makeUnixSocket(at: stalePath, listen: false)
    close(staleSocket)
    if case .connectionFailed(let code) = UnixSocketConnectionProbe.connect(path: stalePath) {
        assertTrue(code == ECONNREFUSED, "owned stale socket reports ECONNREFUSED")
    } else {
        assertTrue(false, "owned stale socket reports ECONNREFUSED")
    }

    let livePath = root.appendingPathComponent("live.sock").path
    let liveSocket = try makeUnixSocket(at: livePath, listen: true)
    defer { close(liveSocket) }
    if case .connected(let clientSocket) = UnixSocketConnectionProbe.connect(path: livePath) {
        assertTrue(true, "live owned socket accepts a connection")
        close(clientSocket)
    } else {
        assertTrue(false, "live owned socket accepts a connection")
    }
}

@main
struct UnixSocketConnectionProbeRegressionRunner {
    static func main() {
        do {
            try runUnixSocketConnectionProbeRegression()
        } catch {
            fputs("FAIL: Unix socket connection probe regression: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
