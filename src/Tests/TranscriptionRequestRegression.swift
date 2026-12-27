import Foundation

// Dependencies referenced by RecordingReferenceResolver.
struct TranscriptionTestDefaults { let watch: String }
struct TranscriptionTestConfiguration { let defaults: TranscriptionTestDefaults }
final class ConfigurationManager {
    let config = TranscriptionTestConfiguration(defaults: TranscriptionTestDefaults(watch: "/tmp"))
}
final class RecordingsFolderWatcher {
    func getMostRecentActiveRecordingPath() -> String? { nil }
}
func logWarning(_ message: String) {}

private func check(_ condition: Bool, _ label: String) {
    guard condition else {
        fputs("FAIL: \(label)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

private func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
    guard let left = try? FileManager.default.attributesOfItem(atPath: lhs.path)[.systemFileNumber] as? NSNumber,
          let right = try? FileManager.default.attributesOfItem(atPath: rhs.path)[.systemFileNumber] as? NSNumber else {
        return false
    }
    return left == right
}

@main
struct TranscriptionRequestRegressionRunner {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("transcription-request-\(UUID().uuidString)")
        let recordings = root.appendingPathComponent("recordings", isDirectory: true)
        try fm.createDirectory(at: recordings, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func folder(_ name: String, age: TimeInterval, files: [String: Data], kind: String? = nil) throws -> URL {
            let dir = recordings.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, data) in files {
                try data.write(to: dir.appendingPathComponent(name))
            }
            if let kind {
                let data = try JSONSerialization.data(withJSONObject: ["kind": kind])
                try data.write(to: dir.appendingPathComponent("meta.json"))
            }
            try fm.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000 + age)], ofItemAtPath: dir.path)
            return dir
        }
        let bytes = Data([1, 2, 3])
        let old = try folder("old", age: 10, files: ["output.wav": bytes])
        let latest = try folder("latest", age: 20, files: ["output.ogg": bytes, "output.wav": bytes, "clip.mp3": bytes])
        let meeting = try folder("meeting", age: 30, files: ["output.ogg": bytes], kind: " Meeting ")
        _ = try folder("empty", age: 40, files: ["output.ogg": Data()])
        let derivative = try folder("derivative", age: 5, files: ["clip.M4A": bytes])
        func resolve(_ selector: String?) throws -> URL {
            try TranscriptionRequest.resolve(selector, recordingsDirectory: recordings)
        }
        func fails(_ selector: String?) -> Bool { (try? resolve(selector)) == nil }

        check(try sameFile(resolve(nil), latest.appendingPathComponent("output.ogg")), "latest usable non-meeting recording prefers OGG")
        check(try sameFile(resolve("0"), latest.appendingPathComponent("output.ogg")), "index zero selects latest usable recording")
        check(try sameFile(resolve("1"), old.appendingPathComponent("output.wav")), "index skips empty folders and meetings")
        check(try sameFile(resolve("2"), derivative.appendingPathComponent("clip.M4A")), "supported derivative is a fallback")
        check(try sameFile(resolve("meeting"), meeting.appendingPathComponent("output.ogg")), "explicit meeting name is permitted")
        check(try sameFile(resolve(latest.path), latest.appendingPathComponent("output.ogg")), "explicit directory path resolves audio")
        check(try sameFile(resolve(derivative.appendingPathComponent("clip.M4A").path), derivative.appendingPathComponent("clip.M4A")), "explicit audio file resolves")
        check(fails("empty") && fails("missing") && fails("-1") && fails("99") && fails(""), "invalid explicit selectors fail without fallback")
        check(fails(old.appendingPathComponent("missing.wav").path), "missing explicit file fails")
        let textFile = old.appendingPathComponent("notes.txt")
        try bytes.write(to: textFile)
        check(fails(textFile.path), "unsupported explicit file fails")
        let numbered = try folder("0", age: 1, files: ["output.wav": bytes])
        check(try sameFile(resolve("0"), numbered.appendingPathComponent("output.wav")), "exact folder name takes precedence over numeric index")
        let zero = try folder("zero-output", age: 2, files: ["output.ogg": Data(), "output.wav": bytes])
        check(try sameFile(resolve(zero.path), zero.appendingPathComponent("output.wav")), "empty OGG falls back to WAV")
        let aiff = try folder("aiff", age: 3, files: ["voice.aiff": bytes])
        check(try sameFile(resolve(aiff.path), aiff.appendingPathComponent("voice.aiff")), "other macOS audio types are accepted")
        try Data("invalid json".utf8).write(to: aiff.appendingPathComponent("meta.json"))
        check(try sameFile(resolve("aiff"), aiff.appendingPathComponent("voice.aiff")), "malformed metadata does not prevent explicit audio selection")
        check(TranscriptionRequest.normalize("./audio/../clip.wav", currentDirectory: root.path) == root.appendingPathComponent("clip.wav").path, "relative paths use caller directory")
        check(TranscriptionRequest.normalize("recording-name", currentDirectory: root.path) == "recording-name", "bare names remain recording selectors")
        check(TranscriptionRequest.normalize("~/clip.wav", currentDirectory: root.path) == "~/clip.wav", "tilde paths are preserved for daemon expansion")

        let base = ["macrowhisper", "--transcribe"]
        check(try TranscriptionRequest.arguments(base, currentDirectory: root.path) == nil, "default request has no selector")
        check(try TranscriptionRequest.arguments(base + ["1"], currentDirectory: root.path) == ["selector": "1"], "index reaches daemon unchanged")
        for invalid in [[""], ["--run-auto"], ["-s"], ["-1"], ["folder", "extra"]] {
            do {
                _ = try TranscriptionRequest.arguments(base + invalid, currentDirectory: root.path)
                fatalError("accepted invalid arguments")
            } catch TranscriptionRequest.RequestError.invalidUsage { }
        }
        let broken = try folder("broken", age: 50, files: ["output.ogg": bytes, "meta.json": Data("{".utf8)])
        let brokenAudio = broken.appendingPathComponent("output.ogg")
        check(try sameFile(resolve(nil), brokenAudio), "malformed metadata does not disqualify recoverable audio")
        let initial = TranscriptionRequest.audioSnapshot(brokenAudio)
        check(initial != nil && initial == TranscriptionRequest.audioSnapshot(brokenAudio), "stable audio snapshot")
        try Data([1, 2, 3, 4]).write(to: brokenAudio)
        check(initial != TranscriptionRequest.audioSnapshot(brokenAudio), "growing audio is detected")
        try Data().write(to: brokenAudio)
        check(TranscriptionRequest.audioSnapshot(brokenAudio) == nil, "empty audio cannot be submitted")
        let starting = recordings.appendingPathComponent("starting")
        try fm.createDirectory(at: starting, withIntermediateDirectories: true)
        check(TranscriptionRequest.hasRecentAudio(in: starting), "brand new pending folder guarded before audio creation")

        let now = Date()
        let audio = old.appendingPathComponent("output.wav")
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-3)], ofItemAtPath: audio.path)
        check(!TranscriptionRequest.hasRecentAudio(in: old, now: now), "old audio is not recent")
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-1)], ofItemAtPath: audio.path)
        check(TranscriptionRequest.hasRecentAudio(in: old, now: now), "recently written audio is detected")
        let emptyAudio = recordings.appendingPathComponent("empty/output.ogg")
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: emptyAudio.path)
        check(TranscriptionRequest.hasRecentAudio(in: emptyAudio.deletingLastPathComponent(), now: now), "recent empty audio is detected")
    }
}
