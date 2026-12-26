import Foundation

struct MonitoredInsertResult {
    let succeeded: Bool
    var attachmentPaste: AttachmentPasteRequest? = nil

    static let success = MonitoredInsertResult(succeeded: true)
    static let failure = MonitoredInsertResult(succeeded: false)
}

/// The insertion fixes the destination and consumes any one-shot Return.
/// Delayed work must never look up a new target or consume a later Return.
struct AttachmentPasteRequest {
    let changeCount: Int
    let interval: TimeInterval
    let returnDelay: TimeInterval?
    let isStillFocused: () -> Bool
    let postPaste: () -> Bool
    let postReturn: () -> Bool
}

enum AttachmentPasteOutcome: Equatable {
    case preserveClipboard
    case restore(expectedCount: Int)
    case handoff([URL], expectedCount: Int)
}

/// Drive a single terminal insert on the main queue. Each scheduled step
/// checks ownership again, including after potentially slow Accessibility reads.
struct AttachmentPasteSequence {
    let request: AttachmentPasteRequest
    let files: [URL]
    let incomplete: Bool
    let restore: Bool
    let restoreDelay: TimeInterval
    let ownsClipboard: (Int) -> Bool
    let publish: (URL, Int) -> Int?
    let schedule: (TimeInterval, @escaping () -> Void) -> Void
    let complete: (AttachmentPasteOutcome) -> Void

    // Cmd+V is asynchronous. Even with the configurable delays at zero,
    // allow the receiver a short turn to read each clipboard value.
    private var interval: TimeInterval { max(0.05, request.interval) }

    func start() {
        schedule(interval) { paste(index: 0, expected: request.changeCount) }
    }

    private func paste(index: Int, expected: Int) {
        guard ownsClipboard(expected) else { return complete(.preserveClipboard) }
        guard !files.isEmpty, !incomplete, request.isStillFocused() else {
            return handoff(from: index, expected: expected)
        }
        guard let count = publish(files[index], expected) else {
            return handoff(from: index, expected: expected)
        }
        guard request.isStillFocused(), ownsClipboard(count), request.postPaste() else {
            return handoff(from: index, expected: count)
        }

        if index + 1 < files.count {
            schedule(interval) { paste(index: index + 1, expected: count) }
        } else if let delay = request.returnDelay {
            schedule(max(0.05, delay)) {
                guard ownsClipboard(count) else { return complete(.preserveClipboard) }
                if request.isStillFocused(), ownsClipboard(count) {
                    _ = request.postReturn()
                }
                finish(expected: count, delay: restoreDelay)
            }
        } else {
            finish(expected: count, delay: max(0.05, restoreDelay))
        }
    }

    private func handoff(from index: Int, expected: Int) {
        guard ownsClipboard(expected) else { return complete(.preserveClipboard) }
        if files.isEmpty {
            complete(restore ? .restore(expectedCount: expected) : .preserveClipboard)
        } else {
            complete(.handoff(Array(files.dropFirst(index)), expectedCount: expected))
        }
    }

    private func finish(expected: Int, delay: TimeInterval) {
        schedule(max(0, delay)) {
            guard ownsClipboard(expected) else { return complete(.preserveClipboard) }
            complete(restore ? .restore(expectedCount: expected) : .handoff(files, expectedCount: expected))
        }
    }
}
