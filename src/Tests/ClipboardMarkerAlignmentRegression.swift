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

        let copySentence = [
            segment("I will do", 14, 15.7), segment("a", 16.77, 16.83),
            segment("copy.", 16.87, 17.15)
        ]
        check(insert([15.855], "I will do a copy.", copySentence, 20),
              "I will do a copy. [copy1]", "copy advances to nearby sentence end")
        let timingSentence = [
            segment("timing", 17.3, 17.9), segment("matches", 18.01, 19.565),
            segment("or", 19.625, 19.705), segment("not.", 19.745, 19.945)
        ]
        check(insert([18.771], "timing matches or not.", timingSentence, 21),
              "timing matches or not. [copy1]", "sentence end three words ahead")

        let tooMany = [segment("Start", 0, 1), segment("one two three four!", 1.1, 2.3)]
        check(insert([1.05], "Start one two three four!", tooMany),
              "Start [copy1] one two three four!", "sentence end beyond three words")
        let tooLate = [segment("Start", 0, 1), segment("finish?", 1.1, 2.7)]
        check(insert([1.05], "Start finish?", tooLate),
              "Start [copy1] finish?", "sentence end beyond time limit")
        let comma = [segment("Wait", 0, 1), segment("please,", 1.1, 1.5), segment("then go.", 2, 3)]
        check(insert([1.05], "Wait please, then go.", comma),
              "Wait please, [copy1] then go.", "nearby comma advances one word")
        let lateComma = [segment("Wait", 0, 1), segment("please,", 1.1, 1.7), segment("then go.", 2, 3)]
        check(insert([1.05], "Wait please, then go.", lateComma),
              "Wait [copy1] please, then go.", "comma beyond time limit")
        let distantComma = [segment("Wait", 0, 1), segment("just here,", 1.1, 1.5), segment("then go.", 2, 3)]
        check(insert([1.05], "Wait just here, then go.", distantComma),
              "Wait [copy1] just here, then go.", "comma beyond one word")
        let atComma = [segment("Wait,", 0, 1), segment("then", 1.2, 1.4), segment("go.", 1.5, 1.8)]
        check(insert([1.05], "Wait, then go.", atComma),
              "Wait, [copy1] then go.", "already at comma stays there")
        let atSentence = [segment("Wait!", 0, 1), segment("Go now?", 1.2, 1.6)]
        check(insert([1.05], "Wait! Go now?", atSentence),
              "Wait! [copy1] Go now?", "already at sentence end stays there")
        let numericComma = [segment("Pay", 0, 1), segment("1,000", 1.2, 1.6), segment("dollars.", 2, 3)]
        check(insert([1.1], "Pay 1,000 dollars.", numericComma),
              "Pay [copy1] 1,000 dollars.", "numeric comma is not a boundary")
        check(insert([2], "Completely unrelated output", edited), nil, "unrelated text rejected")
        check(insert([2], "Hello world", [["text": "Hello world", "start": 0]]), nil, "missing end rejected")
        check(insert([2], "Hello world", [segment("Hello", 4, 5), segment("world", 1, 2)]), nil, "reversed timing rejected")
        check(insert([2], "Hello world", [segment("Hello world", 0, 50)]), nil, "invalid duration rejected")
        check(insert([2], "Hello world", [segment("Hello", 0, 0), segment("world", 1, 1)]), nil, "all-zero timing rejected")
        check(insert([1], "Hello world", [segment("Hello", 0, 0), segment("world", 2, 3)]),
              "Hello [copy1] world", "some zero-length segments accepted")
        let isolated = [segment("one", 0, 1), segment("two", 2, 2), segment("three", 3, 4)]
        check(insert([1.75, 2.25], "one two three", isolated),
              "one [copy1] two [copy2] three", "isolated zero-length word retains its timestamp")

        // A recording can collapse a run of words to the last timestamp.
        // The preceding gap should absorb the run without moving markers before
        // the already spoken word "quick" or changing the transcript order.
        let collapsedWords = ["here", "another", "copy", "right", "now", "then", "i", "just", "copy"]
        let collapsed = [segment("go", 41.886, 41.906),
                         segment("quick", 44.481, 44.621),
                         segment("screenshot", 44.721, 45.125)] +
            collapsedWords.map { segment($0, 45.125, 45.125) }
        let collapsedText = (["go", "quick", "screenshot"] + collapsedWords).joined(separator: " ")
        let repaired = insert([43.248, 43.9, 44.4, 44.9], collapsedText, collapsed, 45.293)
        guard let repaired else {
            fputs("FAIL: collapsed word run rejected\n", stderr)
            exit(1)
        }
        let parts = repaired.split(separator: " ").map(String.init)
        let labels = (1...4).map { "[copy\($0)]" }
        let positions = labels.enumerated().compactMap { index, label in
            parts.firstIndex(of: label).map { $0 - index }
        }
        check(parts.filter { !labels.contains($0) }.joined(separator: " "), collapsedText,
              "collapsed run preserves words")
        check(positions.count == labels.count && positions == positions.sorted() &&
              positions[0] >= 2 && positions[3] < 12 && Set(positions).count == 4 ? "ok" : nil,
              "ok", "collapsed run places markers after quick in time order")
        let middle = [segment("start", 0, 0.9), segment("one two three", 1, 1), segment("finish", 2, 2.4)]
        check(insert([1.3, 1.6], "start one two three finish", middle, 3),
              "start one [copy1] two [copy2] three finish", "repair between two reliable anchors")

        // A stretched word followed by unusually short words can hide the
        // actual phrase boundary from a marker inside the stretched word.
        let stretched = [segment("something", 10.172, 12.537),
                         segment("and", 12.597, 12.657), segment("now", 12.677, 12.737),
                         segment("I", 12.817, 12.857), segment("will", 12.937, 13.057),
                         segment("copy.", 13.117, 13.377)]
        let stretchedText = "something and now I will copy."
        let stretchedResult = insert([11.409], stretchedText, stretched, 14)
        check(stretchedResult?.replacingOccurrences(of: " [copy1]", with: ""), stretchedText,
              "stretched word preserves transcript")
        check(stretchedResult, "something and now I will copy. [copy1]",
              "stretched word advances past compressed follower")

        let endingWords = ["I", "will", "copy", "now.", "There,", "I", "copied."]
        let stretchedEnding = [segment("better.", 20.135, 22.02), segment("I", 22.46, 22.48),
                               segment("don't", 22.56, 22.68), segment("know.", 22.7, 22.76)] +
            endingWords.map { segment($0, 23.045, 23.045) }
        let endingText = "better. I don't know. " + endingWords.joined(separator: " ")
        let endingResult = insert([20.851], endingText, stretchedEnding, 23.373)
        check(endingResult?.replacingOccurrences(of: " [copy1]", with: ""), endingText,
              "stretched ending preserves transcript")
        check(endingResult, "better. I don't know. [copy1] " + endingWords.joined(separator: " "),
              "stretched ending advances past know")

        let normalFollowers = [segment("something", 10.172, 12.537),
                               segment("and", 12.597, 12.957), segment("now", 13.05, 13.37),
                               segment("I", 13.5, 13.7), segment("will", 13.8, 14.1),
                               segment("copy.", 14.2, 14.6)]
        check(insert([11.409], stretchedText, normalFollowers, 15),
              "something [copy1] and now I will copy.", "long word with normal followers keeps timing")

        // Timings can assign a pause to an earlier word, or stretch a word
        // before a short sentence ending. The next pause confirms the end.
        let delayedSentences = [
            segment("Here", 4.255, 4.415), segment("is", 4.455, 4.515),
            segment("the", 6.920, 7.000), segment("first", 7.040, 7.219),
            segment("one.", 7.280, 7.420), segment("I", 8.180, 8.220),
            segment("just", 8.280, 8.440), segment("copied", 8.480, 8.740),
            segment("something,", 8.800, 9.100), segment("and", 9.160, 9.260),
            segment("now", 9.320, 9.500), segment("I", 9.600, 9.680),
            segment("will", 9.720, 9.920), segment("move", 9.980, 10.140),
            segment("ahead", 10.200, 10.560), segment("and", 10.580, 12.375),
            segment("copy", 12.435, 12.635), segment("something", 12.675, 12.955),
            segment("else.", 12.995, 13.215), segment("Let's", 13.935, 14.155),
            segment("see", 14.195, 14.195), segment("if", 14.195, 14.195),
            segment("it", 14.195, 14.195), segment("works.", 14.195, 14.195)
        ]
        let delayedText = "Here is the first one. I just copied something, and now I will move ahead and copy something else. Let's see if it works."
        check(insert([5.483, 11.133], delayedText, delayedSentences, 17.113),
              "Here is the first one. [copy1] I just copied something, and now I will move ahead and copy something else. [copy2] Let's see if it works.",
              "delayed words advance to sentence ends")
        check(insert([11.7], delayedText, delayedSentences, 17.113),
              "Here is the first one. I just copied something, and now I will move ahead and copy something else. [copy1] Let's see if it works.",
              "second half of stretched word advances to sentence end")

        let normalSentence = [segment("We", 0, 0.2), segment("copied", 0.3, 0.6),
                              segment("the", 0.65, 0.8), segment("first", 0.85, 1.05),
                              segment("one.", 1.1, 1.3), segment("Next", 2, 2.2)]
        check(insert([0.25], "We copied the first one. Next", normalSentence),
              "We [copy1] copied the first one. Next", "normal timing keeps three-word limit")

        let longGap = [segment("We", 0, 0.2), segment("copied", 2, 2.3),
                       segment("the", 2.35, 2.5), segment("first", 2.55, 2.75),
                       segment("one.", 2.8, 3), segment("Next", 3.7, 3.9)]
        check(insert([1.2, 2.05], "We copied the first one. Next", longGap),
              "We copied the first one. [copy1] [copy2] Next", "later copy cannot overtake an advanced marker")

        let noFollowing = [segment("We", 0, 0.2), segment("and", 0.3, 0.5),
                           segment("copy", 2.9, 3.1), segment("this", 3.15, 3.35), segment("now.", 3.4, 3.6)]
        check(insert([1.6], "We and copy this now.", noFollowing, 4),
              "We and [copy1] copy this now.", "no following speech does not confirm sentence end")

        let continuous = noFollowing + [segment("Then", 3.7, 3.9)]
        check(insert([1.6], "We and copy this now. Then", continuous, 4),
              "We and [copy1] copy this now. Then", "continuous speech keeps ordinary time limit")

        let distantSentence = [segment("We", 0, 0.2), segment("and", 0.3, 0.5),
                               segment("copy", 2.9, 3.1), segment("this", 3.15, 3.35),
                               segment("now.", 3.4, 3.6), segment("Then", 4.3, 4.5)]
        check(insert([0.9], "We and copy this now. Then", distantSentence, 5),
              "We and [copy1] copy this now. Then", "sentence end beyond 2.25 seconds stays put")

        let acrossComma = [segment("We", 0, 0.2), segment("and", 0.3, 0.5),
                           segment("copy,", 2.9, 3.1), segment("then", 3.15, 3.35),
                           segment("stop.", 3.4, 3.6), segment("Next", 4.3, 4.5)]
        check(insert([1.6], "We and copy, then stop. Next", acrossComma, 5),
              "We and [copy1] copy, then stop. Next", "sentence snapping does not cross a comma")

        let cramped = [segment("start", 0, 0.2), segment("one two three", 0.25, 0.25)]
        check(insert([0.23], "start one two three", cramped, 0.3),
              "start [copy1] one two three", "keep original timing when no plausible gap exists")
        check(insert([2], "Hello world", [segment("Hello", 0, 3), segment("world", 2, 4)]),
              "Hello [copy1] world", "monotonic overlapping segments accepted")
        check(insert([.nan], "Hello world", [segment("Hello world", 0, 3)]), nil, "nonfinite marker rejected")
        check(insert([2], "Hello world", [], 10), nil, "empty segments rejected")
        check(insert([2], "Hello world", [segment("Hello world", 0, 3)], 0), nil, "invalid duration rejected")

        let long = (0..<4000).map { "word\($0)" }.joined(separator: " ")
        check(insert([0], long, [segment(long, 0, 10)]), "[copy1] " + long, "long unchanged transcript")
    }
}
