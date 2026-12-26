import ApplicationServices
import Foundation

// The fake AX server uses one-byte markers as UTF-16 offsets. All queries stay local.
private final class MarkerFixture {
    let field = AXUIElementCreateApplication(999_991)
    let webArea = AXUIElementCreateApplication(999_992)
    let text: NSString
    let bounds: Range<Int>
    let selection: (Int, Int)
    var paragraph: Range<Int>?
    var unavailable = Set<String>()
    var secure = false
    var hasSelection = true
    var useWebArea = true
    var stringRequests = 0
    var requestedRanges: [Range<Int>] = []
    var selectionReads = 0
    var movedSelection: (Int, Int)?

    init(_ text: String, bounds: Range<Int>, selection: (Int, Int), paragraph: Range<Int>? = nil) {
        self.text = text as NSString
        self.bounds = bounds
        self.selection = selection
        self.paragraph = paragraph
    }

    private func marker(_ offset: Int) -> AXTextMarker {
        let byte = UInt8(offset)
        return withUnsafePointer(to: byte) { AXTextMarkerCreate(nil, $0, 1) }
    }

    private func offset(_ marker: AXTextMarker) -> Int {
        Int(AXTextMarkerGetBytePtr(marker).pointee)
    }

    private func range(_ start: Int, _ end: Int) -> AXTextMarkerRange {
        AXTextMarkerRangeCreate(nil, marker(start), marker(end))
    }

    func query(_ element: AXUIElement, _ attribute: String, _ parameter: CFTypeRef?, _ timeout: Float) -> CFTypeRef? {
        precondition(timeout > 0 && timeout <= 0.025)
        if unavailable.contains(attribute) { return nil }
        switch attribute {
        case "AXSubrole":
            return secure ? "AXSecureTextField" as CFString : nil
        case "AXRole":
            return CFEqual(element, webArea) ? "AXWebArea" as CFString : "AXTextField" as CFString
        case "AXParent":
            return CFEqual(element, field) ? webArea : nil
        case "AXSelectedTextMarkerRange":
            guard hasSelection && CFEqual(element, useWebArea ? webArea : field) else { return nil }
            selectionReads += 1
            let current = selectionReads > 1 ? movedSelection ?? selection : selection
            return range(current.0, current.1)
        case "AXTextMarkerRangeForUIElement":
            guard let parameter, CFGetTypeID(parameter) == AXUIElementGetTypeID() else { return nil }
            return range(bounds.lowerBound, bounds.upperBound)
        case "AXTextMarkerRangeForUnorderedTextMarkers":
            guard let markers = parameter as? [AXTextMarker], markers.count == 2 else { return nil }
            let offsets = markers.map(offset).sorted()
            return range(offsets[0], offsets[1])
        case "AXParagraphTextMarkerRangeForTextMarker":
            guard let parameter, CFGetTypeID(parameter) == AXTextMarkerGetTypeID() else { return nil }
            let position = offset(parameter as! AXTextMarker)
            let paragraph = paragraph ?? bounds
            if paragraph.isEmpty { return range(position, position) }
            return range(paragraph.lowerBound, paragraph.upperBound)
        case "AXLeftLineTextMarkerRangeForTextMarker", "AXRightLineTextMarkerRangeForTextMarker":
            guard let parameter, CFGetTypeID(parameter) == AXTextMarkerGetTypeID() else { return nil }
            let position = offset(parameter as! AXTextMarker)
            guard bounds.lowerBound <= position, position <= bounds.upperBound else { return nil }
            var start = position
            var end = position
            while start > bounds.lowerBound && text.character(at: start - 1) != 10 { start -= 1 }
            while end < bounds.upperBound && text.character(at: end) != 10 { end += 1 }
            return attribute.hasPrefix("AXLeft") ? range(start, position) : range(position, end)
        case "AXStringForTextMarkerRange":
            stringRequests += 1
            guard let parameter, CFGetTypeID(parameter) == AXTextMarkerRangeGetTypeID() else { return nil }
            let markerRange = parameter as! AXTextMarkerRange
            let start = offset(AXTextMarkerRangeCopyStartMarker(markerRange))
            let end = offset(AXTextMarkerRangeCopyEndMarker(markerRange))
            guard start <= end, end <= text.length else { return nil }
            requestedRanges.append(start..<end)
            return text.substring(with: NSRange(location: start, length: end - start)) as CFString
        default:
            return nil
        }
    }

    func read() -> SmartInsertTextMarkers.Context? {
        SmartInsertTextMarkers.read(from: field, query: query)
    }
}

@main
struct SmartInsertTextMarkersRegression {
    static func main() {
        func check(_ condition: Bool, _ label: String) {
            guard condition else {
                fputs("FAIL: \(label)\n", stderr)
                exit(1)
            }
            print("PASS: \(label)")
        }
        func context(_ fixture: MarkerFixture, _ before: String, _ after: String, _ label: String) {
            let result = fixture.read()
            check(result?.before == before && result?.after == after, label)
        }

        let lines = "xx|alpha beta\ngamma delta|yy"
        let field = 3..<(lines.utf16.count - 3)
        let recovered = MarkerFixture(lines, bounds: field, selection: (8, 8), paragraph: 8..<8)
        context(recovered, "alpha", " beta", "empty paragraph recovers both line sides")
        let direct = MarkerFixture("We agree on this.", bounds: 0..<17, selection: (3, 3), paragraph: 0..<3)
        direct.useWebArea = false
        context(direct, "We ", "agree on this.", "right line recovers a paragraph ending at the caret")
        let markers = direct.read()!
        func fills(_ text: String, at offset: Int) -> Bool {
            markers.fillsGap(in: text, selection: CFRange(location: offset, length: 0))
        }
        check(fills("We ", at: 3), "truncated right side with matching left text")
        check(fills("agree on this.", at: 0), "truncated left side with matching right text")
        check(!fills("No ", at: 3) && !fills("elsewhere", at: 0), "contradictory context rejected")
        check(!fills("We agree on this.", at: 3), "complete interior context retained")
        check(fills("", at: 0), "empty reported value with usable marker context")
        let noOrder = MarkerFixture(lines, bounds: field, selection: (8, 8))
        noOrder.unavailable.insert("AXTextMarkerRangeForUnorderedTextMarkers")
        check(noOrder.read() == nil && noOrder.stringRequests == 0, "unverifiable field containment rejected")
        let longLine = MarkerFixture(String(repeating: "a", count: 160), bounds: 0..<160, selection: (80, 80))
        context(longLine, String(repeating: "a", count: 64), String(repeating: "a", count: 64),
                "context bounded to 64 characters per side")
        let newline = MarkerFixture("one\ntwo", bounds: 0..<7, selection: (3, 3))
        context(newline, "one", "", "hard break at the caret is not continued")
        let reversed = MarkerFixture(lines, bounds: field, selection: (12, 8))
        context(reversed, "alpha", "a", "reversed selection uses document order")
        check(recovered.read()?.hasSelection == false && reversed.read()?.hasSelection == true,
              "collapsed and noncollapsed selections are distinguished")

        let moved = MarkerFixture(lines, bounds: field, selection: (8, 8))
        moved.movedSelection = (9, 9)
        check(moved.read() == nil && moved.selectionReads == 2, "moving selection rejected")

        let missing = MarkerFixture(lines, bounds: field, selection: (8, 8), paragraph: 8..<8)
        missing.unavailable.insert("AXRightLineTextMarkerRangeForTextMarker")
        check(missing.read() == nil, "unproven missing right side is rejected")
        let missingLeft = MarkerFixture(lines, bounds: field, selection: (8, 8), paragraph: 8..<8)
        missingLeft.unavailable.insert("AXLeftLineTextMarkerRangeForTextMarker")
        check(missingLeft.read() == nil, "unproven missing left side is rejected")

        let outside = MarkerFixture(lines, bounds: field, selection: (1, 1))
        check(outside.read() == nil && outside.stringRequests == 0, "out-of-field selection rejected before reading text")
        let outsideEnd = MarkerFixture(lines, bounds: field, selection: (8, field.upperBound + 1))
        check(outsideEnd.read() == nil && outsideEnd.stringRequests == 0, "selection extending past field rejected")
        let broadScope = MarkerFixture(lines, bounds: field, selection: (8, 8), paragraph: 0..<lines.utf16.count)
        context(broadScope, "alpha", " beta", "out-of-field paragraph falls back to line")
        check(broadScope.requestedRanges.allSatisfy { $0.lowerBound >= field.lowerBound && $0.upperBound <= field.upperBound },
              "no text requested outside the field")
        let secure = MarkerFixture(lines, bounds: field, selection: (8, 8))
        secure.secure = true
        check(secure.read() == nil && secure.stringRequests == 0, "secure field rejected before reading text")
        var calls = 0
        let failedCheck = SmartInsertTextMarkers.read(from: secure.field) { _, _, _, _ in
            calls += 1
            throw CocoaError(.userCancelled)
        }
        check(failedCheck == nil && calls == 1, "failed subrole check aborts marker queries")
        calls = 0
        let delayed = SmartInsertTextMarkers.read(from: direct.field) { element, name, argument, timeout in
            calls += 1
            Thread.sleep(forTimeInterval: 0.035)
            return direct.query(element, name, argument, timeout)
        }
        check(delayed == nil && calls == 1, "no more AX calls after marker budget expires")
        let noSelection = MarkerFixture(lines, bounds: field, selection: (8, 8))
        noSelection.hasSelection = false
        check(noSelection.read() == nil, "missing selection rejected")

        let multiline = "xx|old\nleft right\nnext|yy"
        let multilineBounds = 3..<(multiline.utf16.count - 3)
        context(MarkerFixture(multiline, bounds: multilineBounds, selection: (11, 11)),
                "left", " right", "context stops at hard newlines")
        let unicode = "xx|a\u{200B}\u{FEFF}\u{00A0}b\u{200B}c|yy"
        context(MarkerFixture(unicode, bounds: 3..<(unicode.utf16.count - 3), selection: (8, 8)),
                "a\u{00A0}b", "c", "zero-width sentinels stripped and nonbreaking space preserved")

        let start = MarkerFixture(lines, bounds: field, selection: (field.lowerBound, field.lowerBound), paragraph: 3..<3)
        context(start, "", "alpha beta", "true field start allows an empty left side")
        let end = MarkerFixture(lines, bounds: field, selection: (field.upperBound, field.upperBound),
                                paragraph: field.upperBound..<field.upperBound)
        context(end, "gamma delta", "", "true field end allows an empty right side")
        let empty = MarkerFixture("xx||yy", bounds: 3..<3, selection: (3, 3), paragraph: 3..<3)
        check(empty.read() == nil, "both sides empty rejected")
    }
}
