import Foundation

/// A watcher-only value. Keep image data and the original pasteboard out of
/// placeholder processing, and never change the transcript used for routing.
struct ClipboardMarkerPlan {
    static let key = "_mwClipboardMarkerPlan"
    static let strippedLLMKey = "_mwStrippedLLM"
    typealias Event = (timestamp: Date, label: String, isContext: Bool)

    private let alignment: ClipboardMarkerAlignment
    private let events: [(seconds: Double, label: String, isContext: Bool)]

    init?(metadata: [String: Any], start: Date, events: [Event]) {
        guard !events.isEmpty,
              (metadata["llmResult"] as? String ?? "").isEmpty,
              metadata[Self.strippedLLMKey] as? Bool != true,
              (metadata["kind"] as? String ?? "dictation") == "dictation",
              let segments = metadata["segments"] as? [[String: Any]], !segments.isEmpty,
              let milliseconds = (metadata["duration"] as? NSNumber)?.doubleValue,
              let alignment = ClipboardMarkerAlignment(segments: segments, duration: milliseconds / 1000)
        else { return nil }
        self.alignment = alignment
        self.events = events.map { ($0.timestamp.timeIntervalSince(start), $0.label, $0.isContext) }
    }

    var hasContext: Bool { events.contains(where: { $0.isContext }) }

    func render(_ text: String, contextBlocks: [String] = []) -> String {
        let selected = events.compactMap { event -> (seconds: Double, label: String)? in
            if event.isContext {
                let tag = event.label.dropFirst().dropLast()
                guard contextBlocks.contains(where: {
                    $0.contains("<\(tag)>") && $0.contains("</\(tag)>")
                }) else { return nil }
            }
            return (event.seconds, event.label)
        }
        guard !selected.isEmpty, !text.isEmpty else { return text }
        return alignment.inserting(selected, into: text) ?? text
    }
}
