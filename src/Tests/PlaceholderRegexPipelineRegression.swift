import Foundation

private func assertEqual(_ actual: String, _ expected: String, _ label: String) {
    if actual != expected {
        fputs("FAIL: \(label)\nexpected: \(expected)\nactual:   \(actual)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

private func assertTrue(_ condition: Bool, _ label: String, details: String) {
    if !condition {
        fputs("FAIL: \(label)\n\(details)\n", stderr)
        exit(1)
    }
    print("PASS: \(label)")
}

private func runPlaceholderRegexPipelineRegressionTests() {
    do {
        let start = Date(timeIntervalSince1970: 125.75)
        let events: [ClipboardMarkerPlan.Event] = [
            (start.addingTimeInterval(0.7), "[clipboard-context-1]", true)
        ]
        // Model a JSON-decoded recording and URL action, as in a translation action.
        let recording = try! JSONSerialization.jsonObject(
            with: Data(#"{"result":"Check this please","duration":3000,"segments":[{"text":"Check","start":0,"end":0.5},{"text":"this","start":1,"end":1.5},{"text":"please","start":2,"end":2.5}]}"#.utf8)
        ) as! [String: Any]
        var metadata = recording
        metadata["clipboardContext"] = "copied text"
        metadata["clipboardContextMarkers"] = true
        metadata["clipboardStacking"] = false
        metadata[runtimeClipboardContextLockedKey] = true
        let plan = ClipboardMarkerPlan(metadata: metadata, start: start, events: events)!
        metadata[ClipboardMarkerPlan.key] = plan
        let url = processAllPlaceholders(
            action: "translate://translate?text={{swResult||please||please!}}&context={{clipboardContext}}",
            metaJson: metadata, actionType: .url
        ).text
        assertEqual(url,
                    "translate://translate?text=Check%20%5Bclipboard-context-1%5D%20this%20please%21&context=%3Cclipboard-context-1%3E%0Acopied%20text%0A%3C%2Fclipboard-context-1%3E",
                    "URL translation aligns a decoded result and encodes selected context once")
        func render(_ values: [String: Any]) -> String {
            processAllPlaceholders(action: "{{swResult}}|{{clipboardContext}}", metaJson: values, actionType: .insert).text
        }
        let wrapped = "<clipboard-context-1>\ncopied text\n</clipboard-context-1>"
        assertEqual(render(metadata), "Check [clipboard-context-1] this please|\(wrapped)",
                    "plain single context is numbered and referenced with a timing plan")

        var llm = metadata
        llm.removeValue(forKey: ClipboardMarkerPlan.key)
        llm["llmResult"] = "Translated output"
        assertTrue(ClipboardMarkerPlan(metadata: llm, start: start, events: events) == nil,
                   "LLM output disables timing plan", details: "unexpected plan")
        assertEqual(render(llm), "Translated output|\(wrapped)", "LLM output retains numbered single context without a reference")

        var untimed = metadata
        untimed.removeValue(forKey: ClipboardMarkerPlan.key)
        untimed.removeValue(forKey: "segments")
        assertTrue(ClipboardMarkerPlan(metadata: untimed, start: start, events: events) == nil,
                   "missing timing disables timing plan", details: "unexpected plan")
        assertEqual(render(untimed), "Check this please|\(wrapped)", "missing timing retains numbered single context")

        var copy = untimed
        copy[runtimeCopyActionLiveContextKey] = true
        assertEqual(render(copy), "Check this please|\(wrapped)", "locked copy action retains numbered single context")
        copy["clipboardContext"] = ""
        assertEqual(render(copy), "Check this please|", "empty locked copy action does not produce tags")

        var off = untimed
        off["clipboardContextMarkers"] = false
        assertEqual(render(off), "Check this please|copied text", "both flags off leave single context plain")

        var stacked = metadata
        stacked["clipboardStacking"] = true
        stacked["clipboardContext"] = wrapped
        assertEqual(render(stacked), "Check [clipboard-context-1] this please|\(wrapped)",
                    "already stacked context is not wrapped twice")
        var empty = metadata
        empty["clipboardContext"] = ""
        assertEqual(render(empty), "Check this please|", "empty context has no tags or reference")
    }
    do {
        let start = Date(timeIntervalSince1970: 125.75)
        let events: [ClipboardMarkerPlan.Event] = [
            (start.addingTimeInterval(0.7), "[MyFile.jpg]", false),
            (start.addingTimeInterval(1.8), "[clipboard-context-1]", true)
        ]
        var metadata: [String: Any] = [
            "result": "Check this please",
            "duration": 3000,
            "segments": [
                ["text": "Check", "start": 0.0, "end": 0.5],
                ["text": "this", "start": 1.0, "end": 1.5],
                ["text": "please", "start": 2.0, "end": 2.5]
            ],
            "clipboardContext": "<clipboard-context-1>copied</clipboard-context-1>"
        ]
        func plan() -> ClipboardMarkerPlan? {
            ClipboardMarkerPlan(metadata: metadata, start: start, events: events)
        }
        metadata[ClipboardMarkerPlan.key] = plan()
        func render(_ template: String) -> String {
            processAllPlaceholders(action: template, metaJson: metadata, actionType: .insert).text
        }
        assertEqual(render("{{swResult::uppercase}}"), "CHECK [MyFile.jpg] THIS PLEASE",
                    "case transform preserves filename and omits unreferenced context")
        assertEqual(render("{{result||please||please!}} {{clipboardContext}}"),
                    "Check [MyFile.jpg] this please! [clipboard-context-1] <clipboard-context-1>copied</clipboard-context-1>",
                    "context and attachments align after replacements")
        assertEqual(render("{{swResult||(?s)^.*$||unrelated output}}"), "unrelated output",
                    "unreliable alignment omits markers")
        assertEqual(render("{{clipboardContext||(?s)^.+$||}}{{swResult}}"), "Check [MyFile.jpg] this please",
                    "removed context never leaves a dangling marker")
        metadata.removeValue(forKey: ClipboardMarkerPlan.key)
        metadata["llmResult"] = metadata["result"]
        assertTrue(plan() == nil, "identical LLM output disables markers", details: "unexpected plan")
        metadata["llmResult"] = ""
        metadata[ClipboardMarkerPlan.strippedLLMKey] = true
        assertTrue(plan() == nil, "stripped LLM output stays disabled", details: "unexpected plan")
        metadata.removeValue(forKey: ClipboardMarkerPlan.strippedLLMKey)
        metadata.removeValue(forKey: "segments")
        assertTrue(plan() == nil, "missing timing disables markers", details: "unexpected plan")
    }
    do {
        let action1 = "{{swResult||(?s)(.*)||${1}}}"
        let meta1: [String: Any] = ["llmResult": "hello world"]
        let result1 = processDynamicPlaceholders(action: action1, metaJson: meta1, actionType: .insert).text
        assertEqual(result1, "hello world", "brace capture reference ${1} in placeholder regex replacement")

        let action2 = "{{swResult::ensureSentence||(?s)(.*)||${1::lowercase}}}"
        let meta2: [String: Any] = ["llmResult": "HELLO WORLD"]
        let result2 = processDynamicPlaceholders(action: action2, metaJson: meta2, actionType: .insert).text
        assertEqual(result2, "hello world.", "transform + capture-scoped transform in same placeholder")

        let action3 = "{{swResult||foo||{bar}}}"
        let meta3: [String: Any] = ["llmResult": "foo"]
        let result3 = processDynamicPlaceholders(action: action3, metaJson: meta3, actionType: .insert).text
        assertEqual(result3, "{bar}", "replacement ending in brace does not break placeholder closing")

        let action4 = "{{swResult||([0-9]+)||{${1}}}}"
        let meta4: [String: Any] = ["llmResult": "abc123"]
        let result4 = processDynamicPlaceholders(action: action4, metaJson: meta4, actionType: .insert).text
        assertEqual(result4, "abc{123}", "nested brace + capture template remains parse-safe")

        let action5 = "{{swResult||([A-Z]+)||${1::doesNotExist}}}"
        let meta5: [String: Any] = ["llmResult": "ABC"]
        let result5 = processDynamicPlaceholders(action: action5, metaJson: meta5, actionType: .insert).text
        assertEqual(result5, "ABC", "unknown capture transform fails open")

        let literalPipePattern = #"{{swResult||\|\|||joined}}"#
        let literalPipePatternMeta: [String: Any] = ["llmResult": "left||right"]
        let literalPipePatternResult = processDynamicPlaceholders(
            action: literalPipePattern,
            metaJson: literalPipePatternMeta,
            actionType: .insert
        ).text
        assertEqual(
            literalPipePatternResult,
            "leftjoinedright",
            "escaped double pipes remain part of a regex pattern"
        )

        let literalPipeReplacement = #"{{swResult||middle||\|\|}}"#
        let literalPipeReplacementMeta: [String: Any] = ["llmResult": "leftmiddleright"]
        let literalPipeReplacementResult = processDynamicPlaceholders(
            action: literalPipeReplacement,
            metaJson: literalPipeReplacementMeta,
            actionType: .insert
        ).text
        assertEqual(
            literalPipeReplacementResult,
            "left||right",
            "escaped double pipes remain literal replacement text"
        )

        let escapedReplacementNewline = #"{{swResult||middle||\n}}"#
        let replacementNewlineMeta: [String: Any] = ["llmResult": "leftmiddleright"]
        let escapedReplacementNewlineResult = processDynamicPlaceholders(
            action: escapedReplacementNewline,
            metaJson: replacementNewlineMeta,
            actionType: .insert
        ).text
        assertEqual(
            escapedReplacementNewlineResult,
            "left\nright",
            "odd backslash-n in replacement text becomes a line break"
        )

        let literalReplacementBackslashN = #"{{swResult||middle||\\n}}"#
        let literalReplacementBackslashNResult = processDynamicPlaceholders(
            action: literalReplacementBackslashN,
            metaJson: replacementNewlineMeta,
            actionType: .insert
        ).text
        assertEqual(
            literalReplacementBackslashNResult,
            #"left\nright"#,
            "even backslash-n in replacement text remains a literal backslash+n"
        )

        let actualReplacementNewline = "{{swResult||middle||\n}}"
        let actualReplacementNewlineResult = processDynamicPlaceholders(
            action: actualReplacementNewline,
            metaJson: replacementNewlineMeta,
            actionType: .insert
        ).text
        assertEqual(
            actualReplacementNewlineResult,
            "left\nright",
            "actual replacement newlines survive placeholder parsing"
        )

        let insertNewlineJSONCases = [
            ("JSON newline escape", #"{"action":"{{swResult||middle||\n}}"}"#, "left\nright"),
            ("JSON escaped backslash-n", #"{"action":"{{swResult||middle||\\n}}"}"#, "left\nright"),
            ("JSON double escaped backslash-n", #"{"action":"{{swResult||middle||\\\\n}}"}"#, #"left\nright"#),
        ]
        for (label, json, expected) in insertNewlineJSONCases {
            let object = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: String]
            let result = processAllPlaceholders(
                action: object["action"]!,
                metaJson: replacementNewlineMeta,
                actionType: .insert
            ).text
            assertEqual(result, expected, "\(label) follows v3 Insert escape semantics")
        }

        let topLevelNewline = processAllPlaceholders(
            action: #"before\nafter"#,
            metaJson: [:],
            actionType: .insert
        ).text
        assertEqual(topLevelNewline, "before\nafter", "v3 Insert newline token decodes outside placeholders")

        let topLevelLiteralBackslashN = processAllPlaceholders(
            action: #"before\\nafter"#,
            metaJson: [:],
            actionType: .insert
        ).text
        assertEqual(topLevelLiteralBackslashN, #"before\nafter"#, "v3 Insert literal backslash+n survives outside placeholders")

        let action6 = "{{swResult::titleCase:fr}}"
        let meta6: [String: Any] = ["llmResult": "le seigneur des anneaux et l'amour perdu"]
        let result6 = processDynamicPlaceholders(action: action6, metaJson: meta6, actionType: .insert).text
        assertEqual(result6, "Le Seigneur des Anneaux et l'amour Perdu", "explicit French title case applies minor word rules")

        let action7 = "{{swResult::titleCase}}"
        let meta7: [String: Any] = ["llmResult": "l'été en provence et le chant du vent"]
        let result7 = processDynamicPlaceholders(action: action7, metaJson: meta7, actionType: .insert).text
        assertEqual(result7, "L'été en Provence et le Chant du Vent", "auto title case detects French")

        let action8 = "{{swResult::titleCase}}"
        let meta8: [String: Any] = ["llmResult": "la sopa de pollo"]
        let result8 = processDynamicPlaceholders(action: action8, metaJson: meta8, actionType: .insert).text
        assertEqual(result8, "La Sopa de Pollo", "auto title case preserves Spanish minor words in romance tie cases")

        let action9 = "{{swResult::camelCase}}"
        let meta9: [String: Any] = ["llmResult": "hello_world HTTP server"]
        let result9 = processDynamicPlaceholders(action: action9, metaJson: meta9, actionType: .insert).text
        assertEqual(result9, "helloWorldHttpServer", "camelCase handles delimiters and acronym chunks")

        let action10 = "{{swResult::pascalCase}}"
        let meta10: [String: Any] = ["llmResult": "hello_world HTTP server"]
        let result10 = processDynamicPlaceholders(action: action10, metaJson: meta10, actionType: .insert).text
        assertEqual(result10, "HelloWorldHttpServer", "pascalCase capitalizes all word tokens")

        let action11 = "{{swResult::snakeCase}}"
        let meta11: [String: Any] = ["llmResult": "helloWorld HTTPServer now"]
        let result11 = processDynamicPlaceholders(action: action11, metaJson: meta11, actionType: .insert).text
        assertEqual(result11, "hello_world_http_server_now", "snakeCase tokenizes camel/pascal words")

        let action12 = "{{swResult::kebabCase}}"
        let meta12: [String: Any] = ["llmResult": "helloWorld HTTPServer now"]
        let result12 = processDynamicPlaceholders(action: action12, metaJson: meta12, actionType: .insert).text
        assertEqual(result12, "hello-world-http-server-now", "kebabCase tokenizes camel/pascal words")

        let action13 = "{{swResult::altCase}}"
        let meta13: [String: Any] = ["llmResult": "hello world"]
        let result13 = processDynamicPlaceholders(action: action13, metaJson: meta13, actionType: .insert).text
        assertEqual(result13, "hElLo WoRlD", "altCase starts lowercase")

        let action14 = "{{swResult::altCase:upperFirst}}"
        let meta14: [String: Any] = ["llmResult": "hello world"]
        let result14 = processDynamicPlaceholders(action: action14, metaJson: meta14, actionType: .insert).text
        assertEqual(result14, "HeLlO wOrLd", "altCase:upperFirst starts uppercase")

        let action15 = "{{swResult::trim}}"
        let meta15: [String: Any] = ["llmResult": " \n\t hello world \n\n"]
        let result15 = processDynamicPlaceholders(action: action15, metaJson: meta15, actionType: .insert).text
        assertEqual(result15, "hello world", "trim removes edge whitespace/newlines only")

        let action16 = "{{swResult::randomCase}}"
        let meta16: [String: Any] = ["llmResult": "hello-world 123"]
        let result16 = processDynamicPlaceholders(action: action16, metaJson: meta16, actionType: .insert).text
        assertTrue(
            result16.lowercased() == "hello-world 123" && result16.count == "hello-world 123".count,
            "randomCase preserves letters and non-letters while randomizing case",
            details: "actual: \(result16)"
        )

        assertTrue(
            actionTemplateUsesPlaceholder("{{clipboardContext}}", key: "clipboardContext") &&
                actionTemplateUsesPlaceholder("{{raw:clipboardContext::trim}}", key: "clipboardContext") &&
                actionTemplateUsesPlaceholder("{{json:clipboardContext||x||y}}", key: "clipboardContext"),
            "clipboardContext consumer detection shares the dynamic placeholder parser",
            details: "plain, prefixed, transformed, and replacement forms must be recognized"
        )
        assertTrue(
            !actionTemplateUsesPlaceholder(#"\{{clipboardContext}}"#, key: "clipboardContext") &&
                !actionTemplateUsesPlaceholder("clipboardContext", key: "clipboardContext") &&
                !actionTemplateUsesPlaceholder("{{clipboardContextExtra}}", key: "clipboardContext"),
            "clipboardContext consumer detection rejects escaped, plain-text, and substring lookalikes",
            details: "feature gates must only activate for a real clipboardContext placeholder"
        )

        let watcher = RecordingsFolderWatcher()
        watcher.activeRecordingSessions = true
        watcher.clipboardMonitor.activeSessionClipboardContentWithStacking = "session-fallback"
        watcher.clipboardMonitor.recentClipboardContent = "global-fallback"
        watcher.clipboardMonitor.recentClipboardContentWithStacking = "<clipboard-context-1>\nglobal-stacking\n</clipboard-context-1>"
        recordingsWatcher = watcher

        watcher.activeRecordingSessions = false
        let translation = processAllPlaceholders(
            action: #"alter://action/ask-anything?input={{clipboardContext||(?s)^(.*)$||Translate:\n\n$1}}"#,
            metaJson: ["isCLIExecution": true, "clipboardStacking": false, "clipboardContextMarkers": true],
            actionType: .url
        ).text
        assertEqual(translation.removingPercentEncoding ?? "",
                    "alter://action/ask-anything?input=Translate:\n\n<clipboard-context-1>\nglobal-fallback\n</clipboard-context-1>",
                    "CLI URL wraps live context before regex and URL encoding without a result placeholder")
        watcher.activeRecordingSessions = true

        let action17 = "{{clipboardContext}}"
        let meta17: [String: Any] = [
            "clipboardContext": "",
            runtimeClipboardContextLockedKey: true
        ]
        let result17 = processDynamicPlaceholders(action: action17, metaJson: meta17, actionType: .insert).text
        assertEqual(result17, "", "clipboardContext lock preserves explicit empty snapshot (no fallback)")

        let action18 = "{{clipboardContext}}"
        let meta18: [String: Any] = [
            "clipboardContext": "frozen-snapshot",
            runtimeClipboardContextLockedKey: true
        ]
        let result18 = processDynamicPlaceholders(action: action18, metaJson: meta18, actionType: .insert).text
        assertEqual(result18, "frozen-snapshot", "clipboardContext lock preserves frozen non-empty snapshot")

        let action19 = "{{clipboardContext}}"
        let meta19: [String: Any] = ["clipboardContext": ""]
        let result19 = processDynamicPlaceholders(action: action19, metaJson: meta19, actionType: .insert).text
        assertEqual(result19, "session-fallback", "unlocked clipboardContext falls back to active session content")

        watcher.activeRecordingSessions = false

        let action20 = "{{clipboardContext}}"
        let meta20: [String: Any] = ["clipboardContext": ""]
        let result20 = processDynamicPlaceholders(action: action20, metaJson: meta20, actionType: .insert).text
        assertEqual(result20, "global-fallback", "unlocked clipboardContext falls back to global clipboard content")

        let action21 = "{{clipboardContext}}"
        let meta21: [String: Any] = [
            "clipboardContext": "",
            "clipboardStacking": true
        ]
        let result21 = processDynamicPlaceholders(action: action21, metaJson: meta21, actionType: .insert).text
        assertEqual(result21, "<clipboard-context-1>\nglobal-stacking\n</clipboard-context-1>", "unlocked clipboardContext stacking fallback stays intact")

        stubSelectedText = "live-selection"
        stubAppContext = "live-app-context"
        stubAppVocabulary = "live-app-vocabulary"
        stubActiveURL = "https://live.example.com"

        let action22 = "{{selectedText}}"
        let meta22: [String: Any] = ["selectedText": ""]
        let result22 = processDynamicPlaceholders(action: action22, metaJson: meta22, actionType: .insert).text
        assertEqual(result22, "", "selectedText without session/meta value does not fall back to live capture")

        watcher.activeRecordingSessions = true
        watcher.clipboardMonitor.activeSessionSelectedText = "session-selected"

        let action23 = "{{selectedText}}"
        let meta23: [String: Any] = ["selectedText": ""]
        let result23 = processDynamicPlaceholders(action: action23, metaJson: meta23, actionType: .insert).text
        assertEqual(result23, "session-selected", "selectedText still falls back to active session snapshot")

        let action24 = "{{selectedText}}|{{clipboardContext}}|{{frontApp}}|{{frontAppUrl}}|{{appContext}}|{{appVocabulary}}"
        let meta24: [String: Any] = [
            runtimeCopyActionLiveContextKey: true,
            "selectedText": "live-selection",
            "clipboardContext": "live-clipboard",
            "frontApp": "Live App",
            "frontAppName": "Live App",
            "frontAppUrl": "https://live.example.com",
            "appContext": "live-app-context",
            "appVocabulary": "live-app-vocabulary"
        ]
        let result24 = processDynamicPlaceholders(action: action24, metaJson: meta24, actionType: .insert).text
        assertEqual(
            result24,
            "live-selection|live-clipboard|Live App|https://live.example.com|live-app-context|live-app-vocabulary",
            "copy-action live context flag uses provided live values for all context placeholders"
        )

        watcher.activeRecordingSessions = true
        watcher.clipboardMonitor.activeSessionSelectedText = "session-selected"
        watcher.clipboardMonitor.activeSessionClipboardContentWithStacking = "session-clipboard"
        watcher.clipboardMonitor.recentClipboardContent = "global-fallback"
        watcher.clipboardMonitor.recentClipboardContentWithStacking = "<clipboard-context-1>\nglobal-fallback\n</clipboard-context-1>"

        let action25 = "{{selectedText}}"
        let meta25: [String: Any] = [
            runtimeCopyActionLiveContextKey: true,
            "selectedText": ""
        ]
        let result25 = processDynamicPlaceholders(action: action25, metaJson: meta25, actionType: .insert).text
        assertEqual(result25, "", "copy-action live context keeps empty selectedText without fallback")

        let action26 = "{{clipboardContext}}"
        let meta26: [String: Any] = [
            runtimeCopyActionLiveContextKey: true,
            runtimeClipboardContextLockedKey: true,
            "clipboardContext": ""
        ]
        let result26 = processDynamicPlaceholders(action: action26, metaJson: meta26, actionType: .insert).text
        assertEqual(result26, "", "copy-action live context keeps empty clipboardContext without fallback")

        let action27 = "{{frontApp}}"
        let meta27: [String: Any] = [
            runtimeCopyActionLiveContextKey: true,
            "frontApp": "",
            "frontAppName": ""
        ]
        let result27 = processDynamicPlaceholders(action: action27, metaJson: meta27, actionType: .insert).text
        assertEqual(result27, "", "copy-action live context keeps empty frontApp without fallback")

        let action28 = "{{frontAppUrl}}"
        let meta28: [String: Any] = [
            runtimeCopyActionLiveContextKey: true,
            "frontAppUrl": ""
        ]
        let result28 = processDynamicPlaceholders(action: action28, metaJson: meta28, actionType: .insert).text
        assertEqual(result28, "", "copy-action live context keeps empty frontAppUrl without fallback")

        let action29 = "{{appContext}}"
        let meta29: [String: Any] = [
            runtimeCopyActionLiveContextKey: true,
            "appContext": ""
        ]
        let result29 = processDynamicPlaceholders(action: action29, metaJson: meta29, actionType: .insert).text
        assertEqual(result29, "", "copy-action live context keeps empty appContext without fallback")

        let action30 = "{{appVocabulary}}"
        let meta30: [String: Any] = [
            runtimeCopyActionLiveContextKey: true,
            "appVocabulary": ""
        ]
        let result30 = processDynamicPlaceholders(action: action30, metaJson: meta30, actionType: .insert).text
        assertEqual(result30, "", "copy-action live context keeps empty appVocabulary without fallback")

        let action31 = "{{swResult::ensureSentence}}"
        let meta31: [String: Any] = ["llmResult": "in this case,"]
        let result31 = processDynamicPlaceholders(action: action31, metaJson: meta31, actionType: .insert).text
        assertEqual(result31, "In this case,", "ensureSentence preserves trailing comma")

        let action32 = "{{swResult::ensureSentence}}"
        let meta32: [String: Any] = ["llmResult": "in this case;"]
        let result32 = processDynamicPlaceholders(action: action32, metaJson: meta32, actionType: .insert).text
        assertEqual(result32, "In this case;", "ensureSentence preserves trailing semicolon")

        let action33 = "{{swResult::ensureSentence}}"
        let meta33: [String: Any] = ["llmResult": "in this case:"]
        let result33 = processDynamicPlaceholders(action: action33, metaJson: meta33, actionType: .insert).text
        assertEqual(result33, "In this case:", "ensureSentence preserves trailing colon")

        let action34 = "{{swResult::EnSuReSeNtEnCe}}"
        let meta34: [String: Any] = ["llmResult": "hello world"]
        let result34 = processDynamicPlaceholders(action: action34, metaJson: meta34, actionType: .insert).text
        assertEqual(result34, "Hello world.", "placeholder transform names are case-insensitive")

        let action35 = "{{swResult::ensureSentence}}"
        let meta35: [String: Any] = ["llmResult": "this is perhaps beyond the scope of this class, but…"]
        let result35 = processDynamicPlaceholders(action: action35, metaJson: meta35, actionType: .insert).text
        assertEqual(result35, "This is perhaps beyond the scope of this class, but…", "ensureSentence preserves trailing unicode ellipsis")

        let action36 = "{{swResult::ensureSentence}}"
        let meta36: [String: Any] = ["llmResult": "*one. two. three.*"]
        let result36 = processDynamicPlaceholders(action: action36, metaJson: meta36, actionType: .insert).text
        assertEqual(result36, "*One. two. three.*", "ensureSentence preserves punctuation inside trailing markdown emphasis")

        let action37 = "{{swResult::ensureSentence}}"
        let meta37: [String: Any] = ["llmResult": "(\"hello world.\")"]
        let result37 = processDynamicPlaceholders(action: action37, metaJson: meta37, actionType: .insert).text
        assertEqual(result37, "(\"Hello world.\")", "ensureSentence preserves punctuation inside trailing wrappers")

        let action38 = "{{swResult||\\b(api|sdk)\\b||${1::UpPeRcAsE}}}"
        let meta38: [String: Any] = ["llmResult": "api and sdk"]
        let result38 = processDynamicPlaceholders(action: action38, metaJson: meta38, actionType: .insert).text
        assertEqual(result38, "API and SDK", "capture transform names are case-insensitive")

        let action39 = "{{promptContext.systemContext.language::uppercase||ENGLISH||Spanish}}"
        let meta39: [String: Any] = [
            "promptContext": [
                "systemContext": [
                    "language": "English"
                ]
            ]
        ]
        let result39 = processDynamicPlaceholders(action: action39, metaJson: meta39, actionType: .insert).text
        assertEqual(result39, "Spanish", "custom metadata paths use transforms and regex replacements")

        let xmlMeta: [String: Any] = [
            "llmResult": "before<tag>foo API api</tag>after",
            // A custom metadata key named `xml` must not capture XML syntax.
            "xml": "metadata-fallback"
        ]
        let xmlPipeline = processAllPlaceholders(
            action: "{{xml:tag::uppercase||FOO||bar||bar||done}}",
            metaJson: xmlMeta,
            actionType: .insert
        ).text
        assertEqual(xmlPipeline, "done API API", "XML transform runs before ordered regex replacements")

        let xmlCaptureTransform = processAllPlaceholders(
            action: "{{xml:tag||\\b(api|sdk)\\b||${1::uppercase}}}",
            metaJson: ["llmResult": "<tag>api and sdk</tag>"],
            actionType: .insert
        ).text
        assertEqual(xmlCaptureTransform, "API and SDK", "XML regex replacements support capture transforms")

        let xmlPrefix = processAllPlaceholders(
            action: "{{json:xml:tag}}|{{raw:xml:tag}}",
            metaJson: ["llmResult": "<tag>say \"hi\"</tag>"],
            actionType: .insert
        ).text
        assertEqual(xmlPrefix, "say \\\"hi\\\"|say \"hi\"", "XML json and raw prefixes select their escaping policy")

        let xmlShell = processAllPlaceholders(
            action: "{{xml:tag}}|{{raw:xml:tag}}",
            metaJson: ["llmResult": "<tag>say \"hi\"</tag>"],
            actionType: .shell
        ).text
        assertEqual(xmlShell, "say \\\"hi\\\"|say \"hi\"", "XML default escaping follows the action type while raw bypasses it")

        let xmlEscapingAfterReplacement = processAllPlaceholders(
            action: "{{xml:tag||VALUE||\"$HOME\"}}",
            metaJson: ["llmResult": "<tag>VALUE</tag>"],
            actionType: .shell
        ).text
        assertEqual(
            xmlEscapingAfterReplacement,
            "\\\"\\$HOME\\\"",
            "XML replacement output is escaped exactly once after the modifier pipeline"
        )

        let xmlURL = processAllPlaceholders(
            action: "{{xml:tag}}|{{json:xml:tag}}|{{raw:xml:tag}}",
            metaJson: ["llmResult": "<tag>a b/c</tag>"],
            actionType: .url
        ).text
        assertEqual(xmlURL, "a%20b%2Fc|a b/c|a b/c", "XML URL escaping happens once after modifiers and prefixes override it")

        let staticURL = processAllPlaceholders(
            action: "myapp://search?q=already%20encoded&term={{xml:tag}}",
            metaJson: ["llmResult": "<tag>a b/c</tag>"],
            actionType: .url
        ).text
        assertEqual(
            staticURL,
            "myapp://search?q=already%20encoded&term=a%20b%2Fc",
            "URL expansion preserves configured percent escapes and encodes only resolved placeholder values"
        )

        let urlRegexNewline = processAllPlaceholders(
            action: "myapp://search?q=already%20encoded&term={{swResult||middle||\n}}",
            metaJson: ["llmResult": "leftmiddleright"],
            actionType: .url
        ).text
        assertEqual(
            urlRegexNewline,
            "myapp://search?q=already%20encoded&term=left%0Aright",
            "URL regex replacement encodes a real LF after replacement and preserves static percent escapes"
        )

        let urlRegexNewlineJSON = #"{"action":"myapp://search?q=already%20encoded&term={{swResult||middle||\n}}"}"#
        let urlRegexNewlineObject = try! JSONSerialization.jsonObject(
            with: Data(urlRegexNewlineJSON.utf8)
        ) as! [String: String]
        let urlRegexNewlineFromJSON = processAllPlaceholders(
            action: urlRegexNewlineObject["action"]!,
            metaJson: ["llmResult": "leftmiddleright"],
            actionType: .url
        ).text
        assertEqual(
            urlRegexNewlineFromJSON,
            "myapp://search?q=already%20encoded&term=left%0Aright",
            "JSON-decoded single escaped newline in URL regex replacement is percent-encoded"
        )

        let urlNewlineTokenJSON = #"{"action":"myapp://search?q=already%20encoded&term={{swResult||middle||\\n}}"}"#
        let urlNewlineTokenObject = try! JSONSerialization.jsonObject(
            with: Data(urlNewlineTokenJSON.utf8)
        ) as! [String: String]
        let urlNewlineToken = processAllPlaceholders(
            action: urlNewlineTokenObject["action"]!,
            metaJson: ["llmResult": "leftmiddleright"],
            actionType: .url
        ).text
        assertEqual(
            urlNewlineToken,
            "myapp://search?q=already%20encoded&term=left%0Aright",
            "v3 URL replacement newline token follows the same JSON spelling as Inserts"
        )

        let urlLiteralBackslashNJSON = #"{"action":"myapp://search?term={{swResult||middle||\\\\n}}"}"#
        let urlLiteralBackslashNObject = try! JSONSerialization.jsonObject(
            with: Data(urlLiteralBackslashNJSON.utf8)
        ) as! [String: String]
        let urlLiteralBackslashN = processAllPlaceholders(
            action: urlLiteralBackslashNObject["action"]!,
            metaJson: ["llmResult": "leftmiddleright"],
            actionType: .url
        ).text
        assertEqual(urlLiteralBackslashN, "myapp://search?term=left%5Cnright", "doubled v3 token preserves literal backslash+n")

        let xmlURLNewline = processAllPlaceholders(
            action: #"myapp://search?term={{xml:tag||middle||\n}}"#,
            metaJson: ["llmResult": "<tag>leftmiddleright</tag>"],
            actionType: .url
        ).text
        assertEqual(xmlURLNewline, "myapp://search?term=left%0Aright", "XML URL replacements use the same v3 newline token")

        let malformedShellPlaceholder = "{{bad-key||x||y\n}}"
        assertEqual(
            processAllPlaceholders(action: malformedShellPlaceholder, metaJson: ["llmResult": "x"], actionType: .shell).text,
            malformedShellPlaceholder,
            "invalid Shell placeholder text and its line break remain literal"
        )

        for actionType: ActionType in [.shortcut, .shell, .appleScript] {
            let expanded = processAllPlaceholders(
                action: #"static\n|{{raw:swResult||middle||\n}}|{{raw:swResult||middle||\\n}}"#,
                metaJson: ["llmResult": "leftmiddleright"],
                actionType: actionType
            ).text
            assertEqual(
                expanded,
                "static\\n|left\nright|left\\nright",
                "\(actionType) decodes replacement tokens without changing static action text"
            )
        }

        let xmlMultiple = processAllPlaceholders(
            action: "{{xml:tag::uppercase}}/{{xml:tag||second||last}}",
            metaJson: ["llmResult": "<tag>first</tag>\n<tag>second</tag>"],
            actionType: .insert
        ).text
        assertEqual(xmlMultiple, "SECOND/last", "XML multiple occurrences retain the existing last-occurrence value")

        let xmlMissingAndEmpty = processAllPlaceholders(
            action: "{{xml:missing}}|{{xml:empty}}",
            metaJson: ["llmResult": "<empty></empty>", "xml": "metadata-fallback"],
            actionType: .insert
        ).text
        assertEqual(xmlMissingAndEmpty, "|", "missing and empty XML tags resolve to empty values")

        let xmlLLMCleanup = processAllPlaceholders(
            action: "{{xml:tag}}|{{swResult}}",
            metaJson: ["llmResult": "before<tag>value</tag>after"],
            actionType: .insert
        ).text
        assertEqual(xmlLLMCleanup, "value|beforeafter", "llmResult cleanup is reflected in swResult")

        let xmlDirectLLMCleanup = processAllPlaceholders(
            action: "{{xml:tag}}|{{llmResult}}",
            metaJson: ["llmResult": "before<tag>value</tag>after"],
            actionType: .insert
        ).text
        assertEqual(xmlDirectLLMCleanup, "value|beforeafter", "llmResult cleanup is reflected in direct llmResult placeholders")

        let xmlResultCleanup = processAllPlaceholders(
            action: "{{xml:tag}}|{{swResult}}",
            metaJson: ["result": "before<tag>value</tag>after"],
            actionType: .insert
        ).text
        assertEqual(xmlResultCleanup, "value|beforeafter", "result cleanup is reflected in swResult")

        let xmlDirectResultCleanup = processAllPlaceholders(
            action: "{{xml:tag}}|{{result}}",
            metaJson: ["result": "before<tag>value</tag>after"],
            actionType: .insert
        ).text
        assertEqual(xmlDirectResultCleanup, "value|beforeafter", "result cleanup is reflected in direct result placeholders")

        let xmlLiteralPlaceholder = processAllPlaceholders(
            action: "{{xml:tag}}",
            metaJson: ["llmResult": "<tag>{{swResult}}</tag>", "xml": "metadata-fallback"],
            actionType: .insert
        ).text
        assertEqual(xmlLiteralPlaceholder, "{{swResult}}", "XML content containing placeholder-looking text is not expanded again")

        let xmlUnsupportedSuffix = processAllPlaceholders(
            action: "{{xml:tag:unsupported}}",
            metaJson: ["llmResult": "<tag>value</tag>", "xml": "metadata-fallback"],
            actionType: .insert
        ).text
        assertEqual(xmlUnsupportedSuffix, "", "unsupported XML suffixes stay in the reserved XML namespace")

        let xmlMalformedTail = processAllPlaceholders(
            action: "{{xml:tag::}}|{{xml:tag||pattern}}",
            metaJson: ["llmResult": "<tag>value</tag>", "xml": "metadata-fallback"],
            actionType: .insert
        ).text
        assertEqual(xmlMalformedTail, "|", "empty transforms and dangling XML regex parts are rejected")

        let xmlMalformedNamespace = processAllPlaceholders(
            action: "{{XML:tag}}|{{JSON:xml:tag}}|{{json:raw:xml:tag}}",
            metaJson: [
                "llmResult": "<tag>value</tag>",
                "XML": "metadata-XML",
                "JSON": "metadata-JSON",
                "raw": "metadata-raw"
            ],
            actionType: .insert
        ).text
        assertEqual(xmlMalformedNamespace, "||", "case-variant and chained XML namespaces are rejected consistently")

        stubSelectedText = ""
        stubAppContext = ""
        stubAppVocabulary = ""
        stubActiveURL = nil
        recordingsWatcher = nil
    }
}

@main
struct PlaceholderRegexPipelineRegressionRunner {
    static func main() {
        runPlaceholderRegexPipelineRegressionTests()
    }
}
