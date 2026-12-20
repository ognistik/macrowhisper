import Foundation
import Cocoa

private let contextIgnorableScalarValues: Set<UInt32> = [
    0xFFFC, // object replacement character
    0x200B, // zero-width space
    0x200C, // zero-width non-joiner
    0x200D, // zero-width joiner
    0x2060, // word joiner
    0xFEFF  // zero-width no-break space / BOM
]

let runtimeClipboardContextLockedKey = "_mwClipboardContextLocked"
let runtimeCopyActionLiveContextKey = "_mwCopyActionLiveContext"

private let copyActionLiveContextPlaceholderKeys: Set<String> = [
    "selectedText",
    "clipboardContext",
    "frontApp",
    "frontAppUrl",
    "appContext",
    "appVocabulary"
]

private func shouldUseCopyActionLiveContextOnly(metaJson: [String: Any], key: String) -> Bool {
    guard (metaJson[runtimeCopyActionLiveContextKey] as? Bool) == true else {
        return false
    }
    return copyActionLiveContextPlaceholderKeys.contains(key)
}

func sanitizeContextPlaceholderValue(_ value: String) -> String {
    let filteredScalars = value.unicodeScalars.filter { scalar in
        if contextIgnorableScalarValues.contains(scalar.value) {
            return false
        }
        if CharacterSet.controlCharacters.contains(scalar),
           !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return false
        }
        return true
    }

    return String(String.UnicodeScalarView(filteredScalars))
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

struct PlaceholderProcessingResult {
    let text: String
}

private enum PlaceholderTransform: String {
    case uppercase
    case lowercase
    case uppercaseFirst
    case lowercaseFirst
    case camelCase
    case pascalCase
    case snakeCase
    case kebabCase
    case altCase
    case altCaseUpperFirst = "altCase:upperFirst"
    case randomCase
    case trim
    case titleCase
    case titleCaseEn = "titleCase:en"
    case titleCaseEs = "titleCase:es"
    case titleCaseFr = "titleCase:fr"
    case titleCaseAll = "titleCase:all"
    case ensureSentence
}

private extension PlaceholderTransform {
    static func fromUserInput(_ raw: String) -> PlaceholderTransform? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return Self.allCasesByNormalizedName[normalized]
    }

    private static let allCasesByNormalizedName: [String: PlaceholderTransform] = {
        let allCases: [PlaceholderTransform] = [
            .uppercase,
            .lowercase,
            .uppercaseFirst,
            .lowercaseFirst,
            .camelCase,
            .pascalCase,
            .snakeCase,
            .kebabCase,
            .altCase,
            .altCaseUpperFirst,
            .randomCase,
            .trim,
            .titleCase,
            .titleCaseEn,
            .titleCaseEs,
            .titleCaseFr,
            .titleCaseAll,
            .ensureSentence
        ]
        var lookup: [String: PlaceholderTransform] = [:]
        for transform in allCases {
            lookup[transform.rawValue.lowercased()] = transform
        }
        return lookup
    }()
}

private func lowercasingFirstLetterForPlaceholder(_ text: String) -> String {
    var result = text
    for index in result.indices {
        let character = result[index]
        let charString = String(character)
        if charString.rangeOfCharacter(from: .letters) != nil {
            result.replaceSubrange(index...index, with: charString.lowercased())
            break
        }
    }
    return result
}

private func uppercasingFirstLetterForPlaceholder(_ text: String) -> String {
    var result = text
    for index in result.indices {
        let character = result[index]
        let charString = String(character)
        if charString.rangeOfCharacter(from: .letters) != nil {
            result.replaceSubrange(index...index, with: charString.uppercased())
            break
        }
    }
    return result
}

private func isSkippableTrailingWrapperForPlaceholder(_ character: Character) -> Bool {
    let trailingWrappers = #"*_~`)]}>"'”’»›"#
    return trailingWrappers.contains(character)
}

private func hasTerminalSentencePunctuationForPlaceholder(_ text: String) -> Bool {
    for character in text.reversed() {
        if character.isWhitespace {
            continue
        }
        if isSkippableTrailingWrapperForPlaceholder(character) {
            continue
        }
        return ".!?,;:…".contains(character)
    }
    return false
}

private func ensureSentenceCasingAndPunctuationForPlaceholder(_ text: String) -> String {
    var output = uppercasingFirstLetterForPlaceholder(text)
    if !hasTerminalSentencePunctuationForPlaceholder(output) {
        output += "."
    }
    return output
}

private var placeholderIdentifierWordRegex: NSRegularExpression? {
    try? NSRegularExpression(pattern: #"[[:alpha:][:digit:]]+"#)
}

private func characterIsLetterForPlaceholder(_ character: Character) -> Bool {
    String(character).rangeOfCharacter(from: .letters) != nil
}

private func characterIsDigitForPlaceholder(_ character: Character) -> Bool {
    String(character).rangeOfCharacter(from: .decimalDigits) != nil
}

private func characterIsUppercaseLetterForPlaceholder(_ character: Character) -> Bool {
    let scalarSet = CharacterSet.uppercaseLetters
    return String(character).unicodeScalars.contains { scalarSet.contains($0) }
}

private func characterIsLowercaseLetterForPlaceholder(_ character: Character) -> Bool {
    let scalarSet = CharacterSet.lowercaseLetters
    return String(character).unicodeScalars.contains { scalarSet.contains($0) }
}

private func splitIdentifierTokenForPlaceholder(_ token: String) -> [String] {
    let characters = Array(token)
    guard !characters.isEmpty else { return [] }
    if characters.count == 1 { return [token] }

    var boundaries: [Int] = [0]
    for index in 1..<characters.count {
        let previous = characters[index - 1]
        let current = characters[index]
        let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil

        let previousIsLower = characterIsLowercaseLetterForPlaceholder(previous)
        let previousIsUpper = characterIsUppercaseLetterForPlaceholder(previous)
        let previousIsLetter = characterIsLetterForPlaceholder(previous)
        let previousIsDigit = characterIsDigitForPlaceholder(previous)

        let currentIsUpper = characterIsUppercaseLetterForPlaceholder(current)
        let currentIsLetter = characterIsLetterForPlaceholder(current)
        let currentIsDigit = characterIsDigitForPlaceholder(current)

        let nextIsLower = next.map(characterIsLowercaseLetterForPlaceholder) ?? false

        let shouldBreak =
            (previousIsLower && currentIsUpper) ||
            (previousIsLetter && currentIsDigit) ||
            (previousIsDigit && currentIsLetter) ||
            (previousIsUpper && currentIsUpper && nextIsLower)

        if shouldBreak {
            boundaries.append(index)
        }
    }
    boundaries.append(characters.count)

    var parts: [String] = []
    for index in 0..<(boundaries.count - 1) {
        let start = boundaries[index]
        let end = boundaries[index + 1]
        guard start < end else { continue }
        parts.append(String(characters[start..<end]))
    }
    return parts
}

private func normalizedIdentifierWordsForPlaceholder(_ text: String) -> [String] {
    guard let regex = placeholderIdentifierWordRegex else {
        return text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    let matches = regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    var words: [String] = []

    for match in matches {
        guard let range = Range(match.range, in: text) else { continue }
        let token = String(text[range])
        words.append(contentsOf: splitIdentifierTokenForPlaceholder(token))
    }

    return words.filter { !$0.isEmpty }
}

private func capitalizeWordTokenForPlaceholder(_ token: String, locale: Locale) -> String {
    uppercasingFirstLetterForPlaceholder(token.lowercased(with: locale))
}

private func applyCamelOrPascalCaseForPlaceholder(_ text: String, locale: Locale, uppercaseFirstToken: Bool) -> String {
    let words = normalizedIdentifierWordsForPlaceholder(text)
    guard !words.isEmpty else { return text }

    var output = ""
    for (index, word) in words.enumerated() {
        if index == 0 && !uppercaseFirstToken {
            output += word.lowercased(with: locale)
        } else {
            output += capitalizeWordTokenForPlaceholder(word, locale: locale)
        }
    }
    return output
}

private func applyDelimitedLowercaseCaseForPlaceholder(_ text: String, locale: Locale, delimiter: String) -> String {
    let words = normalizedIdentifierWordsForPlaceholder(text)
    guard !words.isEmpty else { return text }
    return words
        .map { $0.lowercased(with: locale) }
        .joined(separator: delimiter)
}

private func applyAlternatingCaseForPlaceholder(_ text: String, locale: Locale, startsUppercase: Bool) -> String {
    var result = ""
    var shouldUppercase = startsUppercase
    for character in text {
        let string = String(character)
        if string.rangeOfCharacter(from: .letters) != nil {
            result += shouldUppercase ? string.uppercased(with: locale) : string.lowercased(with: locale)
            shouldUppercase.toggle()
        } else {
            result += string
        }
    }
    return result
}

private func applyRandomCaseForPlaceholder(_ text: String, locale: Locale) -> String {
    var result = ""
    for character in text {
        let string = String(character)
        if string.rangeOfCharacter(from: .letters) != nil {
            result += Bool.random() ? string.uppercased(with: locale) : string.lowercased(with: locale)
        } else {
            result += string
        }
    }
    return result
}

private func applyPlaceholderTransform(_ value: String, transformName: String, placeholderKey: String) -> String {
    guard !value.isEmpty else {
        return value
    }

    guard let transform = PlaceholderTransform.fromUserInput(transformName) else {
        logWarning("[PlaceholderTransform] Unsupported transform '\(transformName)' for placeholder '\(placeholderKey)' - skipping")
        return value
    }

    let locale = Locale.current
    switch transform {
    case .uppercase:
        return value.uppercased(with: locale)
    case .lowercase:
        return value.lowercased(with: locale)
    case .uppercaseFirst:
        return uppercasingFirstLetterForPlaceholder(value)
    case .lowercaseFirst:
        return lowercasingFirstLetterForPlaceholder(value)
    case .camelCase:
        return applyCamelOrPascalCaseForPlaceholder(value, locale: locale, uppercaseFirstToken: false)
    case .pascalCase:
        return applyCamelOrPascalCaseForPlaceholder(value, locale: locale, uppercaseFirstToken: true)
    case .snakeCase:
        return applyDelimitedLowercaseCaseForPlaceholder(value, locale: locale, delimiter: "_")
    case .kebabCase:
        return applyDelimitedLowercaseCaseForPlaceholder(value, locale: locale, delimiter: "-")
    case .altCase:
        return applyAlternatingCaseForPlaceholder(value, locale: locale, startsUppercase: false)
    case .altCaseUpperFirst:
        return applyAlternatingCaseForPlaceholder(value, locale: locale, startsUppercase: true)
    case .randomCase:
        return applyRandomCaseForPlaceholder(value, locale: locale)
    case .trim:
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    case .titleCase:
        return applyAutoDetectedTitleCaseForPlaceholder(in: value, locale: locale)
    case .titleCaseEn:
        return applyEnglishTitleCaseForPlaceholder(in: value, locale: locale)
    case .titleCaseEs:
        return applySpanishTitleCaseForPlaceholder(in: value, locale: locale)
    case .titleCaseFr:
        return applyFrenchTitleCaseForPlaceholder(in: value, locale: locale)
    case .titleCaseAll:
        return applyTitleCaseAllForPlaceholder(in: value)
    case .ensureSentence:
        return ensureSentenceCasingAndPunctuationForPlaceholder(value)
    }
}

private enum PlaceholderTitleCaseLanguage {
    case english
    case spanish
    case french
}

private func applyEnglishTitleCaseForPlaceholder(in text: String, locale: Locale) -> String {
    let minorWords = englishMinorTitleCaseWordsForPlaceholder()
    return applyTitleCaseWithRulesForPlaceholder(
        in: text,
        locale: locale,
        isMinorWord: { minorWords.contains($0) },
        forceUppercasePredicate: shouldForceUppercaseInEnglishTitleCaseForPlaceholder
    )
}

private func applySpanishTitleCaseForPlaceholder(in text: String, locale: Locale) -> String {
    let minorWords = spanishMinorTitleCaseWordsForPlaceholder()
    return applyTitleCaseWithRulesForPlaceholder(
        in: text,
        locale: locale,
        isMinorWord: { minorWords.contains($0) }
    )
}

private func applyFrenchTitleCaseForPlaceholder(in text: String, locale: Locale) -> String {
    let minorWords = frenchMinorTitleCaseWordsForPlaceholder()
    return applyTitleCaseWithRulesForPlaceholder(
        in: text,
        locale: locale,
        isMinorWord: { normalizedToken in
            minorWords.contains(normalizedToken) || hasFrenchElidedMinorWordForPlaceholder(normalizedToken)
        }
    )
}

private func applyAutoDetectedTitleCaseForPlaceholder(in text: String, locale: Locale) -> String {
    switch detectTitleCaseLanguageForPlaceholder(in: text, locale: locale) {
    case .english:
        return applyEnglishTitleCaseForPlaceholder(in: text, locale: locale)
    case .spanish:
        return applySpanishTitleCaseForPlaceholder(in: text, locale: locale)
    case .french:
        return applyFrenchTitleCaseForPlaceholder(in: text, locale: locale)
    }
}

private func detectTitleCaseLanguageForPlaceholder(in text: String, locale: Locale) -> PlaceholderTitleCaseLanguage {
    guard let regex = titleCaseWordRegexForPlaceholder else {
        return .english
    }
    let matches = regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    if matches.isEmpty {
        return .english
    }

    let englishWords = englishMinorTitleCaseWordsForPlaceholder()
    let spanishWords = spanishMinorTitleCaseWordsForPlaceholder()
    let frenchWords = frenchMinorTitleCaseWordsForPlaceholder()
    var englishScore: Double = 0
    var spanishScore: Double = 0
    var frenchScore: Double = 0

    for match in matches {
        guard let range = Range(match.range, in: text) else { continue }
        let token = String(text[range])
        let normalized = token.lowercased(with: locale)
        if englishWords.contains(normalized) { englishScore += 2.0 }
        if spanishWords.contains(normalized) { spanishScore += 2.0 }
        if frenchWords.contains(normalized) { frenchScore += 2.0 }
        if hasSpanishCharacterCueForPlaceholder(normalized) { spanishScore += 1.5 }
        if hasFrenchCharacterCueForPlaceholder(normalized) { frenchScore += 1.5 }
        if hasFrenchElisionCueForPlaceholder(normalized) { frenchScore += 1.5 }
        if hasEnglishContractionCueForPlaceholder(normalized) { englishScore += 1.5 }
    }

    if englishScore == 0 && spanishScore == 0 && frenchScore == 0 {
        return .english
    }

    let rankedScores: [(PlaceholderTitleCaseLanguage, Double)] = [
        (.english, englishScore),
        (.spanish, spanishScore),
        (.french, frenchScore)
    ].sorted { lhs, rhs in lhs.1 > rhs.1 }

    let topLanguage = rankedScores[0].0
    let topScore = rankedScores[0].1
    let secondScore = rankedScores[1].1
    if topScore - secondScore >= 1.0 {
        return topLanguage
    }

    // Avoid falling back to English for Romance-language ties caused by shared
    // function words (for example "la", "de"), which would incorrectly title-case them.
    if englishScore == 0 && (spanishScore > 0 || frenchScore > 0) {
        return spanishScore >= frenchScore ? .spanish : .french
    }

    return .english
}

private func applyTitleCaseWithRulesForPlaceholder(
    in text: String,
    locale: Locale,
    isMinorWord: (String) -> Bool,
    forceUppercasePredicate: (String) -> Bool = { _ in false }
) -> String {
    guard let regex = titleCaseWordRegexForPlaceholder else {
        return text
    }
    let matches = regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    if matches.isEmpty {
        return text
    }

    var output = text
    for (index, match) in matches.enumerated().reversed() {
        guard let range = Range(match.range, in: text) else { continue }
        let token = String(text[range])
        let normalized = token.lowercased(with: locale)
        let isFirst = index == 0
        let isLast = index == matches.count - 1
        let followsBoundary = isWordAfterTitleBoundaryForPlaceholder(text: text, wordRange: range)

        let replacement: String
        if shouldPreserveOriginalWordCaseForPlaceholder(token) {
            replacement = token
        } else if isFirst || isLast || followsBoundary || forceUppercasePredicate(normalized) {
            replacement = uppercasingFirstLetterForPlaceholder(token)
        } else if isMinorWord(normalized) {
            replacement = lowercasingFirstLetterForPlaceholder(token)
        } else {
            replacement = uppercasingFirstLetterForPlaceholder(token)
        }
        output.replaceSubrange(range, with: replacement)
    }

    return output
}

private func applyTitleCaseAllForPlaceholder(in text: String) -> String {
    guard let regex = titleCaseWordRegexForPlaceholder else {
        return text
    }
    let matches = regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    if matches.isEmpty {
        return text
    }

    var output = text
    for match in matches.reversed() {
        guard let range = Range(match.range, in: text) else { continue }
        let token = String(text[range])
        let replacement = shouldPreserveOriginalWordCaseForPlaceholder(token)
            ? token
            : uppercasingFirstLetterForPlaceholder(token)
        output.replaceSubrange(range, with: replacement)
    }
    return output
}

private func englishMinorTitleCaseWordsForPlaceholder() -> Set<String> {
    [
        "a", "an", "the", "and", "but", "or", "nor", "for", "so", "yet",
        "as", "at", "by", "in", "of", "on", "per", "to", "via",
        "from", "into", "onto", "over", "with", "than", "upon"
    ]
}

private func spanishMinorTitleCaseWordsForPlaceholder() -> Set<String> {
    [
        "a", "al", "de", "del", "el", "la", "los", "las", "un", "una", "unos", "unas",
        "y", "e", "o", "u", "en", "con", "por", "para", "sin", "sobre", "tras",
        "entre", "hacia", "hasta", "desde", "contra", "segun", "según", "que"
    ]
}

private func frenchMinorTitleCaseWordsForPlaceholder() -> Set<String> {
    [
        "a", "au", "aux", "de", "des", "du", "le", "la", "les", "un", "une", "et",
        "ou", "en", "dans", "sur", "sous", "pour", "par", "sans", "avec", "chez",
        "vers", "entre", "contre", "apres", "après", "avant", "que", "qui", "dont"
    ]
}

private func hasSpanishCharacterCueForPlaceholder(_ normalizedToken: String) -> Bool {
    normalizedToken.unicodeScalars.contains { scalar in
        CharacterSet(charactersIn: "ñÑáéíóúüÁÉÍÓÚÜ").contains(scalar)
    }
}

private func hasFrenchCharacterCueForPlaceholder(_ normalizedToken: String) -> Bool {
    normalizedToken.unicodeScalars.contains { scalar in
        CharacterSet(charactersIn: "àâæçéèêëîïôœùûüÿÀÂÆÇÉÈÊËÎÏÔŒÙÛÜŸ").contains(scalar)
    }
}

private func hasFrenchElisionCueForPlaceholder(_ normalizedToken: String) -> Bool {
    let normalizedApostrophes = normalizedToken.replacingOccurrences(of: "’", with: "'")
    guard let apostropheIndex = normalizedApostrophes.firstIndex(of: "'") else {
        return false
    }
    let prefix = String(normalizedApostrophes[..<apostropheIndex])
    return frenchElisionPrefixesForPlaceholder().contains(prefix)
}

private func hasFrenchElidedMinorWordForPlaceholder(_ normalizedToken: String) -> Bool {
    let normalizedApostrophes = normalizedToken.replacingOccurrences(of: "’", with: "'")
    guard let apostropheIndex = normalizedApostrophes.firstIndex(of: "'") else {
        return false
    }
    let prefix = String(normalizedApostrophes[..<apostropheIndex])
    return frenchElisionPrefixesForPlaceholder().contains(prefix)
}

private func frenchElisionPrefixesForPlaceholder() -> Set<String> {
    [
        "l", "d", "j", "m", "n", "s", "t", "c", "qu", "jusqu", "lorsqu", "puisqu"
    ]
}

private func hasEnglishContractionCueForPlaceholder(_ normalizedToken: String) -> Bool {
    let normalizedApostrophes = normalizedToken.replacingOccurrences(of: "’", with: "'")
    let cues = ["'m", "'re", "'ve", "'ll", "'d", "n't", "'s"]
    return cues.contains { normalizedApostrophes.contains($0) }
}

private func shouldForceUppercaseInEnglishTitleCaseForPlaceholder(_ normalizedToken: String) -> Bool {
    if normalizedToken == "i" {
        return true
    }
    if normalizedToken.hasPrefix("i'") || normalizedToken.hasPrefix("i’") {
        return true
    }
    return false
}

private func isWordAfterTitleBoundaryForPlaceholder(text: String, wordRange: Range<String.Index>) -> Bool {
    guard wordRange.lowerBound > text.startIndex else {
        return false
    }

    let ignoredPrefixCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'’`([{"))
    let boundaryCharacters = CharacterSet(charactersIn: ":;!?")

    var index = text.index(before: wordRange.lowerBound)
    while true {
        let scalarView = String(text[index]).unicodeScalars
        if scalarView.allSatisfy({ ignoredPrefixCharacters.contains($0) }) {
            if index == text.startIndex {
                return false
            }
            index = text.index(before: index)
            continue
        }
        return scalarView.allSatisfy { boundaryCharacters.contains($0) }
    }
}

private var titleCaseWordRegexForPlaceholder: NSRegularExpression? {
    try? NSRegularExpression(pattern: #"(?=[[:alnum:]]*[[:alpha:]])[[:alnum:]]+(?:['’][[:alnum:]]+)*"#)
}

private func shouldPreserveOriginalWordCaseForPlaceholder(_ token: String) -> Bool {
    let letters = token.unicodeScalars.filter { CharacterSet.letters.contains($0) }
    if letters.count > 1 && letters.allSatisfy({ CharacterSet.uppercaseLetters.contains($0) }) {
        return true
    }

    var seenFirstLetter = false
    for scalar in token.unicodeScalars {
        if CharacterSet.letters.contains(scalar) {
            if !seenFirstLetter {
                seenFirstLetter = true
                continue
            }
            if CharacterSet.uppercaseLetters.contains(scalar) {
                return true
            }
        }
    }
    return false
}

// Function to process LLM result based on XML placeholders in the action.
// XML extraction is intentionally separate from placeholder expansion: the
// extracted text is kept in a side table so text that happens to look like a
// placeholder is never parsed again after it is inserted into an action.
func processXmlPlaceholders(action: String, llmResult: String) -> (String, [String: String]) {
    var cleanedLlmResult = llmResult
    var extractedTags: [String: String] = [:]

    var requestedTags: Set<String> = []

    // Parse XML expressions instead of using a second regex. This preserves
    // the existing tag-name grammar while allowing the same transform and
    // replacement suffixes as dynamic placeholders.
    for segment in extractPlaceholderSegments(from: action) {
        if let expression = parseXMLPlaceholderExpression(segment.content) {
            requestedTags.insert(expression.tagName)
        }
    }

    // If no XML tags are requested, return the original LLM result
    if requestedTags.isEmpty {
        logDebug("[XMLPlaceholders] No XML placeholders found in action, returning original llmResult unchanged")
        return (cleanedLlmResult, extractedTags)
    }
    
    logDebug("[XMLPlaceholders] Found XML placeholders in action: \(requestedTags)")
    
    // Track if any tags were actually found and removed
    var tagsWereRemoved = false
    
    // For each requested tag, extract content and remove from LLM result
    for tagName in requestedTags {
        logDebug("[XMLPlaceholders] Processing requested tag: '\(tagName)'")
        
        // Pattern to match the specific XML tag (only this exact tag name)
        let tagPattern = "<\(tagName)>(.*?)</\(tagName)>"
        let tagRegex = try? NSRegularExpression(pattern: tagPattern, options: [.dotMatchesLineSeparators])
        
        // Find ALL occurrences of this specific tag in the LLM result
        if let regex = tagRegex {
            let matches = regex.matches(in: cleanedLlmResult, options: [], range: NSRange(cleanedLlmResult.startIndex..., in: cleanedLlmResult))
            
            if matches.isEmpty {
                logDebug("[XMLPlaceholders] Tag '\(tagName)' not found in llmResult")
                // Store empty content for missing tags
                extractedTags[tagName] = ""
            } else {
                // Process matches in reverse order to avoid index shifting issues
                for match in matches.reversed() {
                    if let contentRange = Range(match.range(at: 1), in: cleanedLlmResult),
                       let fullMatchRange = Range(match.range, in: cleanedLlmResult) {
                        
                        // Extract content and clean it
                        var content = String(cleanedLlmResult[contentRange])
                        content = content.trimmingCharacters(in: .whitespacesAndNewlines)
                        
                        // Preserve the historical last-occurrence behavior. Matches are
                        // processed in reverse, so the first stored value is the final tag.
                        if extractedTags[tagName] == nil {
                            extractedTags[tagName] = content
                            logDebug("[XMLPlaceholders] Extracted tag '\(tagName)': \(redactForLogs(content))")
                        }
                        
                        // Remove the XML tag and its content from the result
                        cleanedLlmResult.replaceSubrange(fullMatchRange, with: "")
                        tagsWereRemoved = true
                        logDebug("[XMLPlaceholders] Removed tag '\(tagName)' from llmResult")
                    }
                }
            }
        } else {
            logError("[XMLPlaceholders] Failed to create regex for tag '\(tagName)'")
            extractedTags[tagName] = ""
        }
    }
    
    // Only clean up the LLM result if tags were actually removed
    if tagsWereRemoved {
        // Remove any consecutive empty lines
        cleanedLlmResult = cleanedLlmResult.replacingOccurrences(of: "\n\\s*\n+", with: "\n\n", options: .regularExpression)
        
        // Trim leading and trailing whitespace
        cleanedLlmResult = cleanedLlmResult.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    return (cleanedLlmResult, extractedTags)
}

// Function to replace XML placeholders in an action string.
// XML expressions use the same transform -> regex replacement -> final
// escaping order as dynamic placeholders. The extracted value is substituted
// directly from extractedTags, so it is never fed back through the parser.
func replaceXmlPlaceholders(action: String, extractedTags: [String: String], actionType: ActionType? = nil) -> String {
    var result = action
    let segments = extractPlaceholderSegments(from: action)

    for segment in segments.reversed() {
        guard let expression = parseXMLPlaceholderExpression(segment.content) else {
            // Reserve the XML namespace even for malformed/unsupported XML
            // expressions. Such a value must not fall through to a metadata
            // key named `xml`.
            if isXMLPlaceholderNamespace(segment.content) {
                result.replaceSubrange(segment.fullRange, with: "")
            }
            continue
        }

        let finalContent = finalizeXMLPlaceholderValue(
            extractedTags[expression.tagName] ?? "",
            expression: expression,
            actionType: actionType
        )

        result.replaceSubrange(segment.fullRange, with: finalContent)
    }

    return result
}

// MARK: - Dynamic Placeholder Expansion (Refactored)

// MARK: - Time Formatting Helper

/// Formats milliseconds into human-readable time format
/// - Parameter milliseconds: Time value in milliseconds
/// - Returns: Formatted string with appropriate unit (ms, s, or m s)
func formatTimeValue(_ milliseconds: Double) -> String {
    if milliseconds < 1000 {
        // Less than 1 second: show as milliseconds
        return "\(Int(milliseconds))ms"
    } else if milliseconds < 60000 {
        // Less than 1 minute: show as seconds with one decimal
        let seconds = milliseconds / 1000.0
        return String(format: "%.1f", seconds) + "s"
    } else {
        // 1 minute or more: show as minutes and seconds
        let totalSeconds = Int(milliseconds / 1000.0)
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        
        if remainingSeconds == 0 {
            return "\(minutes)m"
        } else {
            return "\(minutes)m \(remainingSeconds)s"
        }
    }
}

/// Resolves a potentially nested key path (dot notation) from metaJson.
/// Supports object traversal (e.g. promptContext.systemContext.language)
/// and array indexes (e.g. segments.0.text).
func resolveMetaJsonValue(for keyPath: String, in metaJson: [String: Any]) -> Any? {
    let pathComponents = keyPath.split(separator: ".").map(String.init)
    guard !pathComponents.isEmpty else { return nil }
    
    var current: Any = metaJson
    for component in pathComponents {
        if let dict = current as? [String: Any] {
            guard let next = dict[component] else { return nil }
            current = next
            continue
        }
        
        if let array = current as? [Any], let index = Int(component), index >= 0, index < array.count {
            current = array[index]
            continue
        }
        
        return nil
    }
    
    return current
}

/// Renders segments array in a human-readable format.
/// Speaker labels are included only when speaker metadata indicates diarization.
func formatSegmentsForPlaceholder(_ segmentsValue: Any, speakersValue: Any?) -> String? {
    guard let segments = segmentsValue as? [[String: Any]], !segments.isEmpty else { return nil }
    
    let hasExplicitSpeakers = ((speakersValue as? [Any])?.isEmpty == false)
    let hasSegmentSpeakerIdsBeyondZero = segments.contains { segment in
        if let speakerInt = segment["speaker"] as? Int {
            return speakerInt > 0
        }
        if let speakerNumber = segment["speaker"] as? NSNumber {
            return speakerNumber.intValue > 0
        }
        return false
    }
    let shouldShowSpeakers = hasExplicitSpeakers || hasSegmentSpeakerIdsBeyondZero
    
    // Helper: avoid spaces before punctuation when reconstructing text.
    func appendToken(_ token: String, to current: inout String) {
        if current.isEmpty {
            current = token
            return
        }
        let noLeadingSpaceChars = CharacterSet(charactersIn: ".,!?;:)]}%\"'")
        if let firstScalar = token.unicodeScalars.first, noLeadingSpaceChars.contains(firstScalar) {
            current += token
        } else {
            current += " " + token
        }
    }
    
    func formatTimestamp(_ seconds: Double) -> String {
        let totalSeconds = max(0, Int(floor(seconds)))
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, secs)
    }
    
    if shouldShowSpeakers {
        struct SegmentBlock {
            let speaker: Int?
            let start: Double
            var text: String
        }
        
        let shouldShiftSpeakerNumbers = segments.contains { segment in
            if let speakerInt = segment["speaker"] as? Int {
                return speakerInt == 0
            }
            if let speakerNumber = segment["speaker"] as? NSNumber {
                return speakerNumber.intValue == 0
            }
            return false
        }
        
        var blocks: [SegmentBlock] = []
        blocks.reserveCapacity(16)
        
        for segment in segments {
            let token = (segment["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty {
                continue
            }
            
            let speaker: Int?
            if let speakerInt = segment["speaker"] as? Int {
                speaker = speakerInt
            } else if let speakerNumber = segment["speaker"] as? NSNumber {
                speaker = speakerNumber.intValue
            } else {
                speaker = nil
            }
            
            let start: Double
            if let startDouble = segment["start"] as? Double {
                start = startDouble
            } else if let startNumber = segment["start"] as? NSNumber {
                start = startNumber.doubleValue
            } else {
                start = 0
            }
            
            if let lastIndex = blocks.indices.last, blocks[lastIndex].speaker == speaker {
                var updated = blocks[lastIndex]
                appendToken(token, to: &updated.text)
                blocks[lastIndex] = updated
            } else {
                blocks.append(SegmentBlock(speaker: speaker, start: start, text: token))
            }
        }
        
        if blocks.isEmpty {
            return nil
        }
        
        let renderedBlocks = blocks.map { block -> String in
            let header: String
            if let speaker = block.speaker, speaker >= 0 {
                let displaySpeaker = shouldShiftSpeakerNumbers ? (speaker + 1) : speaker
                header = "\(formatTimestamp(block.start)) Speaker \(displaySpeaker)"
            } else {
                header = "\(formatTimestamp(block.start))"
            }
            return "\(header)\n\(block.text)"
        }
        
        return renderedBlocks.joined(separator: "\n\n")
    }
    
    // Non-diarized fallback: merge all segments into a single readable paragraph.
    var mergedText = ""
    for segment in segments {
        let token = (segment["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            continue
        }
        appendToken(token, to: &mergedText)
    }
    
    if mergedText.isEmpty {
        return nil
    }
    
    return mergedText
}

/// Converts resolved metadata values into placeholder strings with special handling for known structures.
func stringifyPlaceholderValue(for keyPath: String, jsonValue: Any, metaJson: [String: Any]) -> String {
    let keyName = keyPath.split(separator: ".").last.map(String.init) ?? keyPath
    
    // Handle time-related placeholders: format milliseconds dynamically
    if keyName == "duration" || keyName == "languageModelProcessingTime" || keyName == "processingTime" {
        if let numberValue = jsonValue as? NSNumber {
            let milliseconds = numberValue.doubleValue
            let formatted = formatTimeValue(milliseconds)
            logDebug("[TimePlaceholder] Converted \(keyPath) from \(milliseconds)ms to \(formatted)")
            return formatted
        } else if let stringValue = jsonValue as? String, let milliseconds = Double(stringValue) {
            let formatted = formatTimeValue(milliseconds)
            logDebug("[TimePlaceholder] Converted \(keyPath) from \(milliseconds)ms to \(formatted)")
            return formatted
        }
    }
    
    // Render segments as a readable transcript instead of raw JSON.
    if keyName == "segments",
       let formattedSegments = formatSegmentsForPlaceholder(jsonValue, speakersValue: metaJson["speakers"]),
       !formattedSegments.isEmpty {
        return formattedSegments
    }
    
    if let stringValue = jsonValue as? String {
        return stringValue
    }
    if let numberValue = jsonValue as? NSNumber {
        return numberValue.stringValue
    }
    if let boolValue = jsonValue as? Bool {
        return boolValue ? "true" : "false"
    }
    if jsonValue is NSNull {
        return ""
    }
    if let jsonData = try? JSONSerialization.data(withJSONObject: jsonValue),
       let jsonString = String(data: jsonData, encoding: .utf8) {
        return jsonString
    }
    
    return String(describing: jsonValue)
}

private struct PlaceholderSegment {
    let fullRange: Range<String.Index>
    let content: String
}

private struct ParsedPlaceholderExpression {
    let prefixType: String?
    let key: String
    let format: String?
    let transformName: String?
    let regexReplacements: [(regex: String, replacement: String)]

    func transformed(_ rawValue: String, actionType: ActionType) -> String {
        var value = rawValue

        if let transformName {
            value = applyPlaceholderTransform(value, transformName: transformName, placeholderKey: key)
        }

        if !regexReplacements.isEmpty {
            let replacements = actionType == .insert
                ? regexReplacements
                : regexReplacements.map { (regex: $0.regex, replacement: decodeMacrowhisperNewlineEscapes($0.replacement)) }
            value = applyRegexReplacements(
                to: value,
                replacements: replacements,
                preserveLiteralBackslashN: true
            )
        }

        return value
    }
}

private struct ParsedXMLPlaceholderExpression {
    let prefixType: String?
    let tagName: String
    let transformName: String?
    let regexReplacements: [(regex: String, replacement: String)]
}

private func isEscapedCharacter(in text: String, at index: String.Index) -> Bool {
    guard index > text.startIndex else { return false }
    var backslashCount = 0
    var cursor = index
    while cursor > text.startIndex {
        let previous = text.index(before: cursor)
        if text[previous] == "\\" {
            backslashCount += 1
            cursor = previous
        } else {
            break
        }
    }
    return backslashCount % 2 == 1
}

private func extractPlaceholderSegments(from action: String) -> [PlaceholderSegment] {
    var segments: [PlaceholderSegment] = []
    var cursor = action.startIndex

    while cursor < action.endIndex {
        var openIndex: String.Index?
        var search = cursor
        while search < action.endIndex {
            let next = action.index(after: search)
            if next < action.endIndex,
               action[search] == "{",
               action[next] == "{",
               !isEscapedCharacter(in: action, at: search) {
                openIndex = search
                break
            }
            search = next
        }

        guard let start = openIndex else { break }
        let contentStart = action.index(start, offsetBy: 2)
        var closeSearch = contentStart
        var closeStart: String.Index?
        var closeEnd: String.Index?

        while closeSearch < action.endIndex {
            let next = action.index(after: closeSearch)
            guard next < action.endIndex else { break }

            if action[closeSearch] == "}",
               action[next] == "}",
               !isEscapedCharacter(in: action, at: closeSearch) {
                let afterNext = action.index(after: next)
                // Prefer the last `}}` in a run like `}}}` so `${1}`-style
                // tokens inside placeholders don't close parsing early.
                if afterNext < action.endIndex, action[afterNext] == "}" {
                    closeSearch = next
                    continue
                }
                closeStart = closeSearch
                closeEnd = afterNext
                break
            }

            closeSearch = next
        }

        guard let finalCloseStart = closeStart, let finalCloseEnd = closeEnd else { break }
        let content = String(action[contentStart..<finalCloseStart])
        segments.append(
            PlaceholderSegment(
                fullRange: start..<finalCloseEnd,
                content: content
            )
        )
        cursor = finalCloseEnd
    }

    return segments
}

private func splitAtFirstUnescapedDelimiter(
    in value: String,
    delimiters: [String]
) -> (head: String, tail: String) {
    let sortedDelimiters = delimiters.sorted { $0.count > $1.count }
    var index = value.startIndex
    while index < value.endIndex {
        if !isEscapedCharacter(in: value, at: index) {
            for delimiter in sortedDelimiters where value[index...].hasPrefix(delimiter) {
                return (String(value[..<index]), String(value[index...]))
            }
        }
        index = value.index(after: index)
    }
    return (value, "")
}

private func splitByUnescapedDoublePipe(_ value: String) -> [String] {
    var parts: [String] = []
    var tokenStart = value.startIndex
    var index = value.startIndex

    while index < value.endIndex {
        let next = value.index(after: index)
        if next < value.endIndex,
           value[index] == "|",
           value[next] == "|",
           !isEscapedCharacter(in: value, at: index) {
            parts.append(String(value[tokenStart..<index]))
            tokenStart = value.index(after: next)
            index = tokenStart
            continue
        }
        index = next
    }

    parts.append(String(value[tokenStart..<value.endIndex]))
    return parts
}

/// Parses the reserved XML placeholder namespace. XML tag names intentionally
/// retain the historical `[A-Za-z0-9_]+` grammar; only `::transform` and
/// `||regex||replacement` suffixes are accepted after the tag name.
private func parseXMLPlaceholderExpression(_ content: String) -> ParsedXMLPlaceholderExpression? {
    var remaining = content
    var prefixType: String?

    if remaining.hasPrefix("json:") {
        prefixType = "json"
        remaining.removeFirst("json:".count)
    } else if remaining.hasPrefix("raw:") {
        prefixType = "raw"
        remaining.removeFirst("raw:".count)
    }

    guard remaining.hasPrefix("xml:") else { return nil }
    remaining.removeFirst("xml:".count)

    let tagStart = remaining.startIndex
    let tagEnd = remaining.firstIndex(where: { character in
        guard let asciiValue = character.asciiValue else { return true }
        return !(
            (asciiValue >= 65 && asciiValue <= 90) ||
            (asciiValue >= 97 && asciiValue <= 122) ||
            (asciiValue >= 48 && asciiValue <= 57) ||
            asciiValue == 95
        )
    }) ?? remaining.endIndex

    guard tagEnd > tagStart else { return nil }
    let tagName = String(remaining[tagStart..<tagEnd])
    remaining = String(remaining[tagEnd...])

    var transformName: String?
    if remaining.hasPrefix("::") {
        remaining.removeFirst(2)
        let (head, tail) = splitAtFirstUnescapedDelimiter(in: remaining, delimiters: ["||"])
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        transformName = trimmed
        remaining = tail
    }

    var regexReplacements: [(regex: String, replacement: String)] = []
    if remaining.hasPrefix("||") {
        remaining.removeFirst(2)
        let parts = splitByUnescapedDoublePipe(remaining)
        guard parts.count.isMultiple(of: 2) else { return nil }
        for index in stride(from: 0, to: parts.count - 1, by: 2) {
            if index + 1 < parts.count {
                regexReplacements.append((regex: parts[index], replacement: parts[index + 1]))
            }
        }
        remaining = ""
    }

    guard remaining.isEmpty else { return nil }

    return ParsedXMLPlaceholderExpression(
        prefixType: prefixType,
        tagName: tagName,
        transformName: transformName,
        regexReplacements: regexReplacements
    )
}

/// Returns true for the reserved XML namespace, including malformed suffixes.
/// This prevents an unsupported XML expression from being treated as a
/// metadata lookup for a top-level key named `xml`.
private func isXMLPlaceholderNamespace(_ content: String) -> Bool {
    var remaining = content
    while true {
        let normalized = remaining.lowercased()
        if normalized.hasPrefix("json:") {
            remaining.removeFirst("json:".count)
        } else if normalized.hasPrefix("raw:") {
            remaining.removeFirst("raw:".count)
        } else {
            return normalized.hasPrefix("xml:")
        }
    }
}

/// Applies the shared XML value pipeline. XML content is never parsed as a
/// template here; only its explicit transform and replacement modifiers run.
private func finalizeXMLPlaceholderValue(
    _ rawValue: String,
    expression: ParsedXMLPlaceholderExpression,
    actionType: ActionType?
) -> String {
    guard !rawValue.isEmpty else { return "" }

    var value = rawValue
    if let transformName = expression.transformName {
        value = applyPlaceholderTransform(
            value,
            transformName: transformName,
            placeholderKey: "xml:\(expression.tagName)"
        )
    }
    if !expression.regexReplacements.isEmpty {
        // Inserts decode their whole action before parsing placeholders. For
        // other actions, decode only replacement arguments so literal URL,
        // Shortcut, and script text keeps its existing meaning.
        let replacements = actionType == .insert || actionType == nil
            ? expression.regexReplacements
            : expression.regexReplacements.map { (regex: $0.regex, replacement: decodeMacrowhisperNewlineEscapes($0.replacement)) }
        value = applyRegexReplacements(
            to: value,
            replacements: replacements,
            preserveLiteralBackslashN: actionType != nil
        )
    }

    if let actionType {
        return applyFinalEscaping(
            value: value,
            prefixType: expression.prefixType,
            actionType: actionType
        )
    }

    switch expression.prefixType {
    case "json":
        return escapeJsonString(value)
    case "raw", nil:
        return value
    default:
        return value
    }
}

private func parsePlaceholderExpression(_ content: String) -> ParsedPlaceholderExpression? {
    var remaining = content
    var prefixType: String? = nil

    if remaining.hasPrefix("json:") {
        prefixType = "json"
        remaining.removeFirst("json:".count)
    } else if remaining.hasPrefix("raw:") {
        prefixType = "raw"
        remaining.removeFirst("raw:".count)
    }

    let keyStart = remaining.startIndex
    let keyEnd = remaining.firstIndex(where: { character in
        !(character.isLetter || character.isNumber || character == "_" || character == ".")
    }) ?? remaining.endIndex

    guard keyEnd > keyStart else {
        return nil
    }

    let key = String(remaining[keyStart..<keyEnd])
    remaining = String(remaining[keyEnd...])

    var format: String? = nil
    if remaining.hasPrefix(":") && !remaining.hasPrefix("::") {
        remaining.removeFirst()
        let (head, tail) = splitAtFirstUnescapedDelimiter(in: remaining, delimiters: ["::", "||"])
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            format = trimmed
        }
        remaining = tail
    }

    var transformName: String? = nil
    if remaining.hasPrefix("::") {
        remaining.removeFirst(2)
        let (head, tail) = splitAtFirstUnescapedDelimiter(in: remaining, delimiters: ["||"])
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            transformName = trimmed
        }
        remaining = tail
    }

    var regexReplacements: [(regex: String, replacement: String)] = []
    if remaining.hasPrefix("||") {
        remaining.removeFirst(2)
        let parts = splitByUnescapedDoublePipe(remaining)
        for i in stride(from: 0, to: parts.count - 1, by: 2) {
            if i + 1 < parts.count {
                regexReplacements.append((regex: parts[i], replacement: parts[i + 1]))
            }
        }
        remaining = ""
    }

    guard remaining.isEmpty else {
        return nil
    }

    return ParsedPlaceholderExpression(
        prefixType: prefixType,
        key: key,
        format: format,
        transformName: transformName,
        regexReplacements: regexReplacements
    )
}

/// Returns whether an action template contains a real, unescaped dynamic placeholder
/// for `key`. This deliberately shares the production placeholder parser so runtime
/// feature gates do not trigger on comments, escaped braces, or a different key that
/// merely contains the requested name as a substring.
func actionTemplateUsesPlaceholder(_ actionTemplate: String, key: String) -> Bool {
    extractPlaceholderSegments(from: actionTemplate).contains { segment in
        parsePlaceholderExpression(segment.content)?.key == key
    }
}

/// Expands dynamic placeholders with context-aware escaping based on action type
/// Supports {{key}}, {{json:key}}, {{raw:key}}, {{date:format}}, and regex replacements {{key||regex||replacement}}
/// The json: prefix applies JSON string escaping regardless of action type, useful for embedding content in JSON strings.
/// The raw: prefix applies no escaping regardless of action type, useful for AppleScript and other contexts where escaping breaks functionality.
/// For URL actions, URL encoding is deferred until after all regex replacements to prevent double encoding.
func processDynamicPlaceholders(
    action: String,
    metaJson: [String: Any],
    actionType: ActionType,
    extractedXMLTags: [String: String] = [:],
    decodeInsertEscapes: Bool = true
) -> PlaceholderProcessingResult {
    var result = actionType == .insert && decodeInsertEscapes
        ? decodeMacrowhisperNewlineEscapes(action)
        : action
    var resolvedFolderPathCache: [Int: String?] = [:]
    let placeholderSegments = extractPlaceholderSegments(from: result)
    let markerPlan = metaJson[ClipboardMarkerPlan.key] as? ClipboardMarkerPlan
    let enableStacking = (metaJson["clipboardStacking"] as? Bool)
        ?? globalConfigManager?.config.defaults.clipboardStacking
        ?? false
    let contextMarkers = (metaJson["clipboardContextMarkers"] as? Bool) ?? false
    func formattedContext(_ value: String) -> String {
        formatSelectedClipboardContext(value, stacking: enableStacking, contextMarkers: contextMarkers)
    }

    // Resolve frozen context first, regardless of where it appears in the
    // template. A replacement can remove some or all of its numbered blocks.
    var contextBlocks: [String.Index: String] = [:]
    if markerPlan?.hasContext == true,
       let context = metaJson["clipboardContext"] as? String, !context.isEmpty {
        let clean = formattedContext(sanitizeContextPlaceholderValue(context))
        for segment in placeholderSegments {
            guard let expression = parsePlaceholderExpression(segment.content),
                  expression.key == "clipboardContext" else { continue }
            contextBlocks[segment.fullRange.lowerBound] = expression.transformed(clean, actionType: actionType)
        }
    }

    for placeholderSegment in placeholderSegments.reversed() {
            let fullMatchRange = placeholderSegment.fullRange

            // Resolve XML expressions here, while iterating the original
            // template ranges. The extracted value is inserted only after
            // the ranges have been identified, so placeholder-looking text
            // inside XML content cannot be expanded a second time.
            if let xmlExpression = parseXMLPlaceholderExpression(placeholderSegment.content) {
                let value = finalizeXMLPlaceholderValue(
                    extractedXMLTags[xmlExpression.tagName] ?? "",
                    expression: xmlExpression,
                    actionType: actionType
                )
                result.replaceSubrange(fullMatchRange, with: value)
                continue
            }

            // `xml:` is a reserved namespace. If parsing fails, remove the
            // expression rather than allowing the dynamic metadata resolver
            // to interpret `xml` as a custom metadata key.
            if isXMLPlaceholderNamespace(placeholderSegment.content) {
                result.replaceSubrange(fullMatchRange, with: "")
                continue
            }

            guard let parsedExpression = parsePlaceholderExpression(placeholderSegment.content) else { continue }
            let key = parsedExpression.key
            let prefixType = parsedExpression.prefixType
            let placeholderFormat = parsedExpression.format

            func finalizePlaceholderValue(_ rawValue: String) -> String {
                var value = parsedExpression.transformed(rawValue, actionType: actionType)
                // Align to the final words, keeping filenames out of casing and
                // regex transforms but inside the destination's escaping rules.
                if let markerPlan, key == "swResult" || key == "result" {
                    value = markerPlan.render(value, contextBlocks: Array(contextBlocks.values))
                }
                return applyFinalEscaping(value: value, prefixType: prefixType, actionType: actionType)
            }

            // Check for date placeholder
            if key == "date", let format = placeholderFormat {
                var replacement: String
                switch format {
                case "short":
                    let formatter = DateFormatter()
                    formatter.dateStyle = .short
                    formatter.timeStyle = .none
                    replacement = formatter.string(from: Date())
                case "long":
                    let formatter = DateFormatter()
                    formatter.dateStyle = .long
                    formatter.timeStyle = .none
                    replacement = formatter.string(from: Date())
                default:
                    // UTS 35 custom format
                    let formatter = DateFormatter()
                    formatter.dateFormat = format
                    replacement = formatter.string(from: Date())
                }
                
                let escapedReplacement = finalizePlaceholderValue(replacement)
                result.replaceSubrange(fullMatchRange, with: escapedReplacement)
                continue
            }

            // Handle folder placeholders with optional index (e.g. {{folderName}}, {{folderPath:1}})
            else if key == "folderName" || key == "folderPath" {
                var index = 0
                if let placeholderFormat {
                    let rawIndex = placeholderFormat.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let parsedIndex = Int(rawIndex), parsedIndex >= 0 else {
                        result.replaceSubrange(fullMatchRange, with: "")
                        continue
                    }
                    index = parsedIndex
                }

                let cachedResolvedPath: String?
                if let cached = resolvedFolderPathCache[index] {
                    cachedResolvedPath = cached
                } else {
                    let computed = resolveRecordingFolderPath(
                        configManager: globalConfigManager,
                        recordingsWatcher: recordingsWatcher,
                        index: index
                    )
                    resolvedFolderPathCache[index] = computed
                    cachedResolvedPath = computed
                }
                var value = ""
                if let path = cachedResolvedPath {
                    value = key == "folderName"
                        ? (path as NSString).lastPathComponent
                        : path
                }

                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }
            
            // Handle selectedText
            else if key == "selectedText" {
                let useProvidedLiveContextOnly = shouldUseCopyActionLiveContextOnly(metaJson: metaJson, key: key)
                var value = sanitizeContextPlaceholderValue(metaJson["selectedText"] as? String ?? "")

                if !value.isEmpty {
                    logDebug("[SelectedTextPlaceholder] Using selected text from metaJson session snapshot")
                }

                if !useProvidedLiveContextOnly, value.isEmpty, let watcher = recordingsWatcher, watcher.hasActiveRecordingSessions() {
                    value = watcher.getClipboardMonitor().getActiveSessionSelectedText()
                    if !value.isEmpty {
                        logDebug("[SelectedTextPlaceholder] Using selected text from active recording session")
                    }
                }

                // Check if value is empty - if so, remove the placeholder entirely
                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }
            
            // Handle appContext (captured during placeholder processing if placeholder is present)
            else if key == "appContext" {
                let useProvidedLiveContextOnly = shouldUseCopyActionLiveContextOnly(metaJson: metaJson, key: key)
                var value = sanitizeContextPlaceholderValue(metaJson["appContext"] as? String ?? "")
                if !useProvidedLiveContextOnly, value.isEmpty {
                    value = sanitizeContextPlaceholderValue(getAppContext(
                        targetPid: extractFrontAppPid(from: metaJson),
                        fallbackAppName: (metaJson["frontAppName"] as? String) ?? (metaJson["frontApp"] as? String)
                    ))
                }
                
                // Check if value is empty - if so, remove the placeholder entirely
                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }

            // Handle appVocabulary (captured lazily at placeholder time from front app accessibility content)
            else if key == "appVocabulary" {
                let useProvidedLiveContextOnly = shouldUseCopyActionLiveContextOnly(metaJson: metaJson, key: key)
                var value = sanitizeContextPlaceholderValue(metaJson["appVocabulary"] as? String ?? "")
                if !useProvidedLiveContextOnly, value.isEmpty {
                    value = sanitizeContextPlaceholderValue(getAppVocabulary(
                        targetPid: extractFrontAppPid(from: metaJson),
                        fallbackAppName: (metaJson["frontAppName"] as? String) ?? (metaJson["frontApp"] as? String),
                        fallbackBundleId: metaJson["frontAppBundleId"] as? String
                    ))
                }

                // Check if value is empty - if so, remove the placeholder entirely
                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }

            // Handle frontApp (captured lazily at placeholder execution time)
            else if key == "frontApp" {
                let useProvidedLiveContextOnly = shouldUseCopyActionLiveContextOnly(metaJson: metaJson, key: key)
                var value = sanitizeContextPlaceholderValue(
                    (metaJson["frontApp"] as? String) ?? (metaJson["frontAppName"] as? String) ?? ""
                )
                if !useProvidedLiveContextOnly, value.isEmpty {
                    value = sanitizeContextPlaceholderValue(getCurrentFrontAppName())
                }

                // Check if value is empty - if so, remove the placeholder entirely
                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }

            // Handle frontAppUrl (captured lazily at placeholder execution time)
            else if key == "frontAppUrl" {
                let useProvidedLiveContextOnly = shouldUseCopyActionLiveContextOnly(metaJson: metaJson, key: key)
                var value = sanitizeContextPlaceholderValue(metaJson["frontAppUrl"] as? String ?? "")
                if !useProvidedLiveContextOnly, value.isEmpty {
                    value = sanitizeContextPlaceholderValue(
                        getActiveURL(
                            targetPid: extractFrontAppPid(from: metaJson),
                            fallbackBundleId: metaJson["frontAppBundleId"] as? String
                        ) ?? ""
                    )
                }

                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }
            
            // Handle clipboardContext
            else if key == "clipboardContext" {
                if let block = contextBlocks[fullMatchRange.lowerBound] {
                    let escaped = applyFinalEscaping(value: block, prefixType: prefixType, actionType: actionType)
                    result.replaceSubrange(fullMatchRange, with: escaped)
                    continue
                }
                let useProvidedLiveContextOnly = shouldUseCopyActionLiveContextOnly(metaJson: metaJson, key: key)
                var value = sanitizeContextPlaceholderValue(metaJson["clipboardContext"] as? String ?? "")
                let isClipboardContextLocked = (metaJson[runtimeClipboardContextLockedKey] as? Bool) ?? false

                if !value.isEmpty {
                    logDebug("[ClipboardContextPlaceholder] Using clipboard context from metaJson session snapshot")
                }

                if !useProvidedLiveContextOnly, !isClipboardContextLocked, value.isEmpty, let watcher = recordingsWatcher {
                    let clipboardMonitor = watcher.getClipboardMonitor()

                    if watcher.hasActiveRecordingSessions() {
                        value = clipboardMonitor.getActiveSessionClipboardContentWithStacking(enableStacking: enableStacking)
                        if !value.isEmpty {
                            logDebug("[ClipboardContextPlaceholder] Using clipboard context from active recording session")
                        }
                    }

                    if value.isEmpty {
                        if enableStacking {
                            value = sanitizeContextPlaceholderValue(getRecentClipboardContentForCLIWithStacking(enableStacking: true))
                            if !value.isEmpty {
                                logDebug("[ClipboardContextPlaceholder] Using recent clipboard content with stacking from global history")
                            }
                        } else {
                            value = sanitizeContextPlaceholderValue(getRecentClipboardContentForCLI())
                            if !value.isEmpty {
                                logDebug("[ClipboardContextPlaceholder] Using recent clipboard content from global history")
                            }
                        }
                    }
                }
                
                // Check if value is empty - if so, remove the placeholder entirely
                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(formattedContext(value))
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }
            
            // Handle swResult
            else if key == "swResult" {
                var value: String
                if let llm = metaJson["llmResult"] as? String, !llm.isEmpty {
                    value = llm
                } else if let res = metaJson["result"] as? String, !res.isEmpty {
                    value = res
                } else {
                    value = ""
                }
                
                // Check if value is empty - if so, remove the placeholder entirely (including regex replacements)
                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            }
            
            // Handle actionResult and actionResult:N
            else if key == "actionResult" {
                var index = 0
                if let placeholderFormat {
                    let rawIndex = placeholderFormat.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let parsed = Int(rawIndex), parsed >= 0 {
                        index = parsed
                    } else {
                        result.replaceSubrange(fullMatchRange, with: "")
                        continue
                    }
                }

                let results = (metaJson["actionResults"] as? [String]) ?? ((metaJson["actionResults"] as? [Any])?.compactMap { $0 as? String } ?? [])
                let fallback = metaJson["actionResult"] as? String
                let value: String
                if index < results.count {
                    value = sanitizeContextPlaceholderValue(results[index])
                } else if index == 0 {
                    value = sanitizeContextPlaceholderValue(fallback ?? "")
                } else {
                    value = ""
                }

                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            } else if let jsonValue = resolveMetaJsonValue(for: key, in: metaJson) {
                let value = stringifyPlaceholderValue(for: key, jsonValue: jsonValue, metaJson: metaJson)
                
                // Check if value is empty - if so, remove the placeholder entirely (including regex replacements)
                if value.isEmpty {
                    result.replaceSubrange(fullMatchRange, with: "")
                } else {
                    let escapedValue = finalizePlaceholderValue(value)
                    result.replaceSubrange(fullMatchRange, with: escapedValue)
                }
            } else {
                // Key doesn't exist in metaJson, remove the placeholder
                result.replaceSubrange(fullMatchRange, with: "")
            }
    }
    return PlaceholderProcessingResult(text: result)
}

private func getCurrentFrontAppName() -> String {
    resolveFrontAppIdentity()?.localizedName ?? ""
}

private func extractFrontAppPid(from metaJson: [String: Any]) -> Int32? {
    if let value = metaJson["frontAppPid"] as? Int32 {
        return value
    }
    if let value = metaJson["frontAppPid"] as? Int {
        return Int32(value)
    }
    if let value = metaJson["frontAppPid"] as? NSNumber {
        return Int32(value.intValue)
    }
    if let value = metaJson["frontAppPid"] as? String, let parsed = Int(value) {
        return Int32(parsed)
    }
    return nil
}

// MARK: - URL-Specific Escaping Helper

/// Applies appropriate escaping for URL actions, ensuring encoding happens only once after all regex replacements
/// - Parameters:
///   - value: The final value after all regex replacements
///   - prefixType: The prefix type (json, raw, or nil)
///   - actionType: The action type for context-aware escaping
/// - Returns: The properly escaped value
func applyFinalEscaping(value: String, prefixType: String?, actionType: ActionType) -> String {
    switch prefixType {
    case "json":
        return escapeJsonString(value)
    case "raw":
        return value  // No escaping for raw prefix
    default:
        switch actionType {
        case .shortcut, .insert:
            return value // No escaping for shortcuts and insert actions
        case .appleScript:
            return escapeAppleScriptString(value)
        case .shell:
            return escapeShellCharacters(value)
        case .url:
            // URL-encode only the final value after all regex replacements
            return escapeUrlPlaceholder(value)
        }
    }
}

// MARK: - Regex Replacement Helper

private var captureTransformTokenRegexForPlaceholder: NSRegularExpression? {
    try? NSRegularExpression(pattern: #"\$\{(\d+)::([^}]+)\}"#)
}

private var braceCaptureReferenceRegexForPlaceholder: NSRegularExpression? {
    try? NSRegularExpression(pattern: #"\$\{(\d+)\}"#)
}

private func normalizeBraceCaptureReferences(in replacementTemplate: String) -> String {
    guard let regex = braceCaptureReferenceRegexForPlaceholder else {
        return replacementTemplate
    }
    let range = NSRange(replacementTemplate.startIndex..., in: replacementTemplate)
    return regex.stringByReplacingMatches(
        in: replacementTemplate,
        options: [],
        range: range,
        withTemplate: "$$1"
    )
}

private func replacementTemplateHasCaptureTransforms(_ template: String) -> Bool {
    guard let regex = captureTransformTokenRegexForPlaceholder else {
        return false
    }
    let range = NSRange(template.startIndex..., in: template)
    return regex.firstMatch(in: template, options: [], range: range) != nil
}

private func resolveCaptureTransformTemplateForMatch(
    replacementTemplate: String,
    match: NSTextCheckingResult,
    source: String,
    regexPattern: String
) -> String {
    guard let captureTokenRegex = captureTransformTokenRegexForPlaceholder else {
        return replacementTemplate
    }

    var resolvedTemplate = replacementTemplate
    let tokenMatches = captureTokenRegex.matches(
        in: replacementTemplate,
        options: [],
        range: NSRange(replacementTemplate.startIndex..., in: replacementTemplate)
    )

    for tokenMatch in tokenMatches.reversed() {
        guard let tokenRange = Range(tokenMatch.range, in: resolvedTemplate) else { continue }
        guard let captureIndexRange = Range(tokenMatch.range(at: 1), in: resolvedTemplate) else { continue }
        guard let transformNameRange = Range(tokenMatch.range(at: 2), in: resolvedTemplate) else { continue }

        let captureIndexRaw = String(resolvedTemplate[captureIndexRange])
        guard let captureIndex = Int(captureIndexRaw), captureIndex >= 0 else {
            logWarning(
                "[RegexReplacement] Invalid capture index '\(captureIndexRaw)' " +
                "pattern=\(summarizeForLogs(regexPattern, maxPreview: 80))"
            )
            resolvedTemplate.replaceSubrange(tokenRange, with: "")
            continue
        }

        let transformName = String(resolvedTemplate[transformNameRange]).trimmingCharacters(in: .whitespacesAndNewlines)

        let captureValue: String
        if captureIndex < match.numberOfRanges,
           match.range(at: captureIndex).location != NSNotFound,
           let captureRange = Range(match.range(at: captureIndex), in: source) {
            captureValue = String(source[captureRange])
        } else {
            captureValue = ""
        }

        let transformedValue = applyPlaceholderTransform(
            captureValue,
            transformName: transformName,
            placeholderKey: "capture:\(captureIndex)"
        )
        let escapedTransformedValue = NSRegularExpression.escapedTemplate(for: transformedValue)
        resolvedTemplate.replaceSubrange(tokenRange, with: escapedTransformedValue)
    }

    return resolvedTemplate
}

/// Foundation's replacement-template parser consumes a single backslash
/// before arbitrary characters.  Protect the literal backslash+n produced by
/// v3's even-run decoder before handing a template to Foundation.
private func foundationReplacementTemplate(_ value: String) -> String {
    let characters = Array(value)
    var result = String()
    result.reserveCapacity(value.count)

    var index = 0
    while index < characters.count {
        guard characters[index] == "\\" else {
            result.append(characters[index])
            index += 1
            continue
        }

        var slashCount = 0
        while index < characters.count, characters[index] == "\\" {
            slashCount += 1
            index += 1
        }
        if index < characters.count, characters[index] == "n" {
            result.append(String(repeating: "\\", count: slashCount * 2))
            result.append("n")
            index += 1
        } else {
            result.append(String(repeating: "\\", count: slashCount))
        }
    }
    return result
}

/// Applies multiple regex replacements to a string in sequence
/// - Parameters:
///   - input: The input string to perform replacements on
///   - replacements: Array of tuples containing regex pattern and replacement string
/// - Returns: The string with all regex replacements applied
func applyRegexReplacements(
    to input: String,
    replacements: [(regex: String, replacement: String)],
    preserveLiteralBackslashN: Bool = false
) -> String {
    var result = input
    var changedRules = 0
    
    for (index, replacementRule) in replacements.enumerated() {
        let regexPattern = replacementRule.regex
        let replacement = replacementRule.replacement
        do {
            let regex = try NSRegularExpression(pattern: regexPattern, options: [])
            let beforeReplace = result
            let normalizedReplacementTemplate = normalizeBraceCaptureReferences(in: replacement)
            let foundationTemplate = preserveLiteralBackslashN
                ? foundationReplacementTemplate(normalizedReplacementTemplate)
                : normalizedReplacementTemplate

            if replacementTemplateHasCaptureTransforms(normalizedReplacementTemplate) {
                let matches = regex.matches(in: result, options: [], range: NSRange(result.startIndex..., in: result))
                if !matches.isEmpty {
                    var updated = result
                    for match in matches.reversed() {
                        guard let matchRange = Range(match.range, in: updated) else { continue }
                        let resolvedTemplate = resolveCaptureTransformTemplateForMatch(
                            replacementTemplate: foundationTemplate,
                            match: match,
                            source: updated,
                            regexPattern: regexPattern
                        )
                        let replacementString = regex.replacementString(
                            for: match,
                            in: updated,
                            offset: 0,
                            template: resolvedTemplate
                        )
                        updated.replaceSubrange(matchRange, with: replacementString)
                    }
                    result = updated
                }
            } else {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: range,
                    withTemplate: foundationTemplate
                )
            }

            let changed = beforeReplace != result
            if changed {
                changedRules += 1
            }
            if changed || isVerboseLogDetailEnabled() {
                logDebug(
                    "[RegexReplacement] Rule \(index + 1)/\(replacements.count) changed=\(changed) " +
                    "inputLen=\(beforeReplace.count) outputLen=\(result.count) " +
                    "pattern=\(summarizeForLogs(regexPattern, maxPreview: 80)) " +
                    "replacement=\(summarizeForLogs(replacement, maxPreview: 80))"
                )
            }
        } catch {
            // If regex compilation fails, log the error but continue with other replacements
            logError("[RegexReplacement] Invalid regex pattern \(redactForLogs(regexPattern)): \(error.localizedDescription)")
        }
    }

    if !replacements.isEmpty {
        logDebug(
            "[RegexReplacement] Summary rulesTotal=\(replacements.count) " +
            "rulesChanged=\(changedRules) inputLen=\(input.count) outputLen=\(result.count)"
        )
    }
    
    return result
}

// MARK: - Unified Placeholder Processing

/// Processes both XML and dynamic placeholders for any action type
/// This ensures XML placeholders work consistently across all action types (Insert, URL, Shortcut, Shell, AppleScript)
func processAllPlaceholders(action: String, metaJson: [String: Any], actionType: ActionType) -> PlaceholderProcessingResult {
    logDebug("[UnifiedPlaceholders] Processing placeholders for \(actionType) action")
    // Insert actions have a Macrowhisper escape layer in addition to JSON.
    // Decode only the action template, never metadata values, so a literal
    // backslash+n returned by a placeholder remains literal content.
    var result = actionType == .insert
        ? decodeMacrowhisperNewlineEscapes(action)
        : action
    var updatedMetaJson = metaJson
    var extractedXMLTags: [String: String] = [:]
    
    // First, process XML placeholders if llmResult or result is available
    if let llmResult = metaJson["llmResult"] as? String, !llmResult.isEmpty {
        // logDebug("[UnifiedPlaceholders] Original llmResult: '\(llmResult)'")
        let (cleaned, tags) = processXmlPlaceholders(action: result, llmResult: llmResult)
        // logDebug("[UnifiedPlaceholders] Cleaned llmResult: '\(cleaned)'")
        if redactedLogsEnabled {
            logDebug("[UnifiedPlaceholders] Extracted tags: [REDACTED count=\(tags.count)]")
        } else {
            logDebug("[UnifiedPlaceholders] Extracted tags: \(tags)")
        }
        updatedMetaJson["llmResult"] = cleaned
        extractedXMLTags = tags
    } else if let regularResult = metaJson["result"] as? String, !regularResult.isEmpty {
        // logDebug("[UnifiedPlaceholders] Original result: '\(regularResult)'")
        let (cleaned, tags) = processXmlPlaceholders(action: result, llmResult: regularResult)
        if redactedLogsEnabled {
            logDebug("[UnifiedPlaceholders] Extracted tags: [REDACTED count=\(tags.count)]")
        } else {
            logDebug("[UnifiedPlaceholders] Extracted tags: \(tags)")
        }
        updatedMetaJson["result"] = cleaned
        extractedXMLTags = tags
    }
    
    // Process XML and dynamic placeholders in one pass over the original
    // template. XML content is resolved from the side table and therefore is
    // never expanded again as dynamic placeholder syntax.
    let dynamicResult = processDynamicPlaceholders(
        action: result,
        metaJson: updatedMetaJson,
        actionType: actionType,
        extractedXMLTags: extractedXMLTags,
        decodeInsertEscapes: false
    )
    result = dynamicResult.text
    
    // logDebug("[UnifiedPlaceholders] Final processed action: '\(result)'")
    return PlaceholderProcessingResult(text: result)
}

// MARK: - CLI Clipboard Helper

/// Gets recent clipboard content for CLI execution context using the existing ClipboardMonitor
/// This avoids creating duplicate clipboard monitoring instances
func getRecentClipboardContentForCLI() -> String {
    // Use the existing ClipboardMonitor from RecordingsFolderWatcher if available
    if let watcher = recordingsWatcher {
        let clipboardMonitor = watcher.getClipboardMonitor()
        return clipboardMonitor.getRecentClipboardContent()
    }
    
    // Fallback: if no watcher is available, return empty string
    logDebug("[ClipboardContextPlaceholder] No RecordingsFolderWatcher available for CLI clipboard access")
    return ""
}

/// Gets recent clipboard content for CLI execution context with stacking support
/// This avoids creating duplicate clipboard monitoring instances
/// - Parameter enableStacking: Whether to enable clipboard stacking (from configuration)
/// - Returns: Formatted clipboard content (single content or XML-tagged stack)
func getRecentClipboardContentForCLIWithStacking(enableStacking: Bool) -> String {
    // Use the existing ClipboardMonitor from RecordingsFolderWatcher if available
    if let watcher = recordingsWatcher {
        let clipboardMonitor = watcher.getClipboardMonitor()
        return clipboardMonitor.getRecentClipboardContentWithStacking(enableStacking: enableStacking)
    }
    
    // Fallback: if no watcher is available, return empty string
    logDebug("[ClipboardContextPlaceholder] No RecordingsFolderWatcher available for CLI clipboard access")
    return ""
} 
