import Foundation

enum AppLauncherCalculatorMathParser {
    private enum Token: Equatable {
        case number(Decimal)
        case plus
        case minus
        case multiply
        case divide
        case leftParenthesis
        case rightParenthesis
        case percent
    }

    private enum ParseFailure: Error {
        case invalidExpression
        case divisionByZero
    }

    static func result(for query: String, locale: Locale = .current) -> AppLauncherCalculatorResult? {
        guard let value = evaluate(query, locale: locale) else { return nil }
        let formatted = format(value, locale: locale)
        return AppLauncherCalculatorResult(
            query: query,
            answer: formatted,
            interpretation: "Calculate \(query)",
        )
    }

    static func evaluate(_ expression: String, locale: Locale = .current) -> Decimal? {
        let normalized = normalizeOperators(in: expression)
        guard let tokens = tokenize(normalized, locale: locale), !tokens.isEmpty else { return nil }

        do {
            var parser = Parser(tokens: tokens)
            let value = try parser.parse()
            guard !value.isNaN else { return nil }
            return value
        } catch {
            return nil
        }
    }

    static func parseDecimal(_ value: String, locale: Locale = .current) -> Decimal? {
        let formatter = decimalFormatter(for: locale)

        guard let number = formatter.number(from: value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        if let decimal = number as? NSDecimalNumber {
            return decimal.decimalValue
        }
        return Decimal(number.doubleValue)
    }

    static func format(_ value: Decimal, locale: Locale = .current, maximumFractionDigits: Int = 10) -> String {
        let formatter = groupingFormatter(for: locale, maximumFractionDigits: maximumFractionDigits)

        return formatter.string(from: NSDecimalNumber(decimal: value)) ?? value.description
    }


    // NumberFormatter construction was per call; cache by locale
    // (and fraction-digit count for the grouping variant).
    private static let formatterCache = BoundedCache<String, NumberFormatter>(capacity: 32)

    private static func decimalFormatter(for locale: Locale) -> NumberFormatter {
        formatterCache.value(forKey: "decimal\u{1}" + locale.identifier) {
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.isLenient = false
            formatter.generatesDecimalNumbers = true
            return formatter
        }
    }

    private static func groupingFormatter(for locale: Locale, maximumFractionDigits: Int) -> NumberFormatter {
        formatterCache.value(forKey: "grouping\u{1}" + locale.identifier + "\u{1}" + String(maximumFractionDigits)) {
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.usesGroupingSeparator = true
            formatter.maximumFractionDigits = maximumFractionDigits
            formatter.minimumFractionDigits = 0
            return formatter
        }
    }

    private static func normalizeOperators(in expression: String) -> String {
        var normalized = expression
        let replacements = [
            ("multiplied by", "*"),
            ("divided by", "/"),
            ("plus", "+"),
            ("minus", "-"),
            ("times", "*"),
            ("over", "/")
        ]
        for (word, symbol) in replacements {
            normalized = normalized.replacingOccurrences(
                of: word,
                with: symbol,
                options: .caseInsensitive
            )
        }
        return normalized
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
    }

    private static func tokenize(_ expression: String, locale: Locale) -> [Token]? {
        var tokens: [Token] = []
        var index = expression.startIndex

        while index < expression.endIndex {
            let character = expression[index]
            if character.isWhitespace {
                index = expression.index(after: index)
                continue
            }

            switch character {
            case "+":
                tokens.append(.plus)
                index = expression.index(after: index)
            case "-":
                tokens.append(.minus)
                index = expression.index(after: index)
            case "*":
                tokens.append(.multiply)
                index = expression.index(after: index)
            case "/":
                tokens.append(.divide)
                index = expression.index(after: index)
            case "(":
                tokens.append(.leftParenthesis)
                index = expression.index(after: index)
            case ")":
                tokens.append(.rightParenthesis)
                index = expression.index(after: index)
            case "%":
                tokens.append(.percent)
                index = expression.index(after: index)
            default:
                guard let number = parseNumber(in: expression, startingAt: &index, locale: locale) else {
                    return nil
                }
                tokens.append(.number(number))
            }
        }

        return tokens
    }
    private static func parseNumber(
        in expression: String,
        startingAt index: inout String.Index,
        locale: Locale
    ) -> Decimal? {
        guard index < expression.endIndex else { return nil }
        let first = expression[index]
        guard first.isNumber || first == "." || first == "," else { return nil }
        let start = index
        while index < expression.endIndex {
            let next = expression[index]
            guard next.isNumber || next == "." || next == "," else { break }
            index = expression.index(after: index)
        }
        let numberText = String(expression[start..<index])
        guard var number = parseDecimal(numberText, locale: locale) else { return nil }
        if let suffix = magnitudeSuffix(in: expression, at: index) {
            number *= suffix.multiplier
            index = suffix.endIndex
        }
        return number
    }

    private static func magnitudeSuffix(
        in expression: String,
        at index: String.Index
    ) -> (multiplier: Decimal, endIndex: String.Index)? {
        guard index < expression.endIndex else { return nil }
        let remaining = expression[index...].lowercased()
        if remaining.hasPrefix("mil") {
            return (1_000_000, expression.index(index, offsetBy: 3))
        }
        if remaining.hasPrefix("bil") {
            return (1_000_000_000, expression.index(index, offsetBy: 3))
        }

        switch expression[index].lowercased() {
        case "k": return (1_000, expression.index(after: index))
        case "m": return (1_000_000, expression.index(after: index))
        case "b": return (1_000_000_000, expression.index(after: index))
        case "t": return (1_000_000_000_000, expression.index(after: index))
        default: return nil
        }
    }

    private struct Parser {
        let tokens: [Token]
        var index = 0

        mutating func parse() throws -> Decimal {
            let result = try parseExpression()
            guard index == tokens.count else { throw ParseFailure.invalidExpression }
            return result
        }

        private mutating func parseExpression() throws -> Decimal {
            var value = try parseTerm()
            while index < tokens.count {
                if consume(.plus) {
                    value += try parseTerm()
                } else if consume(.minus) {
                    value -= try parseTerm()
                } else {
                    break
                }
            }
            return value
        }

        private mutating func parseTerm() throws -> Decimal {
            var value = try parseFactor()
            while index < tokens.count {
                if consume(.multiply) {
                    value *= try parseFactor()
                } else if consume(.divide) {
                    let divisor = try parseFactor()
                    guard divisor != 0 else { throw ParseFailure.divisionByZero }
                    value /= divisor
                } else {
                    break
                }
            }
            return value
        }

        private mutating func parseFactor() throws -> Decimal {
            if consume(.plus) {
                return try parseFactor()
            }
            if consume(.minus) {
                let value = try parseFactor()
                return -value
            }

            let value: Decimal
            if consume(.leftParenthesis) {
                value = try parseExpression()
                guard consume(.rightParenthesis) else { throw ParseFailure.invalidExpression }
            } else {
                guard index < tokens.count, case let .number(number) = tokens[index] else {
                    throw ParseFailure.invalidExpression
                }
                value = number
                index += 1
            }

            if consume(.percent) {
                return value / 100
            }
            return value
        }

        private mutating func consume(_ token: Token) -> Bool {
            guard index < tokens.count, tokens[index] == token else { return false }
            index += 1
            return true
        }
    }
}
