import Foundation
import Darwin

/// The result of checking and connecting to a same-user Unix-domain socket.
/// Callers own and must close the descriptor returned by `connected`.
enum UnixSocketConnectionProbeResult {
    case connected(Int32)
    case missing
    case notOwnedSocket
    case inspectionFailed(Int32)
    case socketCreationFailed(Int32)
    case connectionFailed(Int32)
}

enum UnixSocketConnectionProbe {
    private static let unixPathMaximum = 104

    static func connect(path: String) -> UnixSocketConnectionProbeResult {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let error = errno
            return error == ENOENT ? .missing : .inspectionFailed(error)
        }

        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else {
            return .notOwnedSocket
        }
        guard path.utf8.count < unixPathMaximum else {
            return .inspectionFailed(ENAMETOOLONG)
        }

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            return .socketCreationFailed(errno)
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutablePointer(to: &address.sun_path.0) { pointer in
            path.withCString { strncpy(pointer, $0, unixPathMaximum - 1) }
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard result == 0 else {
            let error = errno
            close(descriptor)
            return .connectionFailed(error)
        }
        // Recheck the connected peer, not just the path. A different process
        // could replace the pathname between lstat and connect.
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(descriptor, &peerUID, &peerGID) == 0 else {
            let error = errno
            close(descriptor)
            return .inspectionFailed(error)
        }
        guard peerUID == getuid() else {
            close(descriptor)
            return .connectionFailed(EACCES)
        }
        return .connected(descriptor)
    }
}
