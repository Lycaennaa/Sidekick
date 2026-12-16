import Foundation

enum AppLauncherCalculatorQueryParser {
    static func results(
        for query: String,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> [AppLauncherCalculatorResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 512 else { return [] }

        if let results = percentageResults(for: trimmed, locale: locale) { return results }
        let conversions = AppLauncherCalculatorUnitConverter.results(for: trimmed, locale: locale)
        if !conversions.isEmpty { return conversions }
        let dateTime = AppLauncherCalculatorDateTimeParser.results(
            for: trimmed,
            now: now,
            locale: locale,
            timeZone: timeZone
        )
        if !dateTime.isEmpty { return dateTime }
        if let result = AppLauncherCalculatorMathParser.result(for: trimmed, locale: locale) {
            return [result]
        }
        return []
    }

    private static func percentageResults(
        for query: String,
        locale: Locale
    ) -> [AppLauncherCalculatorResult]? {
        let number = "([+-]?(?:[0-9]+(?:[.,][0-9]+)?|[.,][0-9]+))"
        if let result = percentageOfResult(query, locale: locale, number: number) {
            return [result]
        }
        if let result = namedPercentageActionResult(query, locale: locale, number: number) {
            return [result]
        }
        if let result = discountPercentageResult(query, locale: locale, number: number) {
            return [result]
        }
        if let result = relativePercentageResult(query, locale: locale) {
            return [result]
        }
        return nil
    }

    private static func percentageOfResult(
        _ query: String,
        locale: Locale,
        number: String
    ) -> AppLauncherCalculatorResult? {
        guard let groups = calculatorCaptures(for: "^\\s*\(number)\\s*%\\s*of\\s*\(number)\\s*$", in: query),
              let percentText = groups[safe: 1],
              let baseText = groups[safe: 2],
              let percent = AppLauncherCalculatorMathParser.parseDecimal(percentText, locale: locale),
              let base = AppLauncherCalculatorMathParser.parseDecimal(baseText, locale: locale) else {
            return nil
        }
        let result = base * percent / 100
        return answer(
            query,
            value: AppLauncherCalculatorMathParser.format(result, locale: locale),
            interpretation: "\(percentText)% of \(baseText)"
        )
    }

    private static func namedPercentageActionResult(
        _ query: String,
        locale: Locale,
        number: String
    ) -> AppLauncherCalculatorResult? {
        let pattern = "^\\s*\(number)\\s*%\\s*(tip|tax|vat|discount)\\s+(?:on|of|in)\\s*\(number)\\s*$"
        guard let groups = calculatorCaptures(for: pattern, in: query),
              let percentText = groups[safe: 1],
              let action = groups[safe: 2]?.lowercased(),
              let baseText = groups[safe: 3],
              let percent = AppLauncherCalculatorMathParser.parseDecimal(percentText, locale: locale),
              let base = AppLauncherCalculatorMathParser.parseDecimal(baseText, locale: locale) else {
            return nil
        }
        return percentageAction(
            query,
            action: action,
            operands: PercentageOperands(
                percent: percent,
                percentText: percentText,
                base: base,
                baseText: baseText
            ),
            locale: locale
        )
    }

    private static func discountPercentageResult(
        _ query: String,
        locale: Locale,
        number: String
    ) -> AppLauncherCalculatorResult? {
        let pattern = "^\\s*\(number)\\s*%\\s*(off|discount|decrease)\\s+(?:from|on)?\\s*\(number)\\s*$"
        guard let groups = calculatorCaptures(for: pattern, in: query),
              let percentText = groups[safe: 1],
              let baseText = groups[safe: 3],
              let percent = AppLauncherCalculatorMathParser.parseDecimal(percentText, locale: locale),
              let base = AppLauncherCalculatorMathParser.parseDecimal(baseText, locale: locale) else {
            return nil
        }
        return percentageAction(
            query,
            action: "discount",
            operands: PercentageOperands(
                percent: percent,
                percentText: percentText,
                base: base,
                baseText: baseText
            ),
            locale: locale
        )
    }

    private static func relativePercentageResult(
        _ query: String,
        locale: Locale
    ) -> AppLauncherCalculatorResult? {
        infixPercentageAdjustmentResult(query, locale: locale)
            ?? explicitPercentageAdjustmentResult(query, locale: locale)
    }

    private static func infixPercentageAdjustmentResult(
        _ query: String,
        locale: Locale
    ) -> AppLauncherCalculatorResult? {
        let amount = "([0-9]+(?:[.,][0-9]+)?)\\s*%"
        if let groups = calculatorCaptures(
            for: "^\\s*(.+?)\\s*(?:\\+|plus|increase by)\\s*\(amount)\\s*$",
            in: query
        ), let baseText = groups[safe: 1], let percentText = groups[safe: 2] {
            return adjustmentAnswer(
                query,
                baseText: baseText,
                percentText: percentText,
                increases: true,
                locale: locale
            )
        }
        if let groups = calculatorCaptures(
            for: "^\\s*(.+?)\\s*(?:-|−|less|minus|decrease by)\\s*\(amount)\\s*$",
            in: query
        ), let baseText = groups[safe: 1], let percentText = groups[safe: 2] {
            return adjustmentAnswer(
                query,
                baseText: baseText,
                percentText: percentText,
                increases: false,
                locale: locale
            )
        }
        return nil
    }

    private static func explicitPercentageAdjustmentResult(
        _ query: String,
        locale: Locale
    ) -> AppLauncherCalculatorResult? {
        let amount = "([0-9]+(?:[.,][0-9]+)?)\\s*%"
        if let groups = calculatorCaptures(
            for: "^\\s*\(amount)\\s*(increase|increase by)\\s+(?:from|on)\\s*(.+?)\\s*$",
            in: query
        ), let percentText = groups[safe: 1], let baseText = groups[safe: 3] {
            return adjustmentAnswer(
                query,
                baseText: baseText,
                percentText: percentText,
                increases: true,
                locale: locale
            )
        }
        if let groups = calculatorCaptures(
            for: "^\\s*\(amount)\\s*(decrease|decrease by)\\s+(?:from|on)\\s*(.+?)\\s*$",
            in: query
        ), let percentText = groups[safe: 1], let baseText = groups[safe: 3] {
            return adjustmentAnswer(
                query,
                baseText: baseText,
                percentText: percentText,
                increases: false,
                locale: locale
            )
        }
        return nil
    }

    private static func adjustmentAnswer(
        _ query: String,
        baseText: String,
        percentText: String,
        increases: Bool,
        locale: Locale
    ) -> AppLauncherCalculatorResult? {
        guard let base = AppLauncherCalculatorMathParser.evaluate(baseText, locale: locale),
              let percent = AppLauncherCalculatorMathParser.parseDecimal(percentText, locale: locale) else {
            return nil
        }
        let amount = base * percent / 100
        let total = increases ? base + amount : base - amount
        let action = increases ? "Increase" : "Decrease"
        return answer(
            query,
            value: AppLauncherCalculatorMathParser.format(total, locale: locale),
            interpretation: "\(action) \(AppLauncherCalculatorMathParser.format(base, locale: locale)) by \(percentText)%"
        )
    }

    private struct PercentageOperands {
        let percent: Decimal
        let percentText: String
        let base: Decimal
        let baseText: String
    }

    private static func percentageAction(
        _ query: String,
        action: String,
        operands: PercentageOperands,
        locale: Locale
    ) -> AppLauncherCalculatorResult {
        let amount = operands.base * operands.percent / 100
        let total = action == "discount" ? operands.base - amount : operands.base + amount
        let formattedAmount = AppLauncherCalculatorMathParser.format(amount, locale: locale)
        let formattedTotal = AppLauncherCalculatorMathParser.format(total, locale: locale)
        let answer: String
        switch action {
        case "tip":
            answer = "Tip \(formattedAmount) · Total \(formattedTotal)"
        case "tax", "vat":
            answer = "Tax \(formattedAmount) · Total \(formattedTotal)"
        default:
            answer = "Discount \(formattedAmount) · Pay \(formattedTotal)"
        }
        return AppLauncherCalculatorResult(
            query: query,
            answer: answer,
            interpretation: "\(operands.percentText)% \(action) on \(operands.baseText)",
        )
    }



    private static func answer(
        _ query: String,
        value: String,
        interpretation: String
    ) -> AppLauncherCalculatorResult {
        AppLauncherCalculatorResult(
            query: query,
            answer: value,
            interpretation: interpretation,
        )
    }

}
