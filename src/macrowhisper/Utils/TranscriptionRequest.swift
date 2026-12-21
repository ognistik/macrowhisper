import AppKit
import Foundation
import UniformTypeIdentifiers

enum TranscriptionRequest {
    enum RequestError: LocalizedError {
        case invalidUsage
        case emptySelector
        case invalidIndex(String)
        case notFound(String)
        case noAudio(String)
        case noRecordings
        case applicationNotFound
        case openFailed

        var errorDescription: String? {
            switch self {
            case .invalidUsage:
                return "Usage: macrowhisper --transcribe [index|folderName|folderPath|audioPath]"
            case .emptySelector:
                return "The transcription selector cannot be empty."
            case .invalidIndex(let index):
                return "Invalid recording index: \(index)."
            case .notFound(let path):
                return "Recording or audio file not found: \(path)."
            case .noAudio(let path):
                return "No supported nonempty audio file found at: \(path)."
            case .noRecordings:
                return "No recordings with supported nonempty audio were found."
            case .applicationNotFound:
                return "Superwhisper was not found."
            case .openFailed:
                return "Superwhisper could not open the audio file."
            }
        }
    }

    private static let audioExtensions: Set<String> = ["ogg", "wav", "mp3", "m4a"]
    private static let recentAudioInterval: TimeInterval = 2

    private static func isAudioPath(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return audioExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .audio) == true
    }

    static func arguments(_ args: [String], currentDirectory: String) throws -> [String: String]? {
        guard (2...3).contains(args.count), args[1] == "--transcribe" else { throw RequestError.invalidUsage }
        guard args.count == 3 else { return nil }
        guard !args[2].isEmpty, !args[2].hasPrefix("-") else { throw RequestError.invalidUsage }
        return ["selector": normalize(args[2], currentDirectory: currentDirectory)]
    }

    /// Match the CLI's --meta convention, preserving bare recording names and
    /// resolving relative paths against the caller's working directory.
    static func normalize(_ selector: String, currentDirectory: String) -> String {
        guard isPath(selector), !selector.hasPrefix("/"), !selector.hasPrefix("~") else {
            return selector
        }
        return URL(fileURLWithPath: currentDirectory, isDirectory: true)
            .appendingPathComponent(selector).standardizedFileURL.path
    }

    private static func isPath(_ selector: String) -> Bool {
        selector.contains("/") || selector.hasPrefix("~") || selector.hasPrefix(".")
    }

    private static func isUsableAudio(_ url: URL) -> Bool {
        guard isAudioPath(url),
              let values = try? url.resolvingSymlinksInPath().resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey]
              ) else { return false }
        return values.isRegularFile == true && (values.fileSize ?? 0) > 0
    }

    private static func audio(in directory: URL) -> URL? {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return nil }
        let usable = contents.filter(isUsableAudio).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for name in ["output.ogg", "output.wav"] {
            if let original = usable.first(where: { $0.lastPathComponent.lowercased() == name }) {
                return original
            }
        }
        return usable.first
    }

    struct AudioSnapshot: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
    }

    static func audioSnapshot(_ audio: URL) -> AudioSnapshot? {
        var info = stat()
        guard stat(audio.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            return nil
        }
        return AudioSnapshot(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                             modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec)
    }

    /// A recently modified audio file may still be written by Superwhisper.
    /// Include empty files because a recording can create them before writing.
    static func hasRecentAudio(in directory: URL, now: Date = Date()) -> Bool {
        // A new session can briefly have a directory but no audio file yet.
        if let created = try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate,
           abs(now.timeIntervalSince(created)) < recentAudioInterval { return true }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return false }
        return contents.contains { file in
            guard isAudioPath(file),
                  let values = try? file.resolvingSymlinksInPath().resourceValues(
                    forKeys: [.isRegularFileKey, .contentModificationDateKey]
                  ),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate else { return false }
            return abs(now.timeIntervalSince(modified)) < recentAudioInterval
        }
    }

    /// An explicit selector can identify a folder or audio file, including a
    /// meeting. Implicit and indexed selection considers only usable dictations.
    static func resolve(_ selector: String?, recordingsDirectory: URL) throws -> URL {
        guard let selector else {
            return try indexedAudio(0, in: recordingsDirectory, selector: nil)
        }
        guard !selector.isEmpty else { throw RequestError.emptySelector }
        guard !selector.contains("\0") else { throw RequestError.notFound(selector) }

        if isPath(selector) {
            let path = (selector as NSString).expandingTildeInPath
            return try resolveExplicit(URL(fileURLWithPath: path).standardizedFileURL)
        }

        let named = recordingsDirectory.appendingPathComponent(selector)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: named.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return try resolveExplicit(named)
        }

        if selector.allSatisfy(\.isNumber) {
            guard let index = Int(selector), index >= 0 else { throw RequestError.invalidIndex(selector) }
            return try indexedAudio(index, in: recordingsDirectory, selector: selector)
        }
        throw RequestError.notFound(selector)
    }

    private static func indexedAudio(_ index: Int, in directory: URL, selector: String?) throws -> URL {
        var current = 0
        let folders = sortedRecordingDirectories(in: directory)
        if index >= folders.count, let selector { throw RequestError.invalidIndex(selector) }
        for recording in folders {
            guard !isMeetingRecording(at: recording.path), let file = audio(in: recording) else { continue }
            if current == index { return file }
            current += 1
        }
        if let selector { throw RequestError.invalidIndex(selector) }
        throw RequestError.noRecordings
    }

    private static func resolveExplicit(_ url: URL) throws -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw RequestError.notFound(url.path)
        }
        if isDirectory.boolValue {
            guard let file = audio(in: url) else { throw RequestError.noAudio(url.path) }
            return file
        }
        guard isUsableAudio(url) else { throw RequestError.noAudio(url.path) }
        return url
    }

    /// Ask Launch Services to open the file in Superwhisper without activating it.
    static func open(_ url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.main.async {
            let workspace = NSWorkspace.shared
            guard let application = workspace.urlForApplication(withBundleIdentifier: "com.superduper.superwhisper") else {
                completion(.failure(RequestError.applicationNotFound))
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            workspace.open([url], withApplicationAt: application, configuration: configuration) { app, error in
                let result: Result<Void, Error>
                if let error {
                    result = .failure(error)
                } else if app == nil {
                    result = .failure(RequestError.openFailed)
                } else {
                    result = .success(())
                }
                DispatchQueue.main.async { completion(result) }
            }
        }
    }
}
