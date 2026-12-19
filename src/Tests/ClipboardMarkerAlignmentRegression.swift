import Foundation

@main
struct ClipboardMarkerAlignmentRegression {
    static func main() {
        func check(_ actual: String?, _ expected: String?, _ name: String) {
            guard actual == expected else {
                fputs("FAIL: \(name)\nExpected: \(String(describing: expected))\nActual: \(String(describing: actual))\n", stderr)
                exit(1)
            }
            print("PASS: \(name)")
        }

        func segment(_ text: String, _ start: Double, _ end: Double) -> [String: Any] {
            ["text": text, "start": start, "end": end]
        }
        func insert(_ times: [Double], _ text: String, _ segments: [[String: Any]], _ duration: Double = 10) -> String? {
            ClipboardMarkerAlignment(segments: segments, duration: duration)?.inserting(
                times.enumerated().map { (seconds: $0.element, label: "[copy\($0.offset + 1)]") },
                into: text
            )
        }

        let spaced = [segment("Hello,", 1, 2), segment("world!", 5, 6), segment("Again.", 8, 9)]
        check(insert([3], "Hello,  world!\nAgain.", spaced),
              "Hello, [copy1]  world!\nAgain.", "pause and punctuation preserve formatting")
        check(insert([9.9, -1, 3, 3, 11], "Hello, world! Again.", spaced),
              "[copy2] Hello, [copy3] [copy4] world! Again. [copy1] [copy5]",
              "markers sort chronologically with stable ties and edge clamping")

        let stripped = [
            segment("copy this", 0, 2), segment("The useful text.", 3, 7),
            segment("please now", 8, 10)
        ]
        check(insert([1, 4.5, 9], "The useful text.", stripped),
              "[copy1] The [copy2] useful text. [copy3]", "stripped trigger at both edges")

        let edited = [segment("The quick brown fox jumps.", 0, 5)]
        check(insert([2.7], "The quick red fox jumps.", edited),
              "The quick red [copy1] fox jumps.", "minor replacement")
        check(insert([2.7], "The QUICK, brown fox jumps.", edited),
              "The QUICK, brown [copy1] fox jumps.", "case and punctuation changes")
        check(insert([2.2], "Café déjà vu", [segment("cafe deja vu", 0, 3)]),
              "Café déjà [copy1] vu", "accent folding and word timing")
        check(insert([1.5], "Don’t stop now.", [segment("Don't stop now.", 0, 4)]),
              "Don’t [copy1] stop now.", "apostrophes stay within words")
        check(insert([2], "Jean-Luc works", [segment("Jean-Luc works", 0, 4)]),
              "Jean-Luc [copy1] works", "hyphenated names stay within words")
        check(insert([2.5], "a.b+tag@example.com works", [segment("a.b+tag@example.com works", 0, 4)]),
              "a.b+tag@example.com [copy1] works", "email addresses stay within words")
        check(insert([2], "3.14 works", [segment("3.14 works", 0, 4)]),
              "3.14 [copy1] works", "decimals stay within words")
        check(insert([2], "Completely unrelated output", edited), nil, "unrelated text rejected")
        check(insert([2], "Hello world", [["text": "Hello world", "start": 0]]), nil, "missing end rejected")
        check(insert([2], "Hello world", [segment("Hello", 4, 5), segment("world", 1, 2)]), nil, "reversed timing rejected")
        check(insert([2], "Hello world", [segment("Hello world", 0, 50)]), nil, "invalid duration rejected")
        check(insert([2], "Hello world", [segment("Hello", 0, 0), segment("world", 1, 1)]), nil, "all-zero timing rejected")
        check(insert([1], "Hello world", [segment("Hello", 0, 0), segment("world", 2, 3)]),
              "Hello [copy1] world", "some zero-length segments accepted")
        check(insert([2], "Hello world", [segment("Hello", 0, 3), segment("world", 2, 4)]),
              "Hello [copy1] world", "monotonic overlapping segments accepted")
        check(insert([.nan], "Hello world", [segment("Hello world", 0, 3)]), nil, "nonfinite marker rejected")
        check(insert([2], "Hello world", [], 10), nil, "empty segments rejected")
        check(insert([2], "Hello world", [segment("Hello world", 0, 3)], 0), nil, "invalid duration rejected")

        let long = (0..<4000).map { "word\($0)" }.joined(separator: " ")
        check(insert([0], long, [segment(long, 0, 10)]), "[copy1] " + long, "long unchanged transcript")
    }
}
