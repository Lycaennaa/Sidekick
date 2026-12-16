import Foundation

func calculatorCaptures(for pattern: String, in input: String) -> [String]? {
    guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
        return nil
    }
    let range = NSRange(input.startIndex..., in: input)
    guard let match = expression.firstMatch(in: input, range: range) else { return nil }
    return (0..<match.numberOfRanges).map { index in
        guard let range = Range(match.range(at: index), in: input) else { return "" }
        return String(input[range])
    }
}

extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
