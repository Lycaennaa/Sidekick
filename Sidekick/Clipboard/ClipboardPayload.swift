import CoreGraphics
import Foundation

func attributedSourceApplication<Value: Equatable>(
    previous: Value?,
    current: Value?,
    applicationChanged: Bool
) -> Value? {
    !applicationChanged && previous == current ? current : nil
}

nonisolated func byteCountLabel(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
}

nonisolated func isLocalFileURL(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    guard let host = url.host else { return true }
    return host.isEmpty || host.caseInsensitiveCompare("localhost") == .orderedSame
}
enum ClipboardImageEnrichmentKind: Equatable, Sendable {
    case data
    case localFile
}

struct ClipboardImageEnrichmentRequest: Equatable, Sendable {
    let generation: UInt64
    let kind: ClipboardImageEnrichmentKind
    let source: Source

    enum Source: Equatable, Sendable {
        case data(Data, typeIdentifier: String)
        case localFile(URL, typeIdentifier: String)
    }

    init(generation: UInt64, data: Data, typeIdentifier: String) {
        self.generation = generation
        kind = .data
        source = .data(data, typeIdentifier: typeIdentifier)
    }

    init(generation: UInt64, localFileURL: URL, typeIdentifier: String) {
        self.generation = generation
        kind = .localFile
        source = .localFile(localFileURL, typeIdentifier: typeIdentifier)
    }

    nonisolated var typeIdentifier: String {
        switch source {
        case let .data(_, typeIdentifier), let .localFile(_, typeIdentifier):
            typeIdentifier
        }
    }
}

struct ClipboardImageEnrichment: @unchecked Sendable {
    let generation: UInt64
    let kind: ClipboardImageEnrichmentKind
    let thumbnail: CGImage
    let imageFooter: String?
}

enum ClipboardPayloadClassification: Equatable, Sendable {
    case files(
        generation: UInt64,
        firstName: String,
        count: Int,
        overflow: Bool,
        uncertain: Bool,
        representativeFileURL: URL?,
        imageEnrichment: ClipboardImageEnrichmentRequest?
    )
    case image(
        generation: UInt64,
        byteCount: Int?,
        imageEnrichment: ClipboardImageEnrichmentRequest?
    )
    case text(
        generation: UInt64,
        preview: String?,
        oversizedByteCount: Int?
    )
    case generic(generation: UInt64, typeDescription: String?)
    case unavailable(generation: UInt64)

    var generation: UInt64 {
        switch self {
        case let .files(generation, _, _, _, _, _, _):
            return generation
        case let .image(generation, _, _):
            return generation
        case let .text(generation, _, _):
            return generation
        case let .generic(generation, _):
            return generation
        case let .unavailable(generation):
            return generation
        }
    }
}

nonisolated struct ClipboardTextMetrics: Equatable, Sendable {
    let wordCount: Int
    let characterCount: Int
    let tokenCount: Int?

    var formattedDescription: String {
        let words = "\(wordCount) \(wordCount == 1 ? "word" : "words")"
        let characters = "\(characterCount) \(characterCount == 1 ? "character" : "characters")"
        let description = "\(words) • \(characters)"
        guard let tokenCount else { return description }
        return description + " • \(tokenCount) \(tokenCount == 1 ? "token" : "tokens")"
    }

    static func count(in text: String, using tokenizer: ClipboardTokenizer? = nil) async -> Self {
        let tokenCount: Int?
        if let tokenizer {
            tokenCount = try? await tokenizer.countTokens(in: text)
        } else {
            tokenCount = nil
        }
        return measure(in: text, tokenCount: tokenCount)
    }

    static func measure(in text: String, tokenCount: Int? = nil) -> Self {
        var wordCount = 0
        var characterCount = 0
        var isInWord = false

        for character in text {
            characterCount += 1
            if character.isWhitespace {
                isInWord = false
            } else if !isInWord {
                wordCount += 1
                isInWord = true
            }
        }

        return Self(
            wordCount: wordCount,
            characterCount: characterCount,
            tokenCount: tokenCount
        )
    }
}

struct ClipboardTextFingerprint: Equatable, Sendable {
    let typeIdentifier: String
    let itemTypeIdentifiers: [String]
    let byteCount: Int
    let digest: Data
}

struct ClipboardPayloadAnalysis: Equatable, Sendable {
    let classification: ClipboardPayloadClassification
    let textFingerprint: ClipboardTextFingerprint?
    let textMetrics: ClipboardTextMetrics?
}
