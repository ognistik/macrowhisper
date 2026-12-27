import Foundation

private func require(_ value: Bool, _ label: String) {
    guard value else {
        fputs("FAIL: \(label)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

@main
struct RealtimeImportMonitorRegression {
    static func main() {
        typealias Outcome = SuperwhisperImportLookup.Outcome
        let queue = DispatchQueue(label: "test.watcher")
        let path = "/fixture/123"
        func check(_ sequence: [Outcome], expected: Outcome, label: String) {
            let done = DispatchSemaphore(value: 0)
            var outcomes = sequence
            let monitor = RealtimeImportMonitor(queue: queue, delays: [0, 0.01, 0.01]) { key in
                precondition(key == path && !outcomes.isEmpty)
                return outcomes.removeFirst()
            }
            queue.sync {
                monitor.check(path) { result, attempts in
                    dispatchPrecondition(condition: .onQueue(queue))
                    require(result == expected && attempts == sequence.count, label)
                    done.signal()
                }
                monitor.check(path) { _, _ in fatalError("duplicate check escaped coalescing") }
            }
            withExtendedLifetime(monitor) {
                require(done.wait(timeout: .now() + 2) == .success, "bounded completion")
            }
        }
        check([.missing, .unavailable("busy"), .imported], expected: .imported, label: "late row after lock")
        check([.missing, .missing, .missing], expected: .missing, label: "no row after final attempt")
        check([.live], expected: .live, label: "live row stops retries")
        check([.unavailable("schema"), .unavailable("schema"), .unavailable("schema")],
              expected: .unavailable("schema"), label: "schema failure stays conservative")

        for stopping in [false, true] {
            let began = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let returned = DispatchSemaphore(value: 0)
            let completion = DispatchSemaphore(value: 0)
            let monitor = RealtimeImportMonitor(queue: queue, delays: [0]) { _ in
                began.signal()
                release.wait()
                returned.signal()
                return .imported
            }
            queue.sync { monitor.check(path) { _, _ in completion.signal() } }
            require(began.wait(timeout: .now() + 2) == .success, "background lookup started")
            queue.sync {
                if stopping { monitor.cancelAll() } else { monitor.cancel(path) }
            }
            release.signal()
            require(returned.wait(timeout: .now() + 2) == .success, "lookup returned after cancellation")
            withExtendedLifetime(monitor) {
                require(completion.wait(timeout: .now() + 0.1) == .timedOut, "stale completion discarded")
            }
        }
    }
}
