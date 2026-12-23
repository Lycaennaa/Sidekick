import Foundation

/// One plain-language piece of a pattern. Every case renders itself, so the
/// view only ever manipulates choices, never regex syntax.
nonisolated enum RegexPart: Equatable, Sendable {
    /// Matches this text exactly, with regex metacharacters escaped.
    case literal(String)
    /// Matches one letter, digit, or underscore.
    case wordCharacter
    /// Matches one letter, digit, or underscore.
    case letterDigitOrUnderscore
    /// Matches one ASCII digit.
    case digit
    /// Matches one ASCII letter.
    case letter
    /// Matches one hexadecimal digit: 0–9, a–f, or A–F.
    case hexDigit
    /// Matches any character except a newline.
    case anyCharacter
    /// Matches one of the listed words (e.g. com, org, net).
    case oneOfWords([String])
    /// Matches one of the listed characters.
    case oneOf([String])
    /// Matches a character that is not one of the listed characters.
    case notOneOf([String])
    /// Matches a comma followed by exactly three digits (thousands group).
    case commaGroup
    /// Matches a word character or a hyphen (for hashtags like #hello-world).
    case wordOrHyphen
    /// Matches a web-address tail: non-space characters ending on a
    /// non-punctuation character (so a trailing period is excluded but
    /// internal dots and slashes are kept).
    case urlTail
    /// Matches a word character or hyphen, ending on a word character
    /// (for hashtag tails: #hello-world, not #hello- or #-foo).
    case wordOrHyphenTail
    /// Matches a word character that is not preceded by a word
    /// character or a dot (the start of an email local part).
    case wordCharStart
    /// Matches a dot followed by one or more word characters (a dotted
    /// segment of an email local part, so doubled dots are rejected).
    case dotWordGroup
    /// Matches an uppercase letter followed by any number of lowercase letters.
    case capitalizedWord
    /// Matches a whole word, separated by spaces or punctuation.
    case wordBoundary
    /// Matches the start of a line.
    case startOfLine
    /// Matches the end of a line.
    case endOfLine

    /// Anchors (word boundary, start/end of line) take no repeat; every
    /// other part can be repeated.
    var takesQuantifier: Bool {
        switch self {
        case .wordBoundary, .startOfLine, .endOfLine: return false
        default: return true
        }
    }

    var label: String {
        switch self {
        case .literal(let text): "The exact text “\(text)”"
        case .wordCharacter: "Any letter, number, or underscore"
        case .letterDigitOrUnderscore: "Any letter, number, or underscore"
        case .digit: "Any digit"
        case .letter: "Any letter"
        case .hexDigit: "Any hex digit (0–9, a–f, A–F)"
        case .anyCharacter: "Any character except a line break"
        case .oneOf(let choices): "One of: \(choices.joined(separator: ", "))"
        case .oneOfWords(let words): "One of these words: \(words.joined(separator: ", "))"
        case .notOneOf(let choices): "Any character except: \(choices.joined(separator: ", "))"
        case .commaGroup: "A comma and 3 digits (like ,299)"
        case .wordOrHyphen: "Any letter, number, underscore, or hyphen"
        case .urlTail: "The rest of a web address, ending on a real character"
        case .wordOrHyphenTail: "A word character, hyphen, or word character run ending on a word character"
        case .wordCharStart: "A word character that starts a word"
        case .dotWordGroup: "A dot followed by word characters (like .doe)"
        case .capitalizedWord: "A capitalized word (e.g. Apple)"
        case .wordBoundary: "Word boundary"
        case .startOfLine: "Start of line"
        case .endOfLine: "End of line"
        }
    }

    var explanation: String {
        switch self {
        case .literal: "Matches that text exactly."
        case .wordCharacter: "Matches a single character that can appear inside a word."
        case .letterDigitOrUnderscore: "Matches a single letter, digit, or underscore."
        case .digit: "Matches one digit, 0–9."
        case .letter: "Matches one letter, a–z or A–Z."
        case .hexDigit: "Matches one hexadecimal digit: 0–9, a–f, or A–F."
        case .anyCharacter: "Matches any one character except a line break."
        case .oneOf: "Matches exactly one character from the list."
        case .oneOfWords: "Matches one whole word from the list."
        case .notOneOf: "Matches any single character that is not in the list."
        case .commaGroup: "Matches a comma followed by exactly three digits."
        case .wordOrHyphen: "Matches a single letter, number, underscore, or hyphen."
        case .urlTail: "Matches a run of non-space characters ending on a character that is not sentence punctuation."
        case .wordOrHyphenTail: "Matches a word character or hyphen run that ends on a word character."
        case .wordCharStart: "Matches a word character that is not preceded by a word character or a dot."
        case .dotWordGroup: "Matches a dot followed by one or more word characters."
        case .capitalizedWord: "Matches an uppercase letter followed by lowercase letters."
        case .wordBoundary: "Only matches right before or after a word, never inside one."
        case .startOfLine: "Only matches at the very beginning of a line."
        case .endOfLine: "Only matches at the very end of a line."
        }
    }

    var fragment: String {
        switch self {
        case .literal(let text): Self.escapeLiteral(text)
        case .wordCharacter: "\\w"
        case .letterDigitOrUnderscore: "[A-Za-z0-9_]"
        case .digit: "\\d"
        case .letter: "[A-Za-z]"
        case .hexDigit: "[0-9A-Fa-f]"
        case .anyCharacter: "."
        case .oneOf(let choices): "[" + choices.map(Self.escapeCharacterClass).joined() + "]"
        case .oneOfWords(let words): "(?:" + words.map(Self.escapeLiteral).joined(separator: "|") + ")"
        case .notOneOf(let choices): "[^" + choices.map(Self.escapeCharacterClass).joined() + "]"
        case .capitalizedWord: "[A-Z][a-z]*"
        case .commaGroup: ",\\d{3}"
        case .wordOrHyphen: "[\\w-]"
        case .urlTail: "[^\\s]*[^\\s.,;:!?)\\]\\}\"\'<>]"
        case .wordOrHyphenTail: "[\\w-]*\\w"
        case .wordCharStart: "(?<![\\w.])\\w"
        case .dotWordGroup: "\\.\\w+"
        case .wordBoundary: "\\b"
        case .startOfLine: "^"
        case .endOfLine: "$"
        }
    }

    /// Escapes regex metacharacters so the text matches literally.
    static func escapeLiteral(_ text: String) -> String {
        var result = ""
        for character in text {
            if ".^$|?*+()[]{}\\-".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    private static func escapeCharacterClass(_ choice: String) -> String {
        choice.map { character in
            switch character {
            case "\\", "]", "^", "-": "\\" + String(character)
            default: String(character)
            }
        }.joined()
    }
}

/// How many times the previous part may repeat.
nonisolated enum RegexQuantifier: Equatable, Sendable {
    case exactly(Int)
    case atLeast(Int)
    case between(Int, Int)
    case oneOrMore
    case zeroOrMore
    case zeroOrOne

    var label: String {
        switch self {
        case .exactly(let count): count == 1 ? "Exactly 1 time" : "Exactly \(count) times"
        case .atLeast(let count): "At least \(count) times"
        case .between(let low, let high): "Between \(low) and \(high) times"
        case .oneOrMore: "One or more times"
        case .zeroOrMore: "Any number of times, including none"
        case .zeroOrOne: "Once or not at all"
        }
    }

    var suffix: String {
        switch self {
        case .exactly(let count): "{\(count)}"
        case .atLeast(let count): "{\(count),}"
        case .between(let low, let high): "{\(low),\(high)}"
        case .oneOrMore: "+"
        case .zeroOrMore: "*"
        case .zeroOrOne: "?"
        }
    }

    /// Whether the quantifier can meaningfully apply to a part.
    static func canApply(_ quantifier: RegexQuantifier, to part: RegexPart) -> Bool {
        part.takesQuantifier
    }
}

/// One step in the pattern: a part plus an optional repeat.
nonisolated struct RegexStep: Equatable, Sendable {
    var part: RegexPart
    var quantifier: RegexQuantifier?

    var fragment: String {
        let base = part.fragment
        guard let quantifier else { return base }
        // Group multi-character fragments so the quantifier binds to the
        // whole part: a literal like "the" or a multi-character class
        // fragment must be grouped, while a single character class or a
        // single escaped atom already binds correctly.
        let needsGroup = base.count > 1
            && !(base.hasPrefix("[") && base.hasSuffix("]"))
            && !(base.hasPrefix("\\") && base.count == 2)
        return (needsGroup ? "(?:\(base))" : base) + quantifier.suffix
    }
}

/// Builds a pattern from steps and tests text against it. Pure Foundation:
/// no UI, no state, so the whole feature is testable headlessly.
enum RegexBuilder {
    /// Joins steps into a pattern string. An empty pattern matches nothing
    /// useful, so it renders as an empty string and is reported invalid.
    static func pattern(for steps: [RegexStep]) -> String {
        steps.map(\.fragment).joined()
    }

    /// Human-readable error when the pattern cannot be used. Returns nil
    /// for a non-empty pattern. Every step-building path enforces
    /// `RegexQuantifier.canApply`, so a generated pattern always compiles.
    static func invalidReason(for steps: [RegexStep]) -> String? {
        steps.isEmpty ? "Add at least one building block." : nil
    }

    /// Ranges of every match for a raw pattern string, for highlighting in
    /// the preview. Returns empty when the pattern cannot compile.
    static func matchRanges(
        in text: String, pattern: String, caseInsensitive: Bool = false
    ) -> [NSRange] {
        match(in: text, pattern: pattern, caseInsensitive: caseInsensitive).ranges
    }

    /// One compile of a pattern, returning both whether it compiled and
    /// the match ranges. Callers that need validity and ranges derive
    /// both from this single build instead of compiling twice.
    nonisolated static func match(
        in text: String, pattern: String, caseInsensitive: Bool = false
    ) -> (isValid: Bool, ranges: [NSRange]) {
        guard !pattern.isEmpty,
              let expression = NSRegularExpression.make(
                  withPattern: pattern, caseInsensitive: caseInsensitive)
        else { return (false, []) }
        let ranges = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .map(\.range)
        return (true, ranges)
    }

    /// Ranges of every match, for highlighting in the preview.
    static func matchRanges(
        in text: String, steps: [RegexStep], caseInsensitive: Bool = false
    ) -> [NSRange] {
        matchRanges(
            in: text, pattern: pattern(for: steps), caseInsensitive: caseInsensitive)
    }

    /// True when a hand-edited pattern string compiles.
    static func isValidPattern(_ pattern: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        return NSRegularExpression.make(withPattern: pattern) != nil
    }

    /// All matches in order, as plain substrings.
    static func matches(in text: String, steps: [RegexStep], caseInsensitive: Bool = false) -> [String] {
        matchRanges(in: text, steps: steps, caseInsensitive: caseInsensitive).compactMap {
            Range($0, in: text).map { String(text[$0]) }
        }
    }

    /// A pattern plus an explanation a non-technical reader can follow.
    static func explanation(for steps: [RegexStep]) -> String {
        guard !steps.isEmpty else { return "No building blocks yet." }
        let pieces = steps.enumerated().map { index, step in
            let base = step.part.label
            guard let quantifier = step.quantifier else { return "\(index + 1). \(base)." }
            return "\(index + 1). \(base), \(quantifier.label.lowercased())."
        }
        return pieces.joined(separator: " ")
    }

    /// Turns one example into a pattern that matches things shaped like it.
    /// Digits become "any digit", hex runs become "any hex digit", letter
    /// runs become "any letter", and every other character stays literal.
    /// Consecutive runs of the same kind collapse into one repeatable block.
    static func steps(fromExample example: String) -> [RegexStep] {
        var steps: [RegexStep] = []
        var run: (kind: RunKind, text: String) = (.none, "")
        for character in example {
            let kind = RunKind(character)
            // A digit right after a hex letter belongs to the same hex run:
            // `#ff8800` is one 6-digit hex value, not hex `ff` plus digits.
            if kind == .digit, run.kind == .hexDigit {
                run.text.append(character)
                continue
            }
            if kind != .none,
               kind == run.kind {
                run.text.append(character)
            } else {
                flush(&steps, run)
                run = (kind, String(character))
            }
        }
        flush(&steps, run)
        return steps
    }

    private static func flush(_ steps: inout [RegexStep], _ run: (kind: RunKind, text: String)) {
        guard !run.text.isEmpty else { return }
        switch run.kind {
        case .digit: steps.append(RegexStep(part: .digit, quantifier: .exactly(run.text.count)))
        case .hexDigit: steps.append(RegexStep(part: .hexDigit, quantifier: .exactly(run.text.count)))
        case .letter: steps.append(RegexStep(part: .letter, quantifier: .exactly(run.text.count)))
        case .other: steps.append(RegexStep(part: .literal(run.text)))
        case .none: break
        }
    }

    /// Digits, hex letters, other letters, and everything else each form
    /// their own run, so a UUID's alternating digit/hex-letter runs stay
    /// separate blocks instead of merging into one loose class.
    private enum RunKind: Equatable {
        case digit, hexDigit, letter, other, none

        init(_ character: Character) {
            switch character {
            case "a"..."f", "A"..."F": self = .hexDigit
            case "0"..."9": self = .digit
            case "a"..."z", "A"..."Z": self = .letter
            default: self = .other
            }
        }
    }
}

// Patterns repeat on every debounced edit; compiling the same pattern
// on each keystroke dominated matching. Cache per (pattern, case);
// bounded so a flood of distinct invalid patterns cannot grow it
// without limit.
nonisolated private struct RegexExpressionKey: Hashable {
    let pattern: String
    let caseInsensitive: Bool
}

private nonisolated let regexExpressionCache = BoundedCache<RegexExpressionKey, NSRegularExpression?>(capacity: 128)

private extension NSRegularExpression {
    nonisolated static func make(withPattern pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression? {
        regexExpressionCache.value(forKey: RegexExpressionKey(pattern: pattern, caseInsensitive: caseInsensitive)) {
            var options: NSRegularExpression.Options = [.anchorsMatchLines]
            if caseInsensitive { options.insert(.caseInsensitive) }
            return try? NSRegularExpression(pattern: pattern, options: options)
        }
    }
}
