import Foundation

enum SmartInsertHeuristics {
    enum BrowserAmbiguousNewlineBoundaryResolution: String {
        case unresolved
        case beforeNewline
        case lineStart

        var label: String { rawValue }
    }

    struct BrowserAmbiguousNewlineGeometryEvidence {
        let caretMidY: Double
        let previousMidY: Double
        let nextMidY: Double
    }

    struct BrowserInlineCaretDriftEvidence {
        let caretX: Double
        let rightCharacterMinX: Double
        let rightCharacterMaxX: Double
        let caretAndRightShareLine: Bool
        let rightCharacterIsWhitespace: Bool
        let rightCharacterContainsLineBreak: Bool
        let rightCharacterIsWord: Bool
        let rightCharacterIsTerminalPunctuation: Bool
        let hasNextNonWhitespaceAfterRight: Bool
        let nextCharacterAfterRightMinX: Double?
        let nextCharacterAfterRightIsWhitespace: Bool
        let nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation: Bool
        let rightCharacterFollowedBySentenceBoundaryBeforeNextNonWhitespace: Bool
        let nextNonWhitespaceAfterRightStartsUppercase: Bool

        init(
            caretX: Double,
            rightCharacterMinX: Double = 0,
            rightCharacterMaxX: Double,
            caretAndRightShareLine: Bool,
            rightCharacterIsWhitespace: Bool,
            rightCharacterContainsLineBreak: Bool = false,
            rightCharacterIsWord: Bool,
            rightCharacterIsTerminalPunctuation: Bool,
            hasNextNonWhitespaceAfterRight: Bool = false,
            nextCharacterAfterRightMinX: Double? = nil,
            nextCharacterAfterRightIsWhitespace: Bool,
            nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation: Bool,
            rightCharacterFollowedBySentenceBoundaryBeforeNextNonWhitespace: Bool,
            nextNonWhitespaceAfterRightStartsUppercase: Bool
        ) {
            self.caretX = caretX
            self.rightCharacterMinX = rightCharacterMinX
            self.rightCharacterMaxX = rightCharacterMaxX
            self.caretAndRightShareLine = caretAndRightShareLine
            self.rightCharacterIsWhitespace = rightCharacterIsWhitespace
            self.rightCharacterContainsLineBreak = rightCharacterContainsLineBreak
            self.rightCharacterIsWord = rightCharacterIsWord
            self.rightCharacterIsTerminalPunctuation = rightCharacterIsTerminalPunctuation
            self.hasNextNonWhitespaceAfterRight = hasNextNonWhitespaceAfterRight
            self.nextCharacterAfterRightMinX = nextCharacterAfterRightMinX
            self.nextCharacterAfterRightIsWhitespace = nextCharacterAfterRightIsWhitespace
            self.nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation = nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation
            self.rightCharacterFollowedBySentenceBoundaryBeforeNextNonWhitespace = rightCharacterFollowedBySentenceBoundaryBeforeNextNonWhitespace
            self.nextNonWhitespaceAfterRightStartsUppercase = nextNonWhitespaceAfterRightStartsUppercase
        }
    }

    struct BrowserRootSelectionEvidence {
        let selectionLocation: Int
        let selectionLength: Int
        let textLength: Int
        let hasLeftEvidence: Bool
        let hasRightEvidence: Bool
    }

    struct BrowserOverrideEvidence {
        let role: String
        let mappedRootLocation: Int
        let rootSelectionLocation: Int
        let gapContainsLineBreak: Bool
        let hasLocalLeftEvidence: Bool
        let hasLocalRightEvidence: Bool
        let hasMappedLeftEvidence: Bool
        let hasMappedRightEvidence: Bool
        let mappedLeftCharacter: Character?
        let mappedLeftNonWhitespaceCharacter: Character?
        let mappedRightNonWhitespaceCharacter: Character?
    }

    private static let inputLikeRoles: Set<String> = [
        "AXTextArea",
        "AXTextField",
        "AXSearchField",
        "AXComboBox"
    ]
    private static let recoverableStaticTextDeltaThreshold = 48
    private static let terminalSentencePunctuation = ".!?"

    /// Some terminals expose decorative font glyphs on the left and empty
    /// screen cells as NULs on the right. Neither signal alone indicates a prompt.
    static func isDecoratedPrompt(
        leftLinePrefix: String,
        rightText: String,
        selectionLength: Int
    ) -> Bool {
        guard selectionLength == 0, rightText.utf8.starts(with: [0, 0]),
              let last = leftLinePrefix.unicodeScalars.last,
              CharacterSet.whitespaces.contains(last) else { return false }

        var glyphCount = 0
        for scalar in leftLinePrefix.unicodeScalars.reversed() {
            if CharacterSet.whitespaces.contains(scalar) { continue }
            if scalar.properties.generalCategory == .privateUse {
                glyphCount += 1
            } else if glyphCount == 0 || scalar != "~" {
                // Allow the shell's home-directory abbreviation inside the prompt.
                // Any command or prose after the decoration keeps normal casing.
                return false
            }
        }
        return glyphCount >= 2
    }

    /// Some accessibility providers expose a placeholder as the field value,
    /// occasionally followed by a text-layout sentinel. Only trust the field's
    /// own placeholder and a collapsed caret at the end of that value.
    static func isEmptyPlaceholderValue(
        value: String,
        placeholder: String?,
        selectionLocation: Int,
        selectionLength: Int
    ) -> Bool {
        guard selectionLength == 0, let placeholder, !placeholder.isEmpty else {
            return false
        }

        let sentinelUnits: Set<UInt16> = [0x000A, 0x000D, 0x2028, 0x2029, 0x200B, 0x2060, 0xFEFF]
        guard placeholder.unicodeScalars.contains(where: {
            !CharacterSet.whitespacesAndNewlines.contains($0) &&
                !sentinelUnits.contains(UInt16(exactly: $0.value) ?? 0)
        }) else {
            return false
        }

        let placeholderLength = placeholder.utf16.count
        let valueLength = value.utf16.count
        guard valueLength >= placeholderLength, valueLength - placeholderLength <= 2,
              value.utf16.starts(with: placeholder.utf16) else {
            return false
        }
        let suffix = Array(value.utf16.dropFirst(placeholderLength))
        let hasAllowedSuffix = suffix.isEmpty ||
            (suffix.count == 1 && sentinelUnits.contains(suffix[0])) ||
            suffix == [0x000D, 0x000A]
        return hasAllowedSuffix &&
            (selectionLocation == placeholderLength || selectionLocation == valueLength)
    }

    static func isAmbiguousBrowserNewlineBoundary(
        leftCharacter: Character?,
        leftNonWhitespaceCharacter: Character?,
        rightCharacter: Character?,
        rightNonWhitespaceCharacter: Character?,
        rightHasLineBreakBeforeNextNonWhitespace: Bool
    ) -> Bool {
        guard rightHasLineBreakBeforeNextNonWhitespace,
              rightCharacter?.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }) == true,
              let rightNonWhitespaceCharacter,
              startsWithUppercaseLetter(rightNonWhitespaceCharacter) else {
            return false
        }

        let effectiveLeft: Character?
        if let leftCharacter, !leftCharacter.isWhitespace {
            effectiveLeft = leftCharacter
        } else {
            effectiveLeft = leftNonWhitespaceCharacter
        }

        guard let effectiveLeft else {
            return false
        }

        return terminalSentencePunctuation.contains(effectiveLeft)
    }

    static func resolveAmbiguousBrowserNewlineBoundaryUsingGeometry(
        _ evidence: BrowserAmbiguousNewlineGeometryEvidence
    ) -> BrowserAmbiguousNewlineBoundaryResolution {
        let lineSeparation = abs(evidence.nextMidY - evidence.previousMidY)
        guard lineSeparation >= 4 else {
            return .unresolved
        }

        let distanceToPrevious = abs(evidence.caretMidY - evidence.previousMidY)
        let distanceToNext = abs(evidence.caretMidY - evidence.nextMidY)
        let minimumConfidenceGap = max(1.5, lineSeparation * 0.12)

        if distanceToPrevious + minimumConfidenceGap < distanceToNext {
            return .beforeNewline
        }

        if distanceToNext + minimumConfidenceGap < distanceToPrevious {
            return .lineStart
        }

        return .unresolved
    }

    static func shouldNormalizeAmbiguousNewlineBoundaryForSentenceInsertion(
        insertionIsSentenceLike: Bool,
        browserAmbiguousNewlineBoundaryResolution: BrowserAmbiguousNewlineBoundaryResolution
    ) -> Bool {
        insertionIsSentenceLike && browserAmbiguousNewlineBoundaryResolution == .lineStart
    }

    static func shouldCorrectBrowserInlineCaretDrift(
        _ evidence: BrowserInlineCaretDriftEvidence
    ) -> Bool {
        guard evidence.caretAndRightShareLine else {
            return false
        }

        let caretPastRightCharacter = evidence.caretX >= evidence.rightCharacterMaxX - 1.5
        guard caretPastRightCharacter else {
            return false
        }

        if evidence.rightCharacterIsWhitespace {
            if evidence.rightCharacterContainsLineBreak && !evidence.hasNextNonWhitespaceAfterRight {
                return false
            }

            if let nextCharacterAfterRightMinX = evidence.nextCharacterAfterRightMinX,
               !evidence.nextCharacterAfterRightIsWhitespace {
                let caretAtNextCharacterStart = evidence.caretX >= nextCharacterAfterRightMinX - 1.0
                if !caretAtNextCharacterStart {
                    return false
                }
            } else {
                let rightCharacterWidth = evidence.rightCharacterMaxX - evidence.rightCharacterMinX
                if rightCharacterWidth >= 2.0 {
                    let whitespaceCommitThreshold = evidence.rightCharacterMinX + (rightCharacterWidth * 0.6)
                    if evidence.caretX < whitespaceCommitThreshold {
                        return false
                    }
                }
            }

            return true
        }

        if evidence.rightCharacterIsWord && evidence.nextCharacterAfterRightIsWhitespace {
            return true
        }

        if evidence.rightCharacterIsWord && evidence.nextCharacterAfterRightIsSentenceBoundaryTerminalPunctuation {
            return true
        }

        if evidence.rightCharacterIsTerminalPunctuation && !evidence.hasNextNonWhitespaceAfterRight {
            return true
        }

        return shouldStopBrowserInlineCaretDriftAfterCorrection(evidence)
    }

    static func shouldStopBrowserInlineCaretDriftAfterCorrection(
        _ evidence: BrowserInlineCaretDriftEvidence
    ) -> Bool {
        evidence.rightCharacterIsTerminalPunctuation &&
            evidence.rightCharacterFollowedBySentenceBoundaryBeforeNextNonWhitespace &&
            evidence.nextNonWhitespaceAfterRightStartsUppercase
    }

    static func shouldInspectBrowserDescendants(_ evidence: BrowserRootSelectionEvidence) -> Bool {
        let selectionEnd = evidence.selectionLocation + evidence.selectionLength
        let missingLeftUnexpected = evidence.selectionLocation > 0 && !evidence.hasLeftEvidence
        let missingRightUnexpected = selectionEnd < evidence.textLength && !evidence.hasRightEvidence
        return missingLeftUnexpected || missingRightUnexpected
    }

    static func shouldAllowBrowserDescendantOverride(_ evidence: BrowserOverrideEvidence) -> Bool {
        guard !inputLikeRoles.contains(evidence.role) else {
            return true
        }

        let deltaFromRootSelection = abs(evidence.mappedRootLocation - evidence.rootSelectionLocation)
        if !evidence.hasLocalLeftEvidence &&
            evidence.hasMappedLeftEvidence &&
            !allowsRecoverableStaticTextLeftBoundaryGap(
                evidence,
                deltaFromRootSelection: deltaFromRootSelection
            ) {
            return false
        }

        if !evidence.hasLocalRightEvidence && evidence.hasMappedRightEvidence {
            return false
        }

        return true
    }

    private static func allowsRecoverableStaticTextLeftBoundaryGap(
        _ evidence: BrowserOverrideEvidence,
        deltaFromRootSelection: Int
    ) -> Bool {
        guard evidence.role == "AXStaticText" else {
            return false
        }

        guard deltaFromRootSelection <= recoverableStaticTextDeltaThreshold else {
            return false
        }

        if evidence.gapContainsLineBreak {
            return false
        }

        if evidence.mappedRootLocation > 0 &&
            SmartInsertBoundary.isLineStartBoundary(evidence.mappedLeftCharacter) {
            return true
        }

        guard let mappedLeftNonWhitespaceCharacter = evidence.mappedLeftNonWhitespaceCharacter,
              let mappedRightNonWhitespaceCharacter = evidence.mappedRightNonWhitespaceCharacter else {
            return false
        }

        return terminalSentencePunctuation.contains(mappedLeftNonWhitespaceCharacter) &&
            startsWithUppercaseLetter(mappedRightNonWhitespaceCharacter)
    }

    private static func startsWithUppercaseLetter(_ character: Character) -> Bool {
        String(character).rangeOfCharacter(from: .uppercaseLetters) != nil
    }

    static func shouldInsertLeadingSpace(
        immediateLeftIsWhitespace: Bool,
        startsWithBoundaryNeedingLeadingSpace: Bool,
        isImmediatelyAfterOpeningWrapper: Bool,
        shouldInsertLeadingSpaceForMarkdownList: Bool,
        shouldInsertLeadingSpaceAfterWord: Bool,
        shouldInsertLeadingSpaceAfterPunctuation: Bool,
        shouldInsertLeadingSpaceBeforeOpeningWrapper: Bool
    ) -> Bool {
        guard startsWithBoundaryNeedingLeadingSpace else {
            return false
        }

        guard !isImmediatelyAfterOpeningWrapper else {
            return false
        }

        if shouldInsertLeadingSpaceForMarkdownList {
            return true
        }

        if immediateLeftIsWhitespace {
            return false
        }

        return shouldInsertLeadingSpaceAfterWord ||
            shouldInsertLeadingSpaceAfterPunctuation ||
            shouldInsertLeadingSpaceBeforeOpeningWrapper
    }

    static func shouldInsertTrailingSpace(
        immediateRightIsWhitespace: Bool,
        effectiveRightIsWord: Bool,
        insertedTextEndsWithJoinableBoundary: Bool
    ) -> Bool {
        guard !immediateRightIsWhitespace else {
            return false
        }

        guard effectiveRightIsWord else {
            return false
        }

        return insertedTextEndsWithJoinableBoundary
    }
}
