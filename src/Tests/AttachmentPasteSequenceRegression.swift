import Foundation

private func expect<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    guard actual == expected else {
        fputs("FAIL: \(label)\nexpected: \(expected)\nactual:   \(actual)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

private final class SequenceHarness {
    let files: [URL]
    var count = 10
    var focused = true
    var failPublishAt: Int?
    var failPasteAt: Int?
    var loseFocusAfterPublishAt: Int?
    var loseOwnershipAfterPublishAt: Int?
    var events: [String] = []
    var delays: [TimeInterval] = []
    var pending: [() -> Void] = []
    var outcomes: [AttachmentPasteOutcome] = []
    private var publishIndex = 0
    private var pasteIndex = 0

    init(_ names: [String]) {
        files = names.map { URL(fileURLWithPath: "/tmp/\($0)") }
    }

    func start(
        interval: TimeInterval = 0,
        returnDelay: TimeInterval? = nil,
        incomplete: Bool = false,
        restore: Bool = true,
        restoreDelay: TimeInterval = 0.3
    ) {
        let request = AttachmentPasteRequest(
            changeCount: count,
            interval: interval,
            returnDelay: returnDelay,
            isStillFocused: { self.focused },
            postPaste: {
                let index = self.pasteIndex
                self.pasteIndex += 1
                self.events.append("paste")
                return self.failPasteAt != index
            },
            postReturn: {
                self.events.append("return")
                return true
            }
        )
        AttachmentPasteSequence(
            request: request,
            files: files,
            incomplete: incomplete,
            restore: restore,
            restoreDelay: restoreDelay,
            ownsClipboard: { self.count == $0 },
            publish: { file, expected in
                guard self.count == expected else { return nil }
                let index = self.publishIndex
                self.publishIndex += 1
                self.events.append("publish:\(file.lastPathComponent)")
                guard self.failPublishAt != index else { return nil }
                self.count += 1
                let newCount = self.count
                if self.loseFocusAfterPublishAt == index { self.focused = false }
                if self.loseOwnershipAfterPublishAt == index { self.count += 1 }
                return newCount
            },
            schedule: { delay, work in
                self.delays.append(delay)
                self.pending.append(work)
            },
            complete: { self.outcomes.append($0) }
        ).start()
    }

    func step() {
        guard !pending.isEmpty else {
            fputs("FAIL: no scheduled step\n", stderr)
            exit(1)
        }
        pending.removeFirst()()
    }

    func drain() {
        var limit = 100
        while !pending.isEmpty && limit > 0 {
            step()
            limit -= 1
        }
        expect(pending.count, 0, "sequence terminates")
        expect(outcomes.count, 1, "sequence completes exactly once")
    }
}

@main
struct AttachmentPasteSequenceRegressionRunner {
    static func main() {
        do {
            let run = SequenceHarness(["one.png"])
            run.start(returnDelay: 0.2)
            run.drain()
            expect(run.events, ["publish:one.png", "paste", "return"], "single attachment precedes Return")
            expect(run.delays, [0.05, 0.2, 0.3], "zero interval has a floor and Return precedes restoration")
            expect(run.outcomes, [.restore(expectedCount: 11)], "restores only the last owned count")
        }
        do {
            let run = SequenceHarness(["one", "two", "three"])
            run.start(interval: 0.12, returnDelay: 0)
            run.drain()
            expect(run.events, ["publish:one", "paste", "publish:two", "paste", "publish:three", "paste", "return"], "files paste in order before one Return")
            expect(run.delays, [0.12, 0.12, 0.12, 0.05, 0.3], "interval and Return delay are respected with a floor")
            expect(run.outcomes, [.restore(expectedCount: 13)], "tracks each clipboard publication")
        }
        do {
            let run = SequenceHarness(["one", "two"])
            run.start(incomplete: true)
            run.drain()
            expect(run.events, [], "incomplete attachments are never posted")
            expect(run.outcomes, [.handoff(run.files, expectedCount: 10)], "incomplete attachments are handed off")
        }
        do {
            let run = SequenceHarness(["one", "two"])
            run.start()
            run.step()
            run.focused = false
            run.drain()
            expect(run.events, ["publish:one", "paste"], "focus loss stops subsequent pastes")
            expect(run.outcomes, [.handoff(Array(run.files.dropFirst()), expectedCount: 11)], "only unposted files are handed off")
        }
        do {
            let run = SequenceHarness(["one"])
            run.start(returnDelay: 0.2)
            run.step()
            run.focused = false
            run.drain()
            expect(run.events, ["publish:one", "paste"], "focus loss prevents Return")
            expect(run.outcomes, [.restore(expectedCount: 11)], "owned clipboard can be restored after focus loss")
        }
        do {
            let run = SequenceHarness(["one", "two"])
            run.start()
            run.step()
            run.count += 1
            run.drain()
            expect(run.events, ["publish:one", "paste"], "ownership loss stops subsequent pastes")
            expect(run.outcomes, [.preserveClipboard], "never overwrites another clipboard owner")
        }
        do {
            let run = SequenceHarness(["one"])
            run.start(returnDelay: 0.2)
            run.step()
            run.count += 1
            run.drain()
            expect(run.events, ["publish:one", "paste"], "ownership loss prevents Return")
            expect(run.outcomes, [.preserveClipboard], "ownership loss before Return prevents restoration")
        }
        do {
            let run = SequenceHarness(["one", "two"])
            run.failPublishAt = 1
            run.start()
            run.drain()
            expect(run.events, ["publish:one", "paste", "publish:two"], "failed publication stops the sequence")
            expect(run.outcomes, [.handoff([run.files[1]], expectedCount: 11)], "failed publication hands off remaining files")
        }
        do {
            let run = SequenceHarness(["one", "two"])
            run.failPasteAt = 0
            run.start(returnDelay: 0)
            run.drain()
            expect(run.events, ["publish:one", "paste"], "failed dispatch prevents further events")
            expect(run.outcomes, [.handoff(run.files, expectedCount: 11)], "failed dispatch hands off the current file too")
        }
        do {
            let run = SequenceHarness(["one"])
            run.loseFocusAfterPublishAt = 0
            run.start()
            run.drain()
            expect(run.events, ["publish:one"], "focus is rechecked after publication")
            expect(run.outcomes, [.handoff(run.files, expectedCount: 11)], "published but unposted file is handed off")
        }
        do {
            let run = SequenceHarness(["one"])
            run.loseOwnershipAfterPublishAt = 0
            run.start()
            run.drain()
            expect(run.events, ["publish:one"], "ownership is rechecked after publication")
            expect(run.outcomes, [.preserveClipboard], "publication race preserves the new owner")
        }
        do {
            let run = SequenceHarness(["one"])
            run.start(restore: false)
            run.drain()
            expect(run.events, ["publish:one", "paste"], "no Return is sent when disabled")
            expect(run.outcomes, [.handoff(run.files, expectedCount: 11)], "disabled restoration leaves attachments for manual use")
        }
        do {
            let run = SequenceHarness([])
            run.start()
            run.drain()
            expect(run.events, [], "empty file list posts nothing")
            expect(run.outcomes, [.restore(expectedCount: 10)], "empty list can restore the original clipboard")
        }
    }
}
