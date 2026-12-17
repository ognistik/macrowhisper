import Foundation

@main
struct ServiceRuntimeRegression {
    static func checkData(_ url: URL, _ expected: String) throws {
        let data = try Data(contentsOf: url)
        precondition(data == Data(expected.utf8))
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("Pass the path to a signed Macrowhisper executable.")
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("macrowhisper-runtime-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let bin = prefix.appendingPathComponent("bin", isDirectory: true)
        let shared = prefix.appendingPathComponent("share/macrowhisper", isDirectory: true)
        let editor = shared.appendingPathComponent("editor", isDirectory: true)
        let runtime = root.appendingPathComponent("managed/runtime", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: editor, withIntermediateDirectories: true)
        let source = bin.appendingPathComponent("macrowhisper")
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath(), to: source)
        try Data("schema-v1".utf8).write(to: shared.appendingPathComponent("macrowhisper-schema.json"))
        try Data("editor-v1".utf8).write(to: editor.appendingPathComponent("index.html"))

        let first = try ServiceRuntime.synchronize(from: source, at: runtime)
        precondition(first.changed && fm.isExecutableFile(atPath: first.url.path))
        let installedSchema = runtime.appendingPathComponent("share/macrowhisper/macrowhisper-schema.json")
        let installedEditor = runtime.appendingPathComponent("share/macrowhisper/editor/index.html")
        try checkData(installedSchema, "schema-v1")
        try checkData(installedEditor, "editor-v1")
        let repeated = try ServiceRuntime.synchronize(from: source, at: runtime)
        precondition(!repeated.changed)
        let samePath = try ServiceRuntime.synchronize(from: first.url, at: runtime)
        precondition(!samePath.changed)

        try Data("schema-v2".utf8).write(to: shared.appendingPathComponent("macrowhisper-schema.json"))
        let updated = try ServiceRuntime.synchronize(from: source, at: runtime)
        precondition(updated.changed)
        try checkData(installedSchema, "schema-v2")

        let badLink = editor.appendingPathComponent("link")
        try fm.createSymbolicLink(at: badLink, withDestinationURL: source)
        do {
            _ = try ServiceRuntime.synchronize(from: source, at: runtime)
            fatalError("An editor symlink should be rejected.")
        } catch {}
        try checkData(installedSchema, "schema-v2")
        try fm.removeItem(at: badLink)

        let unsigned = bin.appendingPathComponent("unsigned")
        try Data("unsigned".utf8).write(to: unsigned)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unsigned.path)
        do {
            _ = try ServiceRuntime.synchronize(from: unsigned, at: runtime)
            fatalError("An unsigned executable should be rejected.")
        } catch {}
        precondition(fm.isExecutableFile(atPath: first.url.path))

        let unmanaged = root.appendingPathComponent("unmanaged/runtime", isDirectory: true)
        try fm.createDirectory(at: unmanaged, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: unmanaged.appendingPathComponent("user-file"))
        do {
            try ServiceRuntime.remove(at: unmanaged)
            fatalError("An unmanaged directory should not be removed.")
        } catch {}
        precondition(fm.fileExists(atPath: unmanaged.appendingPathComponent("user-file").path))
        try ServiceRuntime.remove(at: runtime)
        precondition(!fm.fileExists(atPath: runtime.path))
        print("ServiceRuntime regression passed.")
    }
}
