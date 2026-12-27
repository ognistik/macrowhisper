import Foundation

/// All state belongs to the watcher's serial queue. SQLite work runs separately so
/// a slow database cannot hold up live metadata events or session cancellation.
final class RealtimeImportMonitor {
    typealias Outcome = SuperwhisperImportLookup.Outcome
    private let queue: DispatchQueue
    private let delays: [TimeInterval]
    private let lookup: (String) -> Outcome
    private var pending: [String: UUID] = [:]

    init(queue: DispatchQueue, delays: [TimeInterval] = [0.1, 0.3, 0.7, 1.5, 3, 6.4],
         lookup: @escaping (String) -> Outcome = SuperwhisperImportLookup.lookup(recordingPath:)) {
        self.queue = queue
        self.delays = delays
        self.lookup = lookup
    }

    func cancel(_ path: String) { pending.removeValue(forKey: path) }
    func cancelAll() { pending.removeAll() }

    /// Coalesce writes during a retry series. A later metadata event can start
    /// another series if the previous one expired while recording was ongoing.
    func check(_ path: String, completion: @escaping (Outcome, Int) -> Void) {
        guard pending[path] == nil, !delays.isEmpty else { return }
        let token = UUID()
        pending[path] = token
        schedule(path, token: token, attempt: 0, completion: completion)
    }

    private func schedule(_ path: String, token: UUID, attempt: Int, completion: @escaping (Outcome, Int) -> Void) {
        queue.asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
            guard let self, self.pending[path] == token else { return }
            DispatchQueue.global(qos: .utility).async { [weak self, lookup = self.lookup, queue = self.queue] in
                let outcome = lookup(path)
                queue.async { [weak self] in
                    guard let self, self.pending[path] == token else { return }
                    let count = attempt + 1
                    if outcome != .imported, outcome != .live, count < self.delays.count {
                        self.schedule(path, token: token, attempt: count, completion: completion)
                        return
                    }
                    self.pending.removeValue(forKey: path)
                    completion(outcome, count)
                }
            }
        }
    }
}
