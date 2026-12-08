import Foundation

struct TextSelectionMetrics: Equatable, Sendable {
    let wordCount: Int
    let nonWhitespaceCharacterCount: Int
    let tokenCount: Int?
}

struct TextSelectionPresentationAnalysis: Sendable {
    let metrics: TextSelectionMetrics
    let localFileURL: URL?
}

enum TextSelectionMetricsCalculator {
    nonisolated static func measure(_ text: String, tokenCount: Int? = nil) -> TextSelectionMetrics {
        measure(text, tokenCount: tokenCount, cancellationCheck: {})
    }

    nonisolated static func measure(
        _ text: String,
        tokenCount: Int? = nil,
        cancellationCheck: () throws -> Void
    ) rethrows -> TextSelectionMetrics {
        var wordCount = 0
        var characterCount = 0
        var isInWord = false
        var charactersUntilCheck = 0

        for character in text {
            if charactersUntilCheck == 0 {
                try cancellationCheck()
            }
            charactersUntilCheck = (charactersUntilCheck + 1) & 0xff
            if character.isWhitespace {
                isInWord = false
            } else {
                characterCount += 1
                if !isInWord {
                    wordCount += 1
                    isInWord = true
                }
            }
        }
        try cancellationCheck()

        return TextSelectionMetrics(
            wordCount: wordCount,
            nonWhitespaceCharacterCount: characterCount,
            tokenCount: tokenCount
        )
    }
}
struct TextSelectionCountVisibility: Equatable, Sendable {
    let words: Bool
    let characters: Bool
    let tokens: Bool
}