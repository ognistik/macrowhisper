import ApplicationServices
import Foundation

/// An optional second source of cursor context for web editors. Marker positions
/// are opaque, and the selection can belong to the entire page. Ask the provider
/// to order them and prove containment before requesting any strings.
enum SmartInsertTextMarkers {
    struct Context {
        let before: String
        let after: String
        let hasSelection: Bool

        /// A valid but truncated AXValue can look like a genuine field edge.
        /// Require the known side to agree and never replace an interior read.
        func fillsGap(in value: String, selection: CFRange) -> Bool {
            guard !hasSelection, selection.length == 0 else { return false }
            if value.isEmpty { return !before.isEmpty || !after.isEmpty }
            guard !before.isEmpty, !after.isEmpty else { return false }
            if selection.location == 0 {
                return zip(value.prefix(16), after).allSatisfy(==)
            }
            if selection.location == value.utf16.count {
                return zip(value.suffix(16).reversed(), before.reversed()).allSatisfy(==)
            }
            return false
        }
    }

    typealias Query = (AXUIElement, String, CFTypeRef?, Float) throws -> CFTypeRef?
    private enum ReadError: Error { case unavailable }

    private static func queryAX(
        _ element: AXUIElement, _ name: String, _ argument: CFTypeRef?, _ timeout: Float
    ) throws -> CFTypeRef? {
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { throw ReadError.unavailable }
        defer { AXUIElementSetMessagingTimeout(element, 0) }
        var result: CFTypeRef?
        let error: AXError
        if let argument {
            error = AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &result)
        } else {
            error = AXUIElementCopyAttributeValue(element, name as CFString, &result)
        }
        switch error {
        case .success: return result
        case .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported: return nil
        default:
            // Some providers report generic failure for unsupported marker queries.
            // Never treat a failed security check or a stale element as unsupported.
            if name == "AXSubrole" || error == .invalidUIElement || error == .cannotComplete {
                throw ReadError.unavailable
            }
            return nil
        }
    }

    static func read(from field: AXUIElement, query: Query = queryAX) -> Context? {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.030
        var provider = field
        var failed = false
        func get(_ name: String, _ argument: CFTypeRef? = nil) -> CFTypeRef? {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard !failed, remaining > 0 else { return nil }
            do {
                return try query(provider, name, argument, Float(min(0.025, remaining)))
            } catch {
                failed = true
                return nil
            }
        }

        func range(_ name: String, _ argument: CFTypeRef? = nil) -> AXTextMarkerRange? {
            guard let value = get(name, argument),
                  CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
            return (value as! AXTextMarkerRange)
        }

        if let subrole = get("AXSubrole") {
            guard let name = subrole as? String, name != "AXSecureTextField" else { return nil }
        }
        var selection = range("AXSelectedTextMarkerRange")
        if selection == nil {
            // WebKit can expose the selection only on the enclosing web area.
            for _ in 0..<8 {
                guard let parent = get("AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                    return nil
                }
                provider = parent as! AXUIElement
                guard let role = get("AXRole") as? String else { return nil }
                if role == "AXWebArea" {
                    selection = range("AXSelectedTextMarkerRange")
                    break
                }
                if role == "AXWindow" || role == "AXApplication" { return nil }
            }
        }
        guard let selection, let bounds = range("AXTextMarkerRangeForUIElement", field) else { return nil }
        let first = AXTextMarkerRangeCopyStartMarker(bounds)
        let last = AXTextMarkerRangeCopyEndMarker(bounds)
        let anchor = AXTextMarkerRangeCopyStartMarker(selection)
        let focus = AXTextMarkerRangeCopyEndMarker(selection)

        // AXIndexForTextMarker can be node-relative in older Chromium builds.
        func ordered(_ a: AXTextMarker, _ b: AXTextMarker) -> Bool? {
            if CFEqual(a, b) { return true }
            guard let pair = range("AXTextMarkerRangeForUnorderedTextMarkers", [a, b] as CFArray) else {
                return nil
            }
            let start = AXTextMarkerRangeCopyStartMarker(pair)
            let end = AXTextMarkerRangeCopyEndMarker(pair)
            if CFEqual(start, a) && CFEqual(end, b) { return true }
            if CFEqual(start, b) && CFEqual(end, a) { return false }
            return nil
        }

        guard let forward = ordered(anchor, focus) else { return nil }
        let start = forward ? anchor : focus
        let end = forward ? focus : anchor
        guard ordered(first, start) == true, ordered(end, last) == true else { return nil }

        let collapsed = CFEqual(start, end)
        let paragraph = "AXParagraphTextMarkerRangeForTextMarker"
        let leftScope = range(paragraph, start)
        let rightScope = collapsed ? leftScope : range(paragraph, end)

        func side(left: Bool, scope: AXTextMarkerRange?) -> String? {
            let caret = left ? start : end
            let limit = left ? first : last
            if CFEqual(caret, limit) { return "" }

            func text(_ candidate: AXTextMarkerRange) -> String? {
                let outer = left ? AXTextMarkerRangeCopyStartMarker(candidate)
                                 : AXTextMarkerRangeCopyEndMarker(candidate)
                let a = left ? outer : caret
                let b = left ? caret : outer
                guard !CFEqual(a, b), ordered(a, b) == true,
                      (left ? ordered(first, a) : ordered(b, last)) == true else { return nil }
                let part = AXTextMarkerRangeCreate(nil, a, b)
                guard let raw = get("AXStringForTextMarkerRange", part) as? String, !raw.isEmpty else {
                    return nil
                }
                // A real line break stops continuation even when a directional
                // query spans it. Keep horizontal spaces, including NBSP.
                let window = left ? raw.suffix(64) : raw.prefix(64)
                let visible = window.filter { $0 != "\u{200B}" && $0 != "\u{FEFF}" }
                guard !visible.isEmpty else { return nil }
                if left {
                    return String(visible.reversed().prefix(while: { !$0.isNewline }).reversed())
                }
                return String(visible.prefix(while: { !$0.isNewline }))
            }

            if let scope, let value = text(scope) { return value }
            // Chromium sometimes ends the enclosing paragraph at the caret.
            // Probe the complementary direction at the beginning of a paragraph too.
            let name = left ? "AXLeftLineTextMarkerRangeForTextMarker" : "AXRightLineTextMarkerRangeForTextMarker"
            guard let line = range(name, caret),
                  CFEqual(left ? AXTextMarkerRangeCopyEndMarker(line) : AXTextMarkerRangeCopyStartMarker(line),
                          caret) else { return nil }
            return text(line)
        }

        guard let before = side(left: true, scope: leftScope),
              let after = side(left: false, scope: rightScope),
              !before.isEmpty || !after.isEmpty,
              let current = range("AXSelectedTextMarkerRange"),
              CFEqual(AXTextMarkerRangeCopyStartMarker(current), anchor),
              CFEqual(AXTextMarkerRangeCopyEndMarker(current), focus),
              ProcessInfo.processInfo.systemUptime <= deadline else { return nil }
        return Context(before: before, after: after, hasSelection: !collapsed)
    }
}
