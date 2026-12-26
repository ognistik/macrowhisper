import ApplicationServices
import Cocoa
import NaturalLanguage

private let appVocabularyMaxTraversalDepth = 4 //Used in tree crawl
private let appVocabularyMaxVisitedNodes = 360 //Hard cap on AX elements visited
private let appVocabularyMaxSnippets = 460 //text chunks/groups
private let appVocabularyMaxSnippetLength = 320 //snippet length outside .value (non-input fields)
private let appVocabularyMaxLongTextSnippetLength = 2600 //long descriptive text (titles/descriptions/help)
private let appVocabularyMaxValueSnippetLength = 4000 //snippet length inside .value (input fields)
private let appVocabularyMaxOutputTokens = 100 //total output terms after filtering and rules

// Intentionally small stopword set for high-frequency noise that still passes case/shape scoring.
private let appVocabularyCoreStopWords: Set<String> = [
    "a", "an", "and", "are", "as", "at", "be", "by", "for", "from", "has", "have", "if", "in", "into",
    "is", "it", "its", "of", "on", "or", "that", "the", "their", "then", "there", "these", "this", "to",
    "was", "were", "will", "with", "you", "your", "not", "all", "any", "can", "do", "does", "done", "use",
    "please", "when", "what", "where", "which", "who", "why", "how",
    "just", "here", "but", "let", "now", "hey", "before", "after", "later", "latest", "whatever", "out",
    "thing", "things", "something", "anything", "everything", "piece", "pieces", "couple", "lot", "lots",
    "details", "stuff", "guys", "different", "other", "new", "worked", "right", "create", "expand",
    "reduce", "relax", "able", "previous", "regular", "related", "unrelated", "during", "context",
    "one", "two", "three", "true", "feature", "action", "mode", "works", "work",
    "outline", "capture", "created", "enabled", "large", "small", "bunch", "middle", "topic", "topics",
    "extra", "few", "way", "article", "top", "name"
]

// UI chrome labels that are frequently surfaced by accessibility trees but rarely useful as vocabulary.
private let appVocabularyUIStopWords: Set<String> = [
    "open", "close", "copy", "paste", "edit", "view", "help", "file", "window", "tab", "menu", "button",
    "label", "title", "description", "placeholder", "search", "text", "content", "filter", "toggle",
    "keyboard", "shortcuts", "navigation", "section", "header", "body", "message", "messages", "select",
    "group", "cursor", "arrow", "press", "user", "find", "rewrite", "clean", "leave", "option"
]

// Generic prose terms that commonly leak from technical/editor windows but are poor spelling targets.
private let appVocabularyGenericProseNoiseWords: Set<String> = [
    "about", "across", "allow", "applies", "appear", "because", "better", "beyond", "change", "check",
    "considered", "contexts", "descriptions", "explains", "finding", "good", "great", "hand", "hard",
    "important", "improve", "inject", "issue", "language", "long", "meaningful", "maybe", "misses",
    "names", "natural", "necessary", "never", "overall", "pages", "part", "penalties", "preferred",
    "prefers", "prose", "reach", "rule", "scoring", "sources", "suggestions", "symptoms", "terms",
    "titles", "token", "tokens", "trust", "useful", "words"
]

private let appVocabularyStopWords = appVocabularyCoreStopWords.union(appVocabularyUIStopWords)

private let appVocabularyAllowedShortAcronyms: Set<String> = [
    "AI", "API", "CLI", "CSS", "CSV", "GPT", "HTML", "HTTP", "HTTPS", "ID", "IDS",
    "IP", "JS", "JSON", "LLM", "ML", "OCR", "QA", "SQL", "TS", "UI", "URL", "URLS", "UX", "XML"
]

private let appVocabularyCommonDictionaryWords: Set<String> = loadAppVocabularyCommonDictionaryWords()

let supportedBrowserBundleIds: Set<String> = [
    "com.apple.Safari",
    "com.google.Chrome",
    "org.mozilla.firefox",
    "com.microsoft.edgemac",
    "com.operasoftware.Opera",
    "com.brave.Browser",
    "company.thebrowser.dia",
    "com.openai.atlas",
    "com.vivaldi.Vivaldi",
    "com.kagi.kagimacOS",
    "org.mozilla.librewolf",
    "ai.perplexity.comet",
    "org.torproject.torbrowser",
    "net.mullvad.mullvadbrowser",
    "net.waterfox.waterfox",
    "com.sigmaos.sigmaos.macos",
    "com.duckduckgo.macos.browser",
    "app.zen-browser.zen",
    "net.imput.helium",
    "company.thebrowser.Browser",
    "org.chromium.Chromium",
    "com.operasoftware.OperaGX",
    "org.chromium.Thorium",
    "dk.kildahl.cra",
    "io.wavebox.wavebox"
]

let appVocabularyBrowserBundleIds = supportedBrowserBundleIds

private let appVocabularyBrowserContentRoles: Set<String> = [
    "AXWebArea",
    "AXStaticText",
    "AXTextArea",
    "AXLink",
    "AXHeading",
    "AXGroup"
]

private let axTraversalChildAttributes: [CFString] = [
    kAXChildrenAttribute as CFString,
    "AXContents" as CFString,
    "AXVisibleChildren" as CFString,
    "AXChildrenInNavigationOrder" as CFString
]

private enum VocabularySource {
    case appName
    case windowTitle
    case title
    case label
    case placeholder
    case description
    case help
    case value
}

private struct VocabularySnippet {
    let text: String
    let source: VocabularySource
}

private struct VocabularyCandidate {
    var bestToken: String
    var bestSingleScore: Int
    var totalScore: Int
    var count: Int
    var sourceKinds: Set<VocabularySource>
    var snippetFingerprints: Set<String>
    var snippetSourceFingerprints: Set<String>
    var sentenceStartHits: Int
    var hasNamedEntitySignal: Bool
    var hasStructuredSignal: Bool
    var hasCodeContextSignal: Bool
    var hasCommonDictionarySignal: Bool
    var hasRepeatedSnippetSignal: Bool
}

private struct NaturalLanguageTokenSignal {
    var bonus: Int = 0
    var isNoun: Bool = false
    var isNamedEntity: Bool = false
    var nonContentPenalty: Int = 0
}

private struct VocabularyObservation {
    let token: String
    let key: String
    let source: VocabularySource
    let snippetFingerprint: String
    let snippetSourceFingerprint: String
    let isSentenceStart: Bool
    let isNamedEntity: Bool
    let isNoun: Bool
    let isNonContentWord: Bool
    let isCommonDictionaryWord: Bool
    let codeContextBonus: Int
}

private struct VocabularyObservationStats {
    var count: Int = 0
    var sourceKinds: Set<VocabularySource> = []
    var snippetFingerprints: Set<String> = []
    var snippetSourceFingerprints: Set<String> = []
    var hasNamedEntitySignal: Bool = false
    var hasNounSignal: Bool = false
    var hasNonContentSignal: Bool = false
    var hasCodeContextSignal: Bool = false
}

/// Extracts vocabulary-like terms (names, nouns, identifiers) from the frontmost app lazily at execution time.
/// Output is a comma-separated list suitable for prompt placeholders.
func getAppVocabulary(targetPid: Int32? = nil, fallbackAppName: String? = nil, fallbackBundleId: String? = nil) -> String {
    guard AXIsProcessTrusted() else {
        logDebug("[AppVocabulary] No accessibility permissions, cannot get app vocabulary")
        return ""
    }

    guard let targetApp = resolveVocabularyTargetApp(targetPid: targetPid) else {
        logDebug("[AppVocabulary] No target application found")
        return ""
    }

    let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
    var snippets: [VocabularySnippet] = []
    let directInputContent = getInputFieldContent(appElement: appElement)
    let hasDirectInputContent = !(directInputContent?.isEmpty ?? true)
    let appBundleId = targetApp.bundleIdentifier ?? fallbackBundleId ?? ""
    let isBrowserApp = appVocabularyBrowserBundleIds.contains(appBundleId)

    let appName = targetApp.localizedName ?? fallbackAppName ?? ""
    if !appName.isEmpty {
        let cleaned = normalizeVocabularySnippet(appName, source: .appName)
        if !cleaned.isEmpty {
            snippets.append(VocabularySnippet(text: cleaned, source: .appName))
        }
    }

    var focusedWindow: CFTypeRef?
    let focusedWindowError = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
    if focusedWindowError == .success, let focusedWindow = focusedWindow {
        let windowElement = focusedWindow as! AXUIElement
        var windowTitleValue: CFTypeRef?
        let windowTitleError = AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &windowTitleValue)
        if windowTitleError == .success, let title = windowTitleValue as? String, !title.isEmpty {
            let cleaned = normalizeVocabularySnippet(title, source: .windowTitle)
            if !cleaned.isEmpty {
                snippets.append(VocabularySnippet(text: cleaned, source: .windowTitle))
            }
        }

        // When focused input content is available, avoid broad window crawling to reduce UI noise.
        if !hasDirectInputContent {
            if isBrowserApp {
                if let webArea = findBestWebArea(from: windowElement, maxDepth: 10, maxNodes: 2200) {
                    let mergedWebText = buildBrowserWebContentSample(from: webArea, maxCharacters: 12000)
                    if !mergedWebText.isEmpty {
                        let cleaned = normalizeVocabularySnippet(mergedWebText, source: .description)
                        if !cleaned.isEmpty {
                            snippets.append(VocabularySnippet(text: cleaned, source: .description))
                        }
                    }

                    let webSnippets = collectVocabularySnippets(
                        from: webArea,
                        maxDepth: 6,
                        maxNodes: 900,
                        maxSnippets: 700
                    )
                    snippets.append(contentsOf: webSnippets)
                }
            } else {
                let windowSnippets = collectVocabularySnippets(
                    from: windowElement,
                    maxDepth: appVocabularyMaxTraversalDepth,
                    maxNodes: appVocabularyMaxVisitedNodes,
                    maxSnippets: appVocabularyMaxSnippets
                )
                snippets.append(contentsOf: windowSnippets)
            }
        }
    }

    // Use the same focused-element data paths as appContext for better reliability in input-field workflows.
    if let inputContent = directInputContent, !inputContent.isEmpty {
        let cleaned = normalizeVocabularySnippet(inputContent, source: .value)
        if !cleaned.isEmpty {
            snippets.append(VocabularySnippet(text: cleaned, source: .value))
        }
    }

    snippets.append(contentsOf: getFocusedElementDescriptionSnippets(appElement: appElement))

    if let focusedRawText = getFocusedElementRawText(appElement: appElement), !focusedRawText.isEmpty {
        let cleaned = normalizeVocabularySnippet(focusedRawText, source: .description)
        if !cleaned.isEmpty {
            snippets.append(VocabularySnippet(text: cleaned, source: .description))
        }
    }

    var focusedElement: CFTypeRef?
    let focusedElementError = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)
    if !hasDirectInputContent, focusedElementError == .success, let focusedElement = focusedElement {
        let focusedAx = focusedElement as! AXUIElement
        if isBrowserApp, let role = getAXRole(of: focusedAx), !appVocabularyBrowserContentRoles.contains(role) {
            // Ignore focused browser chrome widgets when outside input fields.
        } else {
            let focusedSnippets = collectVocabularySnippets(
                from: focusedAx,
                maxDepth: isBrowserApp ? 3 : 2,
                maxNodes: isBrowserApp ? 180 : 90,
                maxSnippets: isBrowserApp ? 220 : 100
            )
            snippets.append(contentsOf: focusedSnippets)
        }
    }

    let tokens = extractVocabularyTokens(
        from: snippets,
        maxTokens: appVocabularyMaxOutputTokens,
        isInputFocused: hasDirectInputContent,
        isBrowserApp: isBrowserApp
    )
    if tokens.isEmpty {
        logDebug("[AppVocabulary] No vocabulary terms extracted")
        return ""
    }

    let result = tokens.joined(separator: ", ")
    logDebug("[AppVocabulary] Extracted \(tokens.count) vocabulary terms")
    return result
}

private func resolveVocabularyTargetApp(targetPid: Int32?) -> NSRunningApplication? {
    if let targetPid {
        if let app = NSRunningApplication(processIdentifier: targetPid), !app.isTerminated {
            return app
        }
    }
    return resolveFrontAppIdentity()
}

private func collectVocabularySnippets(
    from root: AXUIElement,
    maxDepth: Int,
    maxNodes: Int,
    maxSnippets: Int,
    excludedRoles: Set<String> = []
) -> [VocabularySnippet] {
    var snippets: [VocabularySnippet] = []
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var index = 0
    var visitedCount = 0

    while index < queue.count && visitedCount < maxNodes && snippets.count < maxSnippets {
        let (element, depth) = queue[index]
        index += 1
        visitedCount += 1

        let role = getAXRole(of: element)
        if role == nil || !excludedRoles.contains(role!) {
            let elementSnippets = getVocabularyTextAttributes(from: element)
            for snippet in elementSnippets {
                if snippets.count >= maxSnippets {
                    break
                }
                snippets.append(snippet)
            }
        }

        if depth >= maxDepth {
            continue
        }

        let children = getAXTraversalChildren(of: element)
        if !children.isEmpty {
            for child in children {
                queue.append((child, depth + 1))
                if queue.count >= (maxNodes * 2) {
                    break
                }
            }
        }
    }

    return snippets
}

private func getAXRole(of element: AXUIElement) -> String? {
    var roleValue: CFTypeRef?
    let roleError = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
    guard roleError == .success, let role = roleValue as? String, !role.isEmpty else {
        return nil
    }
    return role
}

func findFirstElement(withRole targetRole: String, from root: AXUIElement, maxDepth: Int, maxNodes: Int) -> AXUIElement? {
    return findElements(withRole: targetRole, from: root, maxDepth: maxDepth, maxNodes: maxNodes, maxResults: 1).first
}

func findElements(withRole targetRole: String, from root: AXUIElement, maxDepth: Int, maxNodes: Int, maxResults: Int) -> [AXUIElement] {
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var index = 0
    var visited = 0
    var results: [AXUIElement] = []

    while index < queue.count, visited < maxNodes {
        let (element, depth) = queue[index]
        index += 1
        visited += 1

        if getAXRole(of: element) == targetRole {
            results.append(element)
            if results.count >= maxResults {
                break
            }
        }

        if depth >= maxDepth {
            continue
        }

        let children = getAXTraversalChildren(of: element)
        if !children.isEmpty {
            for child in children {
                queue.append((child, depth + 1))
            }
        }
    }

    return results
}

func findBestWebArea(from root: AXUIElement, maxDepth: Int, maxNodes: Int) -> AXUIElement? {
    let candidates = findElements(withRole: "AXWebArea", from: root, maxDepth: maxDepth, maxNodes: maxNodes, maxResults: 20)
    guard !candidates.isEmpty else { return nil }

    var bestElement: AXUIElement?
    var bestScore = Int.min

    for webArea in candidates {
        let charCount = getAXNumberOfCharacters(webArea) ?? 0
        var score = charCount

        if score <= 0 {
            if let parameterizedText = extractWebAreaParameterizedText(webArea, maxCharacters: 1200) {
                score = max(score, parameterizedText.count)
            }
        }

        if score <= 0 {
            let snippets = collectVocabularySnippets(
                from: webArea,
                maxDepth: 4,
                maxNodes: 260,
                maxSnippets: 120
            )
            let snippetChars = snippets.reduce(0) { partial, snippet in
                partial + snippet.text.count
            }
            score = max(score, snippetChars)
        }

        if bestElement == nil || score > bestScore {
            bestElement = webArea
            bestScore = score
        }
    }

    return bestElement ?? candidates.first
}

func getAXTraversalChildren(of element: AXUIElement) -> [AXUIElement] {
    var children: [AXUIElement] = []
    var seen = Set<CFHashCode>()

    for attribute in axTraversalChildAttributes {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let value = value else { continue }

        if let arrayChildren = value as? [AXUIElement] {
            for child in arrayChildren {
                let childHash = CFHash(child)
                if seen.insert(childHash).inserted {
                    children.append(child)
                }
            }
        } else if CFGetTypeID(value) == AXUIElementGetTypeID() {
            let singleChild = unsafeBitCast(value, to: AXUIElement.self)
            let childHash = CFHash(singleChild)
            if seen.insert(childHash).inserted {
                children.append(singleChild)
            }
        }
    }

    return children
}

func buildBrowserWebContentSample(from webArea: AXUIElement, maxCharacters: Int) -> String {
    var candidateWebAreas: [AXUIElement] = [webArea]
    let nestedCandidates = findElements(withRole: "AXWebArea", from: webArea, maxDepth: 10, maxNodes: 4000, maxResults: 40)
    for candidate in nestedCandidates {
        let hash = CFHash(candidate)
        let alreadyIncluded = candidateWebAreas.contains { CFHash($0) == hash }
        if !alreadyIncluded {
            candidateWebAreas.append(candidate)
        }
    }
    if candidateWebAreas.isEmpty {
        candidateWebAreas = [webArea]
    }

    var chunks: [String] = []
    for candidate in candidateWebAreas {
        if let parameterizedText = extractWebAreaParameterizedText(candidate, maxCharacters: maxCharacters * 2),
           !parameterizedText.isEmpty {
            chunks.append(parameterizedText)
        }
        if let deepText = collectWebReadableText(from: candidate, maxDepth: 40, maxNodes: 5000, maxCharacters: maxCharacters * 2),
           !deepText.isEmpty {
            chunks.append(deepText)
        }
    }

    if !chunks.isEmpty {
        let merged = mergeTextChunks(chunks, maxCharacters: maxCharacters)
        if !merged.isEmpty {
            return merged
        }
    }

    let contentRoot = findBestWebArea(from: webArea, maxDepth: 8, maxNodes: 2200) ?? webArea
    let snippets = collectVocabularySnippets(
        from: contentRoot,
        maxDepth: 12,
        maxNodes: 3000,
        maxSnippets: 1800
    )

    var seen = Set<String>()
    var parts: [String] = []
    var currentLength = 0

    for snippet in snippets {
        let compact = snippet.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard compact.count >= 4 else { continue }
        guard !seen.contains(compact) else { continue }
        seen.insert(compact)

        let separator = parts.isEmpty ? 0 : 1
        if currentLength + separator + compact.count > maxCharacters {
            break
        }
        parts.append(compact)
        currentLength += separator + compact.count
    }

    return parts.joined(separator: "\n")
}

private func mergeTextChunks(_ chunks: [String], maxCharacters: Int) -> String {
    let ordered = chunks.sorted { $0.count > $1.count }
    var seen = Set<String>()
    var parts: [String] = []
    var currentLength = 0

    for chunk in ordered {
        let lines = chunk
            .components(separatedBy: .newlines)
            .map { line in
                line
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            .filter { !$0.isEmpty }

        for line in lines {
            guard !seen.contains(line) else { continue }
            seen.insert(line)

            let separator = parts.isEmpty ? 0 : 1
            if currentLength + separator + line.count > maxCharacters {
                return parts.joined(separator: "\n")
            }

            parts.append(line)
            currentLength += separator + line.count
        }
    }

    return parts.joined(separator: "\n")
}

private func collectWebReadableText(from root: AXUIElement, maxDepth: Int, maxNodes: Int, maxCharacters: Int) -> String? {
    let rolePreference: Set<String> = [
        "AXStaticText",
        "AXLink",
        "AXHeading",
        "AXTextArea",
        "AXCell",
        "AXListItem",
        "AXRow",
        "AXButton"
    ]
    let textAttributes: [CFString] = [
        kAXValueAttribute as CFString,
        kAXTitleAttribute as CFString,
        kAXDescriptionAttribute as CFString,
        "AXLabel" as CFString
    ]

    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var index = 0
    var visited = 0
    var pieces: [String] = []
    var seen = Set<String>()
    var currentLength = 0

    while index < queue.count && visited < maxNodes && currentLength < maxCharacters {
        let (element, depth) = queue[index]
        index += 1
        visited += 1

        let role = getAXRole(of: element)
        let shouldExtract = role == nil || rolePreference.contains(role!)
        if shouldExtract {
            for attribute in textAttributes {
                var value: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(element, attribute, &value)
                guard error == .success, let value = value else { continue }

                let texts = extractTextValuesFromAXAttribute(value)
                for text in texts {
                    let compact = text
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: .whitespacesAndNewlines)
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    guard !compact.isEmpty else { continue }
                    guard !seen.contains(compact) else { continue }
                    seen.insert(compact)

                    let separator = pieces.isEmpty ? 0 : 1
                    if currentLength + separator + compact.count > maxCharacters {
                        return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
                    }

                    pieces.append(compact)
                    currentLength += separator + compact.count
                }
            }
        }

        if depth < maxDepth {
            let children = getAXTraversalChildren(of: element)
            if !children.isEmpty {
                for child in children {
                    queue.append((child, depth + 1))
                    if queue.count >= (maxNodes * 2) {
                        break
                    }
                }
            }
        }
    }

    return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
}

private func extractWebAreaParameterizedText(_ webArea: AXUIElement, maxCharacters: Int) -> String? {
    if let fullRange = getWebAreaCharacterRange(webArea),
       let text = copyParameterizedText(from: webArea, range: fullRange),
       !text.isEmpty {
        return trimToMaximumCharacters(text, maxCharacters: maxCharacters)
    }

    if let visibleRange = getWebAreaVisibleRange(webArea),
       let text = copyParameterizedText(from: webArea, range: visibleRange),
       !text.isEmpty {
        return trimToMaximumCharacters(text, maxCharacters: maxCharacters)
    }

    return nil
}

private func getWebAreaCharacterRange(_ webArea: AXUIElement) -> CFRange? {
    if let count = getAXNumberOfCharacters(webArea) {
        return CFRange(location: 0, length: max(0, count))
    }
    return nil
}

private func getAXNumberOfCharacters(_ element: AXUIElement) -> Int? {
    var charactersValue: CFTypeRef?
    let countError = AXUIElementCopyAttributeValue(element, "AXNumberOfCharacters" as CFString, &charactersValue)
    guard countError == .success,
          let number = charactersValue as? NSNumber else {
        return nil
    }
    return number.intValue
}

private func getWebAreaVisibleRange(_ webArea: AXUIElement) -> CFRange? {
    var visibleRangeValue: CFTypeRef?
    let rangeError = AXUIElementCopyAttributeValue(webArea, "AXVisibleCharacterRange" as CFString, &visibleRangeValue)
    guard rangeError == .success,
          let visibleRangeValue = visibleRangeValue,
          CFGetTypeID(visibleRangeValue) == AXValueGetTypeID() else {
        return nil
    }

    let axRange = unsafeBitCast(visibleRangeValue, to: AXValue.self)
    guard AXValueGetType(axRange) == .cfRange else { return nil }

    var range = CFRange(location: 0, length: 0)
    guard AXValueGetValue(axRange, .cfRange, &range) else {
        return nil
    }
    return range
}

private func copyParameterizedText(from element: AXUIElement, range: CFRange) -> String? {
    var mutableRange = range
    guard let rangeValue = AXValueCreate(.cfRange, &mutableRange) else {
        return nil
    }

    var textValue: CFTypeRef?
    let stringError = AXUIElementCopyParameterizedAttributeValue(element, "AXStringForRange" as CFString, rangeValue, &textValue)
    if stringError == .success, let text = textValue as? String, !text.isEmpty {
        return text
    }

    textValue = nil
    let attributedError = AXUIElementCopyParameterizedAttributeValue(element, "AXAttributedStringForRange" as CFString, rangeValue, &textValue)
    if attributedError == .success, let attributed = textValue as? NSAttributedString, !attributed.string.isEmpty {
        return attributed.string
    }

    return nil
}

private func trimToMaximumCharacters(_ text: String, maxCharacters: Int) -> String {
    let compact = text
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    guard compact.count > maxCharacters else { return compact }
    return String(compact.prefix(maxCharacters))
}

private func getFocusedElementRawText(appElement: AXUIElement) -> String? {
    var focusedElement: CFTypeRef?
    let focusedError = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)
    guard focusedError == .success, let focusedElement = focusedElement else {
        return nil
    }

    let element = focusedElement as! AXUIElement
    let prioritizedAttributes: [CFString] = [
        kAXDescriptionAttribute as CFString,
        kAXValueAttribute as CFString,
        kAXTitleAttribute as CFString,
        kAXHelpAttribute as CFString
    ]

    var bestText: String?
    for attribute in prioritizedAttributes {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let value = value else { continue }

        let extracted = extractTextValuesFromAXAttribute(value)
        for candidate in extracted {
            let cleaned = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count >= 20 else { continue }
            if bestText == nil || cleaned.count > bestText!.count {
                bestText = cleaned
            }
        }
    }

    return bestText
}

private func getFocusedElementDescriptionSnippets(appElement: AXUIElement) -> [VocabularySnippet] {
    var focusedElement: CFTypeRef?
    let focusedError = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)
    guard focusedError == .success, let focusedElement = focusedElement else {
        return []
    }

    let element = focusedElement as! AXUIElement
    let attributes: [(name: CFString, source: VocabularySource)] = [
        ("AXLabel" as CFString, .label),
        (kAXTitleAttribute as CFString, .title),
        (kAXDescriptionAttribute as CFString, .description),
        (kAXHelpAttribute as CFString, .help),
        ("AXPlaceholderValue" as CFString, .placeholder)
    ]

    var snippets: [VocabularySnippet] = []
    for (attribute, source) in attributes {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let value = value else { continue }

        let rawTexts = extractTextValuesFromAXAttribute(value)
        var seen = Set<String>()
        for text in rawTexts {
            let cleaned = normalizeVocabularySnippet(text, source: source)
            guard !cleaned.isEmpty else { continue }
            guard seen.insert(cleaned).inserted else { continue }
            snippets.append(VocabularySnippet(text: cleaned, source: source))
        }
    }

    return snippets
}

private func getVocabularyTextAttributes(from element: AXUIElement) -> [VocabularySnippet] {
    let attributes: [(name: CFString, source: VocabularySource)] = [
        (kAXTitleAttribute as CFString, .title),
        ("AXLabel" as CFString, .label),
        (kAXDescriptionAttribute as CFString, .description),
        (kAXHelpAttribute as CFString, .help),
        ("AXPlaceholderValue" as CFString, .placeholder),
        (kAXValueAttribute as CFString, .value)
    ]

    var snippets: [VocabularySnippet] = []
    for (attribute, source) in attributes {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard error == .success, let value = value else { continue }
        let rawTexts = extractTextValuesFromAXAttribute(value)
        guard !rawTexts.isEmpty else { continue }

        var seen = Set<String>()
        for text in rawTexts {
            let cleaned = normalizeVocabularySnippet(text, source: source)
            guard !cleaned.isEmpty else { continue }
            if seen.contains(cleaned) { continue }
            seen.insert(cleaned)
            snippets.append(VocabularySnippet(text: cleaned, source: source))
        }
    }

    return snippets
}

private func normalizeVocabularySnippet(_ text: String, source: VocabularySource) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }

    let compact = trimmed
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    guard compact.count > 1 else { return "" }

    let maxLength: Int
    switch source {
    case .value:
        maxLength = appVocabularyMaxValueSnippetLength
    case .description, .title, .help:
        maxLength = appVocabularyMaxLongTextSnippetLength
    default:
        maxLength = appVocabularyMaxSnippetLength
    }
    if compact.count > maxLength {
        return String(compact.prefix(maxLength))
    }
    return compact
}

private func extractTextValuesFromAXAttribute(_ value: Any) -> [String] {
    var results: [String] = []
    appendTextValues(from: value, into: &results, depth: 0, maxDepth: 4)

    var deduped: [String] = []
    var seen = Set<String>()
    for raw in results {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { continue }
        if seen.contains(cleaned) { continue }
        seen.insert(cleaned)
        deduped.append(cleaned)
    }
    return deduped
}

private func appendTextValues(from value: Any, into results: inout [String], depth: Int, maxDepth: Int) {
    guard depth <= maxDepth else { return }

    if let str = value as? String {
        results.append(str)
        return
    }

    if let attributed = value as? NSAttributedString {
        results.append(attributed.string)
        return
    }

    if value is NSNumber || value is NSNull || value is Bool {
        return
    }

    if let array = value as? [Any] {
        for item in array {
            appendTextValues(from: item, into: &results, depth: depth + 1, maxDepth: maxDepth)
        }
        return
    }

    if let nsArray = value as? NSArray {
        for item in nsArray {
            appendTextValues(from: item, into: &results, depth: depth + 1, maxDepth: maxDepth)
        }
        return
    }

    if let dict = value as? [String: Any] {
        for dictValue in dict.values {
            appendTextValues(from: dictValue, into: &results, depth: depth + 1, maxDepth: maxDepth)
        }
        return
    }

    if let nsDict = value as? NSDictionary {
        for dictValue in nsDict.allValues {
            appendTextValues(from: dictValue, into: &results, depth: depth + 1, maxDepth: maxDepth)
        }
        return
    }

    if let object = value as? NSObject {
        let candidateSelectors = ["label", "value", "title", "string", "attributedValue", "attributedString"]
        for selectorName in candidateSelectors {
            let selector = NSSelectorFromString(selectorName)
            guard object.responds(to: selector), let unmanaged = object.perform(selector) else { continue }
            appendTextValues(from: unmanaged.takeUnretainedValue(), into: &results, depth: depth + 1, maxDepth: maxDepth)
        }
    }
}

private func extractVocabularyTokens(
    from snippets: [VocabularySnippet],
    maxTokens: Int,
    isInputFocused: Bool,
    isBrowserApp: Bool
) -> [String] {
    let tokenRegex = try? NSRegularExpression(pattern: "\\b[\\p{L}_][\\p{L}\\p{N}_]{1,}\\b", options: [])
    let identifierRegex = try? NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}_-])(?:--)?[\\p{L}_][\\p{L}\\p{N}_-]{1,}(?:\\.[\\p{L}\\p{N}_-]+)*(?![\\p{L}\\p{N}_-])",
        options: []
    )
    let nlSignals = buildNaturalLanguageTokenSignals(from: snippets)
    let observations = snippets.flatMap { snippet in
        extractVocabularyObservations(
            from: snippet,
            tokenRegex: tokenRegex,
            identifierRegex: identifierRegex,
            nlSignals: nlSignals
        )
    }

    var observationStats: [String: VocabularyObservationStats] = [:]
    for observation in observations {
        var stats = observationStats[observation.key] ?? VocabularyObservationStats()
        stats.count += 1
        stats.sourceKinds.insert(observation.source)
        stats.snippetFingerprints.insert(observation.snippetFingerprint)
        stats.snippetSourceFingerprints.insert(observation.snippetSourceFingerprint)
        stats.hasNamedEntitySignal = stats.hasNamedEntitySignal || observation.isNamedEntity
        stats.hasNounSignal = stats.hasNounSignal || observation.isNoun
        stats.hasNonContentSignal = stats.hasNonContentSignal || observation.isNonContentWord
        stats.hasCodeContextSignal = stats.hasCodeContextSignal || observation.codeContextBonus > 0
        observationStats[observation.key] = stats
    }

    var candidates: [String: VocabularyCandidate] = [:]
    for observation in observations {
        guard let stats = observationStats[observation.key] else { continue }
        guard shouldAdmitVocabularyToken(observation.token, stats: stats) else { continue }

        let signal = nlSignals[observation.key] ?? NaturalLanguageTokenSignal()
        let tokenScore = scoreVocabularyToken(
            observation,
            stats: stats,
            isInputFocused: isInputFocused,
            isBrowserApp: isBrowserApp,
            nlSignal: signal
        )
        upsertVocabularyCandidate(
            observation: observation,
            score: tokenScore,
            stats: stats,
            candidates: &candidates
        )
    }

    let sorted = candidates.values.sorted {
        if $0.totalScore != $1.totalScore { return $0.totalScore > $1.totalScore }
        if $0.sourceKinds.count != $1.sourceKinds.count { return $0.sourceKinds.count > $1.sourceKinds.count }
        if $0.count != $1.count { return $0.count > $1.count }
        return $0.bestToken.localizedCaseInsensitiveCompare($1.bestToken) == .orderedAscending
    }

    return sorted
        .filter(shouldKeepVocabularyCandidate)
        .prefix(maxTokens)
        .map { $0.bestToken }
}

func extractVocabularyTokensForTesting(
    snippets: [(text: String, source: String)],
    maxTokens: Int = appVocabularyMaxOutputTokens,
    isInputFocused: Bool = false,
    isBrowserApp: Bool = false
) -> [String] {
    let mappedSnippets = snippets.compactMap { snippet -> VocabularySnippet? in
        guard let source = vocabularySource(testName: snippet.source) else { return nil }
        return VocabularySnippet(text: snippet.text, source: source)
    }
    return extractVocabularyTokens(
        from: mappedSnippets,
        maxTokens: maxTokens,
        isInputFocused: isInputFocused,
        isBrowserApp: isBrowserApp
    )
}

private func extractVocabularyObservations(
    from snippet: VocabularySnippet,
    tokenRegex: NSRegularExpression?,
    identifierRegex: NSRegularExpression?,
    nlSignals: [String: NaturalLanguageTokenSignal]
) -> [VocabularyObservation] {
    let range = NSRange(snippet.text.startIndex..., in: snippet.text)
    var observations: [VocabularyObservation] = []
    var seen = Set<String>()
    let snippetFingerprint = vocabularySnippetFingerprint(snippet.text)

    for regex in [tokenRegex, identifierRegex].compactMap({ $0 }) {
        for match in regex.matches(in: snippet.text, options: [], range: range) {
            guard let tokenRange = Range(match.range, in: snippet.text) else { continue }
            let rawToken = String(snippet.text[tokenRange])
            let normalizedTokens = normalizeVocabularyTokens(rawToken)
            guard !normalizedTokens.isEmpty else { continue }

            let isSentenceStart = isLikelySentenceStartToken(in: snippet.text, matchRange: match.range)
            let contextBonus = codeContextBonus(in: snippet.text, matchRange: match.range)
            for token in normalizedTokens {
                if isContractionFragmentToken(in: snippet.text, matchRange: match.range, token: token) {
                    continue
                }
                guard shouldKeepVocabularyToken(token) else { continue }
                let key = token.lowercased()
                let dedupeKey = "\(match.range.location):\(match.range.length):\(key)"
                guard seen.insert(dedupeKey).inserted else { continue }

                let signal = nlSignals[key] ?? NaturalLanguageTokenSignal()
                observations.append(
                    VocabularyObservation(
                        token: token,
                        key: key,
                        source: snippet.source,
                        snippetFingerprint: snippetFingerprint,
                        snippetSourceFingerprint: "\(snippetFingerprint)#\(sourceFingerprintName(snippet.source))",
                        isSentenceStart: isSentenceStart,
                        isNamedEntity: signal.isNamedEntity,
                        isNoun: signal.isNoun,
                        isNonContentWord: signal.nonContentPenalty > 0,
                        isCommonDictionaryWord: isLikelyCommonDictionaryWord(token),
                        codeContextBonus: contextBonus
                    )
                )
            }
        }
    }

    return observations
}

private func shouldKeepVocabularyToken(_ token: String) -> Bool {
    if token.count < 2 {
        return false
    }

    let trimmedToken = token.hasPrefix("--") ? String(token.dropFirst(2)) : token
    guard trimmedToken.count >= 2 else { return false }

    let lowercase = trimmedToken.lowercased()
    if appVocabularyStopWords.contains(lowercase) {
        return false
    }

    if lowercase.hasPrefix("ax") {
        return false
    }

    if lowercase.hasPrefix("http") || lowercase.hasPrefix("www") {
        return false
    }

    if trimmedToken.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) {
        return false
    }

    if isLikelyInternalUIToken(trimmedToken) {
        return false
    }

    if trimmedToken.count <= 2 {
        return appVocabularyAllowedShortAcronyms.contains(trimmedToken.uppercased())
    }

    return true
}

private func shouldAdmitVocabularyToken(_ token: String, stats: VocabularyObservationStats) -> Bool {
    let trimmedToken = token.hasPrefix("--") ? String(token.dropFirst(2)) : token
    let hasRepeatedMentions = hasRepeatedMentionsWithinSameSnippet(stats)
    let isCommonDictionaryWord = isLikelyCommonDictionaryWord(trimmedToken)
    let isGenericProseNoiseWord = isGenericProseNoiseWord(trimmedToken)

    if token.hasPrefix("--") {
        return true
    }

    if looksIdentifierLike(trimmedToken) {
        return true
    }

    if hasMixedCaps(trimmedToken) {
        return true
    }

    let hasLetter = trimmedToken.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    if hasLetter && trimmedToken == trimmedToken.uppercased() && trimmedToken.count >= 2 {
        return true
    }

    if trimmedToken.first?.isUppercase == true {
        if stats.sourceKinds.contains(.appName) || stats.sourceKinds.contains(.windowTitle) {
            return true
        }
        if stats.hasCodeContextSignal {
            return true
        }
        if stats.hasNonContentSignal {
            return hasRepeatedMentions
        }
        if stats.hasNamedEntitySignal && !isCommonDictionaryWord {
            return true
        }
        return hasRepeatedMentions
    }

    if stats.hasNamedEntitySignal || stats.hasCodeContextSignal {
        return true
    }

    if isGenericProseNoiseWord {
        return hasRepeatedMentions
    }

    if isCommonDictionaryWord {
        return hasRepeatedMentions
    }

    if !stats.hasNonContentSignal && trimmedToken.count >= 4 {
        return true
    }

    if stats.hasNounSignal && !stats.hasNonContentSignal && hasRepeatedMentions {
        return true
    }

    return hasRepeatedMentions
}

private func scoreVocabularyToken(
    _ observation: VocabularyObservation,
    stats: VocabularyObservationStats,
    isInputFocused: Bool,
    isBrowserApp: Bool,
    nlSignal: NaturalLanguageTokenSignal
) -> Int {
    let token = observation.token
    let source = observation.source
    let repeatedMentionCount = max(0, stats.count - stats.snippetSourceFingerprints.count)
    let isGenericProseNoiseWord = isGenericProseNoiseWord(token)
    var score = baseScore(for: source)

    if token.first?.isUppercase == true {
        score += 2
    } else {
        if source == .value || source == .description {
            score += 0
        } else {
            score -= 2
        }
    }

    if looksIdentifierLike(token) {
        score += 5
    }

    if hasMixedCaps(token) {
        score += 3
    }

    if token == token.uppercased(), token.count <= 8 {
        score += 2
    }

    if token.hasPrefix("--") {
        score += 4
    }

    if token.contains("-") {
        score += 2
    }

    if observation.codeContextBonus > 0 {
        score += observation.codeContextBonus
    }

    if token == token.lowercased() && token.count > 3 {
        if source == .value || source == .description {
            score -= 1
        } else {
            score -= 3
        }
    }

    if isLikelyCommonDictionaryWord(token) &&
        !looksIdentifierLike(token) &&
        !hasMixedCaps(token) &&
        repeatedMentionCount == 0 {
        score -= observation.isSentenceStart ? 3 : 2
    } else if token == token.lowercased() &&
        !looksIdentifierLike(token) &&
        !hasMixedCaps(token) &&
        !observation.isNonContentWord {
        score += 2
    }

    if repeatedMentionCount > 0 {
        score += min(2, repeatedMentionCount)
        if token == token.lowercased(), token.count >= 5 {
            score += 1
        }
    }

    if isGenericProseNoiseWord &&
        !looksIdentifierLike(token) &&
        !hasMixedCaps(token) &&
        !observation.isNamedEntity &&
        observation.codeContextBonus == 0 {
        score -= repeatedMentionCount > 0 ? 1 : 3
    }

    if stats.snippetFingerprints.count >= 2 {
        score += 1
    }

    let sentenceStartProtected =
        looksIdentifierLike(token) ||
        hasMixedCaps(token) ||
        isAllowedShortAcronym(token) ||
        observation.isNamedEntity ||
        repeatedMentionCount > 0 ||
        stats.snippetFingerprints.count >= 2 ||
        observation.codeContextBonus > 0
    if isProseHeavySource(source) && observation.isSentenceStart && !sentenceStartProtected {
        score -= token.first?.isUppercase == true ? 4 : 3
    }

    if !isInputFocused && (source == .label || source == .title || source == .placeholder) {
        score -= 2
    }

    if isBrowserApp && !isInputFocused {
        if source == .appName {
            score -= 5
        } else if source == .windowTitle {
            score -= 2
        }
    }

    if isBrowserApp && !looksIdentifierLike(token) {
        score += nlSignal.bonus
    } else {
        score += (nlSignal.bonus / 2)
    }

    let shouldSuppressForLexicalNoise =
        nlSignal.nonContentPenalty > 0 &&
        !looksIdentifierLike(token) &&
        !hasMixedCaps(token) &&
        !(repeatedMentionCount > 0 && token == token.lowercased() && token.count >= 5)
    if shouldSuppressForLexicalNoise {
        score -= observation.isSentenceStart ? (nlSignal.nonContentPenalty + 1) : nlSignal.nonContentPenalty
    }

    return score
}

private func baseScore(for source: VocabularySource) -> Int {
    switch source {
    case .appName: return 8
    case .windowTitle: return 6
    case .title: return 4
    case .label: return 4
    case .placeholder: return 3
    case .description: return 4
    case .help: return 2
    case .value: return 5
    }
}

private func looksIdentifierLike(_ token: String) -> Bool {
    if token.contains("_") {
        return true
    }

    if token.contains("-") {
        return true
    }

    let hasUppercase = token.contains { $0.isUppercase }
    let hasLowercase = token.contains { $0.isLowercase }
    if hasUppercase && hasLowercase {
        return true // camelCase / PascalCase
    }

    let hasLetter = token.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    let hasDigit = token.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
    if hasLetter && hasDigit {
        return true
    }

    return false
}

private func upsertVocabularyCandidate(
    observation: VocabularyObservation,
    score: Int,
    stats: VocabularyObservationStats,
    candidates: inout [String: VocabularyCandidate]
) {
    let key = observation.key
    let baseContribution = max(-3, min(score, 8))
    if var existing = candidates[key] {
        existing.count += 1
        existing.sourceKinds.insert(observation.source)
        let isNewSnippet = existing.snippetFingerprints.insert(observation.snippetFingerprint).inserted
        let isNewSnippetSource = existing.snippetSourceFingerprints.insert(observation.snippetSourceFingerprint).inserted
        let contribution: Int
        if isNewSnippet {
            contribution = baseContribution
        } else if isNewSnippetSource {
            contribution = 0
        } else if stats.hasCodeContextSignal || looksIdentifierLike(observation.token) || observation.isNamedEntity {
            contribution = 1
        } else {
            contribution = 0
        }
        existing.totalScore += contribution
        existing.sentenceStartHits += observation.isSentenceStart ? 1 : 0
        existing.hasNamedEntitySignal = existing.hasNamedEntitySignal || observation.isNamedEntity || stats.hasNamedEntitySignal
        existing.hasStructuredSignal = existing.hasStructuredSignal || looksIdentifierLike(observation.token) || hasMixedCaps(observation.token)
        existing.hasCodeContextSignal = existing.hasCodeContextSignal || observation.codeContextBonus > 0 || stats.hasCodeContextSignal
        existing.hasCommonDictionarySignal = existing.hasCommonDictionarySignal || observation.isCommonDictionaryWord
        existing.hasRepeatedSnippetSignal = existing.hasRepeatedSnippetSignal || hasRepeatedMentionsWithinSameSnippet(stats)
        if score > existing.bestSingleScore {
            existing.bestSingleScore = score
            existing.bestToken = observation.token
        }
        candidates[key] = existing
    } else {
        candidates[key] = VocabularyCandidate(
            bestToken: observation.token,
            bestSingleScore: score,
            totalScore: baseContribution,
            count: 1,
            sourceKinds: [observation.source],
            snippetFingerprints: [observation.snippetFingerprint],
            snippetSourceFingerprints: [observation.snippetSourceFingerprint],
            sentenceStartHits: observation.isSentenceStart ? 1 : 0,
            hasNamedEntitySignal: observation.isNamedEntity || stats.hasNamedEntitySignal,
            hasStructuredSignal: looksIdentifierLike(observation.token) || hasMixedCaps(observation.token),
            hasCodeContextSignal: observation.codeContextBonus > 0 || stats.hasCodeContextSignal,
            hasCommonDictionarySignal: observation.isCommonDictionaryWord,
            hasRepeatedSnippetSignal: hasRepeatedMentionsWithinSameSnippet(stats)
        )
    }
}

private func shouldKeepVocabularyCandidate(_ candidate: VocabularyCandidate) -> Bool {
    let token = candidate.bestToken
    let isCommonDictionaryWord = isLikelyCommonDictionaryWord(token)
    let isGenericProseNoiseWord = isGenericProseNoiseWord(token)
    let isStructured =
        token.hasPrefix("--") ||
        looksIdentifierLike(token) ||
        hasMixedCaps(token) ||
        isAllowedShortAcronym(token) ||
        candidate.hasStructuredSignal ||
        candidate.hasCodeContextSignal
    let isPlainTitlecase = token.first?.isUppercase == true && !isStructured && token != token.uppercased()
    let comesFromAppIdentity =
        candidate.sourceKinds.contains(.appName) || candidate.sourceKinds.contains(.windowTitle)

    if isPlainTitlecase &&
        isCommonDictionaryWord &&
        !comesFromAppIdentity &&
        !candidate.hasCodeContextSignal &&
        candidate.snippetFingerprints.count == 1 {
        return false
    }

    if isStructured {
        return candidate.totalScore >= 3
    }

    if candidate.hasNamedEntitySignal {
        let isOnlySentenceStartEvidence =
            candidate.sentenceStartHits >= candidate.count &&
            candidate.snippetFingerprints.count == 1 &&
            !candidate.hasCodeContextSignal
        return candidate.totalScore >= (isOnlySentenceStartEvidence ? 5 : 3)
    }

    if isGenericProseNoiseWord &&
        !comesFromAppIdentity &&
        !candidate.hasCodeContextSignal &&
        !candidate.hasRepeatedSnippetSignal &&
        candidate.snippetFingerprints.count < 2 {
        return false
    }

    if candidate.snippetFingerprints.count >= 2 {
        return candidate.totalScore >= 3
    }

    return candidate.totalScore >= 5
}

private func buildNaturalLanguageTokenSignals(from snippets: [VocabularySnippet]) -> [String: NaturalLanguageTokenSignal] {
    var signals: [String: NaturalLanguageTokenSignal] = [:]

    for snippet in snippets {
        guard !snippet.text.isEmpty else { continue }
        let text = snippet.text
        let fullRange = text.startIndex..<text.endIndex

        let lexicalTagger = NLTagger(tagSchemes: [.lexicalClass])
        lexicalTagger.string = text
        lexicalTagger.enumerateTags(in: fullRange, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            guard let tag = tag else { return true }
            if tag == .noun {
                let token = String(text[range])
                addNaturalLanguageSignal(for: token, marksAsNoun: true, signals: &signals)
            } else if isNonContentLexicalTag(tag) {
                let token = String(text[range])
                addNaturalLanguageSignal(for: token, nonContentPenalty: 3, signals: &signals)
            }
            return true
        }

        let nameTagger = NLTagger(tagSchemes: [.nameType])
        nameTagger.string = text
        nameTagger.enumerateTags(in: fullRange, unit: .word, scheme: .nameType, options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            guard let tag = tag else { return true }
            if tag == .personalName || tag == .placeName || tag == .organizationName {
                let token = String(text[range])
                addNaturalLanguageSignal(for: token, amount: 4, marksAsNamedEntity: true, signals: &signals)
            }
            return true
        }
    }

    return signals
}

private func addNaturalLanguageSignal(
    for token: String,
    amount: Int = 0,
    marksAsNoun: Bool = false,
    marksAsNamedEntity: Bool = false,
    nonContentPenalty: Int = 0,
    signals: inout [String: NaturalLanguageTokenSignal]
) {
    for normalized in normalizeVocabularyTokens(token) {
        let key = normalized.lowercased()
        var signal = signals[key] ?? NaturalLanguageTokenSignal()
        signal.bonus += amount
        signal.isNoun = signal.isNoun || marksAsNoun
        signal.isNamedEntity = signal.isNamedEntity || marksAsNamedEntity
        signal.nonContentPenalty += nonContentPenalty
        signals[key] = signal
    }
}

private func normalizeVocabularyTokens(_ token: String) -> [String] {
    let preservedPrefixes = token.hasPrefix("--") ? "--" : ""
    var normalized = token
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`.,:;!?()[]{}<>"))
        .trimmingCharacters(in: .whitespacesAndNewlines)

    if preservedPrefixes == "--", !normalized.hasPrefix("--") {
        normalized = "--" + normalized
    }

    if normalized.hasPrefix("@") || normalized.hasPrefix("$") || normalized.hasPrefix(":") {
        normalized.removeFirst()
    }

    if normalized.contains("::") {
        return normalized
            .components(separatedBy: "::")
            .flatMap { normalizeVocabularyTokens($0) }
    }

    guard normalized.count >= 2 else { return [] }
    return [normalized]
}

private func codeContextBonus(in text: String, matchRange: NSRange) -> Int {
    let nsText = text as NSString
    let immediateBefore = matchRange.location > 0
        ? nsText.substring(with: NSRange(location: matchRange.location - 1, length: 1))
        : ""
    let immediateAfterLocation = matchRange.location + matchRange.length

    let prefixStart = max(0, matchRange.location - 2)
    let prefixLength = matchRange.location - prefixStart
    let nearbyPrefix = prefixLength > 0
        ? nsText.substring(with: NSRange(location: prefixStart, length: prefixLength))
        : ""

    let suffixLength = min(24, max(0, nsText.length - immediateAfterLocation))
    let nearbySuffix = suffixLength > 0
        ? nsText.substring(with: NSRange(location: immediateAfterLocation, length: suffixLength))
        : ""

    var bonus = 0
    if immediateBefore == "@" || immediateBefore == "$" || immediateBefore == ":" {
        bonus += 3
    }
    if nearbyPrefix.hasSuffix("::") || nearbySuffix.hasPrefix("::") {
        bonus += 3
    }
    let trimmedSuffix = String(nearbySuffix.drop(while: { $0.isWhitespace }))
    if trimmedSuffix.first == "(" {
        bonus += 4
    }
    if trimmedSuffix.first == "<", trimmedSuffix.contains(">") {
        bonus += 2
    }
    if immediateBefore == "." {
        bonus += 2
    }

    return bonus
}

private func isAllowedShortAcronym(_ token: String) -> Bool {
    let trimmedToken = token.hasPrefix("--") ? String(token.dropFirst(2)) : token
    return appVocabularyAllowedShortAcronyms.contains(trimmedToken.uppercased())
}

private func isProseHeavySource(_ source: VocabularySource) -> Bool {
    switch source {
    case .value, .description, .help, .title, .windowTitle:
        return true
    case .appName, .label, .placeholder:
        return false
    }
}

private func vocabularySource(testName: String) -> VocabularySource? {
    switch testName.lowercased() {
    case "appname": return .appName
    case "windowtitle": return .windowTitle
    case "title": return .title
    case "label": return .label
    case "placeholder": return .placeholder
    case "description": return .description
    case "help": return .help
    case "value": return .value
    default: return nil
    }
}

private func sourceFingerprintName(_ source: VocabularySource) -> String {
    switch source {
    case .appName: return "appName"
    case .windowTitle: return "windowTitle"
    case .title: return "title"
    case .label: return "label"
    case .placeholder: return "placeholder"
    case .description: return "description"
    case .help: return "help"
    case .value: return "value"
    }
}

private func vocabularySnippetFingerprint(_ text: String) -> String {
    text
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
}

private func loadAppVocabularyCommonDictionaryWords() -> Set<String> {
    let paths = ["/usr/share/dict/words", "/usr/share/dict/web2"]
    var words = Set<String>()

    for path in paths {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
        for line in content.split(whereSeparator: \.isNewline) {
            let word = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard word.count >= 3 else { continue }
            words.insert(word)
        }
    }

    return words
}

private func isLikelyCommonDictionaryWord(_ token: String) -> Bool {
    let lowercase = token.lowercased()
    for variant in dictionaryLookupVariants(for: lowercase) {
        if appVocabularyCommonDictionaryWords.contains(variant) {
            return true
        }
    }
    return false
}

private func dictionaryLookupVariants(for token: String) -> [String] {
    var variants = Set<String>([token])

    if token.hasSuffix("ies"), token.count > 4 {
        variants.insert(String(token.dropLast(3)) + "y")
    }

    if token.hasSuffix("es"), token.count > 4 {
        variants.insert(String(token.dropLast(2)))
    }

    if token.hasSuffix("s"), token.count > 3 {
        variants.insert(String(token.dropLast()))
    }

    if token.hasSuffix("ing"), token.count > 5 {
        variants.insert(String(token.dropLast(3)))
    }

    if token.hasSuffix("ed"), token.count > 4 {
        variants.insert(String(token.dropLast(2)))
    }

    return Array(variants)
}

private func hasRepeatedMentionsWithinSameSnippet(_ stats: VocabularyObservationStats) -> Bool {
    stats.count > stats.snippetSourceFingerprints.count
}

private func isGenericProseNoiseWord(_ token: String) -> Bool {
    appVocabularyGenericProseNoiseWords.contains(token.lowercased())
}

private func isContractionFragmentToken(in text: String, matchRange: NSRange, token: String) -> Bool {
    let nsText = text as NSString
    let apostrophes = CharacterSet(charactersIn: "'\u{2019}")
    let suffixes = ["t", "s", "re", "ve", "ll", "d", "m"]

    let afterLocation = matchRange.location + matchRange.length
    if afterLocation < nsText.length {
        let afterChar = nsText.substring(with: NSRange(location: afterLocation, length: 1))
        if afterChar.rangeOfCharacter(from: apostrophes) != nil {
            let suffixStart = afterLocation + 1
            if suffixStart < nsText.length {
                let suffixLength = min(3, nsText.length - suffixStart)
                let suffixSlice = nsText.substring(with: NSRange(location: suffixStart, length: suffixLength)).lowercased()
                if suffixes.contains(where: { suffixSlice.hasPrefix($0) }) {
                    return true
                }
            }
        }
    }

    if matchRange.location > 0 {
        let beforeChar = nsText.substring(with: NSRange(location: matchRange.location - 1, length: 1))
        if beforeChar.rangeOfCharacter(from: apostrophes) != nil {
            let lowercase = token.lowercased()
            if suffixes.contains(where: { lowercase == $0 || lowercase.hasPrefix($0) }) {
                return true
            }
        }
    }

    return false
}

private func isNonContentLexicalTag(_ tag: NLTag) -> Bool {
    switch tag {
    case .verb, .adverb, .pronoun, .determiner, .preposition, .conjunction, .particle, .interjection:
        return true
    default:
        return false
    }
}

private func hasMixedCaps(_ token: String) -> Bool {
    let hasUppercase = token.contains { $0.isUppercase }
    let hasLowercase = token.contains { $0.isLowercase }
    return hasUppercase && hasLowercase
}

// treat newline, or a period followed by whitespace (space/return/tab etc.) as sentence start
func isLikelySentenceStartToken(in text: String, matchRange: NSRange) -> Bool {
    guard matchRange.location != 0 else { return true }

    let nsText = text as NSString
    var idx = matchRange.location - 1

    // back-skip whitespace to find the *true* preceding character
    while idx >= 0 {
        let char = nsText.substring(with: NSRange(location: idx, length: 1)).utf16.first!
        if CharacterSet.whitespacesAndNewlines.contains(Unicode.Scalar(char)!) {
            idx -= 1
            continue
        }
        break
    }
    guard idx >= 0 else { return true } // nothing but whitespace
    let prev = nsText.substring(with: NSRange(location: idx, length: 1))
    return ([".", "!", "?", ":", ";"].contains(prev)) ||
           prev.rangeOfCharacter(from: CharacterSet.newlines) != nil
}

private func isLikelyInternalUIToken(_ token: String) -> Bool {
    if token.hasPrefix("_") {
        return true
    }

    let internalPrefixes = ["NS", "SF", "AX", "UI", "WK", "CG", "CF", "MTK"]
    for prefix in internalPrefixes where token.hasPrefix(prefix) && token.count > prefix.count + 3 {
        if token.contains(where: { $0.isUppercase }) {
            return true
        }
    }

    let internalSuffixes = [
        "View", "Window", "Controller", "Editor", "Split", "Scroll", "Cell",
        "Button", "Field", "Toolbar", "Outline", "Table", "Collection", "Detached"
    ]
    for suffix in internalSuffixes where token.hasSuffix(suffix) {
        return true
    }

    return false
}
