import Foundation

/// Places clipboard labels into the final text using the recording's timed segments.
/// Returns nil when the timing or text alignment cannot be trusted.
struct ClipboardMarkerAlignment {
    private static let internalConnectors: Set<Character> = ["'", "’", "-", "‐", "‑", "@", ".", "_", "+"]

    private struct Token {
        let normalized: String
        let range: Range<String.Index>
    }

    private struct TimedWord {
        let normalized: String
        let start: Double
        let end: Double
        var midpoint: Double { (start + end) / 2 }
    }

    private static func normalizedWord(_ word: Substring) -> String {
        String(word)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‐", with: "-")
            .replacingOccurrences(of: "‑", with: "-")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func tokens(in text: String) -> [Token] {
        var result: [Token] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            // Keep contractions, hyphenated names, email addresses and decimal
            // numbers intact so an insertion cannot split their punctuation.
            let isInternalConnector = internalConnectors.contains(character) && start != nil &&
                next < text.endIndex && (text[next].isLetter || text[next].isNumber)
            let numericComma = character == "," && start != nil && text[text.index(before: index)].isNumber &&
                next < text.endIndex && text[next].isNumber
            if character.isLetter || character.isNumber || isInternalConnector || numericComma {
                if start == nil { start = index }
            } else if let wordStart = start {
                result.append(Token(
                    normalized: normalizedWord(text[wordStart..<index]),
                    range: wordStart..<index
                ))
                start = nil
            }
            index = next
        }
        if let wordStart = start {
            result.append(Token(
                normalized: normalizedWord(text[wordStart...]),
                range: wordStart..<text.endIndex
            ))
        }
        return result
    }

    private static func seconds(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        let seconds = number.doubleValue
        return seconds.isFinite ? seconds : nil
    }

    /// Aligns word boundaries with a bounded edit-distance calculation. Common
    /// prefixes and suffixes are removed first so unchanged long transcripts
    /// require only linear work.
    private static func boundaries(source: [String], target: [String]) -> [Int]? {
        let n = source.count
        let m = target.count
        guard n > 0, m > 0 else { return nil }

        var prefix = 0
        while prefix < min(n, m), source[prefix] == target[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(n, m) - prefix,
              source[n - suffix - 1] == target[m - suffix - 1] {
            suffix += 1
        }
        let a = n - prefix - suffix
        let b = m - prefix - suffix
        // A large rewritten passage has no trustworthy local correspondence.
        guard a == 0 || b == 0 || a <= 2_000_000 / b else { return nil }

        var mapping = Array(repeating: 0, count: n + 1)
        if prefix > 0 {
            for i in 0...prefix { mapping[i] = i }
        }

        // Directions are diagonal, source deletion, target insertion.
        var directions = Array(repeating: UInt8(0), count: (a + 1) * (b + 1))
        let width = b + 1
        var previous = Array(0...b).map { $0 * 2 }
        if b > 0 {
            for j in 1...b { directions[j] = 2 }
        }
        if a > 0 {
            for i in 1...a {
                var row = Array(repeating: 0, count: width)
                row[0] = i * 2
                directions[i * width] = 1
                if b > 0 {
                    for j in 1...b {
                        let diagonal = previous[j - 1] + (source[prefix + i - 1] == target[prefix + j - 1] ? 0 : 3)
                        let deletion = previous[j] + 2
                        let insertion = row[j - 1] + 2
                        if diagonal <= deletion && diagonal <= insertion {
                            row[j] = diagonal
                        } else if deletion <= insertion {
                            row[j] = deletion
                            directions[i * width + j] = 1
                        } else {
                            row[j] = insertion
                            directions[i * width + j] = 2
                        }
                    }
                }
                previous = row
            }
        }

        var steps: [UInt8] = []
        var i = a
        var j = b
        while i > 0 || j > 0 {
            let direction = directions[i * width + j]
            steps.append(direction)
            if direction != 2 { i -= 1 }
            if direction != 1 { j -= 1 }
        }
        i = prefix
        j = prefix
        var matches = prefix + suffix
        for direction in steps.reversed() {
            switch direction {
            case 0:
                if source[i] == target[j] { matches += 1 }
                i += 1
                j += 1
                mapping[i] = j
            case 1:
                i += 1
                mapping[i] = j
            default:
                j += 1
                mapping[i] = j
            }
        }
        // Most words in the output must have an exact counterpart. Extra
        // source words at either edge can be a removed voice trigger.
        guard matches > 0, Double(matches) / Double(m) >= 0.6 else { return nil }
        if suffix > 0 {
            for offset in 1...suffix { mapping[n - suffix + offset] = m - suffix + offset }
        }
        mapping[0] = 0
        mapping[n] = m
        return mapping
    }

    private let words: [TimedWord]
    private let duration: Double

    init?(segments: [[String: Any]], duration: Double) {
        guard duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        var words: [TimedWord] = []
        var previousStart = 0.0
        var previousEnd = 0.0
        var hasTimedWords = false
        for segment in segments {
            guard let content = segment["text"] as? String else { return nil }
            let segmentTokens = Self.tokens(in: content)
            if segmentTokens.isEmpty { continue }
            guard let start = Self.seconds(segment["start"]),
                  let end = Self.seconds(segment["end"]),
                  start >= 0, end >= start,
                  start >= previousStart, end >= previousEnd,
                  end <= duration + max(0.25, duration * 0.05) else { return nil }
            previousStart = start
            previousEnd = end
            hasTimedWords = hasTimedWords || end > start
            let totalWeight = segmentTokens.reduce(0) { $0 + $1.normalized.count }
            guard totalWeight > 0 else { return nil }
            var weight = 0
            for token in segmentTokens {
                let length = token.normalized.count
                let wordStart = start + (end - start) * Double(weight) / Double(totalWeight)
                weight += length
                let wordEnd = start + (end - start) * Double(weight) / Double(totalWeight)
                words.append(TimedWord(normalized: token.normalized, start: wordStart, end: wordEnd))
            }
        }
        guard hasTimedWords, !words.isEmpty,
              zip(words, words.dropFirst()).allSatisfy({ $0.midpoint <= $1.midpoint }) else { return nil }
        Self.repairCollapsedTimes(&words, duration: duration)
        Self.repairStretchedTimes(&words)
        self.words = words
    }

    private static func redistribute(_ words: inout [TimedWord], range: Range<Int>, start: Double, end: Double) {
        let step = (end - start) / Double(range.count)
        guard step >= 0.12 else { return }
        for index in range {
            let offset = Double(index - range.lowerBound)
            words[index] = TimedWord(normalized: words[index].normalized,
                                     start: start + offset * step,
                                     end: start + (offset + 1) * step)
        }
    }

    /// An unusually long word alone can be genuine. Only re-time it when
    /// several tightly packed words immediately follow it. Bound the estimate
    /// to the original phrase and leave excess time as a pause at its end.
    private static func repairStretchedTimes(_ words: inout [TimedWord]) {
        for first in words.indices {
            let start = words[first].start
            guard words[first].end - start >= 1.5,
                  first == 0 || words[first - 1].end <= start else { continue }
            var limit = first + 1
            while limit < words.count && limit <= first + 6 {
                let next = words[limit]
                guard next.end > next.start, next.end - words[limit - 1].end <= 0.35 else { break }
                limit += 1
            }
            let count = limit - first
            guard count >= 4 else { continue }
            let end = words[limit - 1].end
            guard end - words[first].end <= Double(count - 1) * 0.18 else { continue }
            redistribute(&words, range: first..<limit, start: start, end: min(end, start + Double(count) * 0.4))
        }
    }

    /// Some transcripts pin the last several words to one instant. Estimate
    /// only within a local gap, leaving the surrounding speech anchors intact.
    private static func repairCollapsedTimes(_ words: inout [TimedWord], duration: Double) {
        var cursor = 0
        var previousRunEnd = 0
        while cursor < words.count {
            let first = cursor
            let stamp = words[first].start
            cursor += 1
            guard stamp == words[first].end else { continue }
            while cursor < words.count && words[cursor].start == stamp && words[cursor].end == stamp {
                cursor += 1
            }
            let count = cursor - first
            guard count >= 3 else { continue }
            defer { previousRunEnd = cursor }

            // Estimate local pace from recent word intervals, excluding pauses.
            let recent = words[max(0, first - 16)..<first]
            let intervals = zip(recent, recent.dropFirst()).map { $1.end - $0.end }
                .filter { $0 >= 0.08 && $0 <= 0.8 }.sorted()
            let pace = intervals.isEmpty ? 0.3 : min(0.4, max(0.25, intervals[intervals.count / 2]))
            let limit = cursor < words.count ? min(duration, words[cursor].start) : duration
            var left = first
            var start = stamp
            var end = min(limit, stamp + pace * Double(count))

            // If the run hits the recording end, a few preceding words may
            // also be displaced. Only borrow time from a conspicuous gap or
            // stretched word, never from a continuous run of normal speech.
            if end - start < 0.12 * Double(count) {
                for candidate in stride(from: first, through: max(previousRunEnd, first - 4), by: -1) {
                    let anchor = candidate == 0 ? 0 : words[candidate - 1].end
                    let word = words[candidate]
                    let gap = word.start - anchor
                    let length = word.end - word.start
                    // Reach one word farther only for a clearly stretched word.
                    if first - candidate == 4 && length < 1.5 { continue }
                    guard max(gap, length) >= 0.6 else { continue }
                    let span = Double(cursor - candidate)
                    let earliest = gap >= 0.6 && first - candidate <= 3 ? anchor : max(anchor, word.start)
                    let proposed = max(earliest, stamp - span * pace * 1.25)
                    guard stamp - proposed >= 0.12 * span else { continue }
                    start = proposed
                    end = stamp
                    left = candidate
                    break
                }
            }
            redistribute(&words, range: left..<cursor, start: start, end: end)
        }
    }

    /// Extend the sentence preference only for a copy inside a timing outlier.
    /// Require a short, brisk ending and a measured pause before the next word.
    /// The end of the recording alone is not evidence of a sentence pause.
    private func hasAnomalousTiming(at seconds: Double, from source: Int, to boundary: Int) -> Bool {
        guard source > 0, boundary < words.count,
              words[boundary].start - words[boundary - 1].end >= 0.5,
              words[boundary - 1].end - seconds <= 2.25 else { return false }

        // Midpoint lookup can place the copy on either side of a stretched word.
        let previous = words[source - 1]
        let next = words[source]
        let tailStart: Int
        if previous.end <= seconds, seconds <= next.start, next.start - previous.end >= 1.5 {
            tailStart = source
        } else if next.start <= seconds, seconds <= next.end, next.end - next.start >= 1.5 {
            guard source + 1 < boundary, words[source + 1].start - next.end <= 0.35 else { return false }
            tailStart = source + 1
        } else if previous.start <= seconds, seconds <= previous.end, previous.end - previous.start >= 1.5 {
            guard next.start - previous.end <= 0.35 else { return false }
            tailStart = source
        } else {
            return false
        }

        let count = boundary - tailStart
        guard count >= 2,
              words[boundary - 1].end - words[tailStart].start <= Double(count) * 0.4 else { return false }
        for index in tailStart..<boundary {
            let word = words[index]
            guard word.end > word.start else { return false }
            if index > tailStart, word.start - words[index - 1].end > 0.35 { return false }
        }
        return true
    }

    func inserting(_ markers: [(seconds: Double, label: String)], into text: String) -> String? {
        guard !markers.isEmpty,
              markers.allSatisfy({ $0.seconds.isFinite && !$0.label.isEmpty }) else { return nil }
        let target = Self.tokens(in: text)
        guard let mapping = Self.boundaries(source: words.map(\.normalized), target: target.map(\.normalized))
        else { return nil }

        // Insert after trailing punctuation belonging to the preceding word.
        // Leave all existing whitespace and other formatting untouched.
        func insertionIndex(_ boundary: Int) -> String.Index {
            if boundary == 0 { return text.startIndex }
            if boundary == target.count { return text.endIndex }
            var index = target[boundary - 1].range.upperBound
            let trailing = ".,!?;:…)]}”’»›\"'"
            while index < target[boundary].range.lowerBound, trailing.contains(text[index]) {
                index = text.index(after: index)
            }
            return index
        }

        // A transcriber can assign a pause to one of the last few words
        // of a phrase. Only move forward across clearly aligned words.
        func preferredBoundary(from source: Int, at seconds: Double) -> Int {
            let original = mapping[source]
            guard original > 0, original < target.count else { return original }
            for offset in 0...min(4, words.count - source) {
                let boundary = mapping[source + offset]
                guard boundary == original + offset else { break }
                let start = target[boundary - 1].range.upperBound
                let limit = boundary == target.count ? text.endIndex : target[boundary].range.lowerBound
                let gap = text[start..<limit]
                if let mark = gap.first, ".,!?;:…".contains(mark) {
                    guard offset > 0 else { break }
                    let delay = words[source + offset - 1].end - seconds
                    if ".!?".contains(mark) {
                        if offset <= 3, delay <= 1.5 { return boundary }
                        if hasAnomalousTiming(at: seconds, from: source, to: source + offset) {
                            return boundary
                        }
                    }
                    if mark == ",", offset == 1, delay <= 0.5 { return boundary }
                    break
                }
                if boundary == target.count || gap.contains(where: { $0.isNewline }) { break }
            }
            return original
        }

        var insertions: [Int: [String]] = [:]
        var lastBoundary = 0
        for marker in markers.enumerated().sorted(by: {
            $0.element.seconds == $1.element.seconds ? $0.offset < $1.offset : $0.element.seconds < $1.element.seconds
        }).map(\.element) {
            let sourceBoundary: Int
            if marker.seconds <= 0 {
                sourceBoundary = 0
            } else if marker.seconds >= duration {
                sourceBoundary = words.count
            } else {
                // Binary search also puts events during a pause between words.
                var low = 0
                var high = words.count
                while low < high {
                    let mid = (low + high) / 2
                    if words[mid].midpoint <= marker.seconds { low = mid + 1 } else { high = mid }
                }
                sourceBoundary = low
            }
            // A later copy can fall just outside the anomalous interval.
            // Keep it behind any earlier copy already advanced to punctuation.
            lastBoundary = max(lastBoundary, preferredBoundary(from: sourceBoundary, at: marker.seconds))
            insertions[lastBoundary, default: []].append(marker.label)
        }

        var output = ""
        var cursor = text.startIndex
        for boundary in insertions.keys.sorted() {
            let index = insertionIndex(boundary)
            output += text[cursor..<index]
            let labels = insertions[boundary]!.joined(separator: " ")
            if let last = output.last, !last.isWhitespace { output += " " }
            output += labels
            if index < text.endIndex, !text[index].isWhitespace { output += " " }
            cursor = index
        }
        output += text[cursor...]
        return output
    }
}
