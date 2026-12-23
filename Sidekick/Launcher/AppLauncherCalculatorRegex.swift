import Foundation

func calculatorCaptures(for pattern: String, in input: String) -> [String]? {
    guard let expression = compiledExpression(for: pattern) else {
        return nil
    }
    let range = NSRange(input.startIndex..., in: input)
    guard let match = expression.firstMatch(in: input, range: range) else { return nil }
    return (0..<match.numberOfRanges).map { index in
        guard let range = Range(match.range(at: index), in: input) else { return "" }
        return String(input[range])
    }
}
// Patterns are fixed strings built by the calculator parsers; compiling the
// same pattern on every keystroke dominated search. Cache per pattern string.
private let calculatorExpressionCache = BoundedCache<String, NSRegularExpression?>(capacity: 64)

private func compiledExpression(for pattern: String) -> NSRegularExpression? {
    calculatorExpressionCache.value(forKey: pattern) {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}

extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
