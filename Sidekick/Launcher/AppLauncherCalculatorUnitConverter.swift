import Foundation

enum AppLauncherCalculatorUnitConverter {
    private enum Dimension: String {
        case length
        case mass
        case temperature
        case volume
        case speed
        case data
    }

    private enum TemperatureScale {
        case celsius
        case fahrenheit
        case kelvin
    }

    private struct UnitDefinition {
        let name: String
        let symbol: String
        let dimension: Dimension
        let scale: Double
        let aliases: [String]
        let temperatureScale: TemperatureScale?

        init(
            _ name: String,
            _ symbol: String,
            _ dimension: Dimension,
            scale: Double = 1,
            aliases: [String],
            temperatureScale: TemperatureScale? = nil
        ) {
            self.name = name
            self.symbol = symbol
            self.dimension = dimension
            self.scale = scale
            self.aliases = aliases
            self.temperatureScale = temperatureScale
        }
    }

    private static let units: [UnitDefinition] = [
        UnitDefinition("meters", "m", .length, aliases: ["m", "meter", "meters", "metre", "metres"]),
        UnitDefinition("kilometers", "km", .length, scale: 1_000, aliases: ["km", "kilometer", "kilometers", "kilometre", "kilometres"]),
        UnitDefinition("centimeters", "cm", .length, scale: 0.01, aliases: ["cm", "centimeter", "centimeters", "centimetre", "centimetres"]),
        UnitDefinition("millimeters", "mm", .length, scale: 0.001, aliases: ["mm", "millimeter", "millimeters", "millimetre", "millimetres"]),
        UnitDefinition("inches", "in", .length, scale: 0.0254, aliases: ["in", "inch", "inches"]),
        UnitDefinition("feet", "ft", .length, scale: 0.3048, aliases: ["ft", "foot", "feet"]),
        UnitDefinition("yards", "yd", .length, scale: 0.9144, aliases: ["yd", "yard", "yards"]),
        UnitDefinition("miles", "mi", .length, scale: 1_609.344, aliases: ["mi", "mile", "miles"]),

        UnitDefinition("grams", "g", .mass, aliases: ["g", "gram", "grams"]),
        UnitDefinition("kilograms", "kg", .mass, scale: 1_000, aliases: ["kg", "kilogram", "kilograms"]),
        UnitDefinition("milligrams", "mg", .mass, scale: 0.001, aliases: ["mg", "milligram", "milligrams"]),
        UnitDefinition("pounds", "lb", .mass, scale: 453.59237, aliases: ["lb", "lbs", "pound", "pounds"]),
        UnitDefinition("ounces", "oz", .mass, scale: 28.349523125, aliases: ["oz", "ounce", "ounces"]),
        UnitDefinition("stone", "st", .mass, scale: 6_350.29318, aliases: ["st", "stone", "stones"]),

        UnitDefinition("Celsius", "°C", .temperature, aliases: ["c", "°c", "celsius"], temperatureScale: .celsius),
        UnitDefinition("Fahrenheit", "°F", .temperature, aliases: ["f", "°f", "fahrenheit"], temperatureScale: .fahrenheit),
        UnitDefinition("Kelvin", "K", .temperature, aliases: ["k", "kelvin"], temperatureScale: .kelvin),

        UnitDefinition("liters", "L", .volume, aliases: ["l", "liter", "liters", "litre", "litres"]),
        UnitDefinition("milliliters", "mL", .volume, scale: 0.001, aliases: ["ml", "milliliter", "milliliters", "millilitre", "millilitres"]),
        UnitDefinition("US gallons", "gal", .volume, scale: 3.785411784, aliases: ["gal", "gallon", "gallons", "us gallon", "us gallons"]),
        UnitDefinition("US quarts", "qt", .volume, scale: 0.946352946, aliases: ["qt", "quart", "quarts"]),
        UnitDefinition("US pints", "pt", .volume, scale: 0.473176473, aliases: ["pt", "pint", "pints"]),
        UnitDefinition("US cups", "cup", .volume, scale: 0.2365882365, aliases: ["cup", "cups"]),
        UnitDefinition("tablespoons", "tbsp", .volume, scale: 0.01478676478125, aliases: ["tbsp", "tablespoon", "tablespoons"]),
        UnitDefinition("teaspoons", "tsp", .volume, scale: 0.00492892159375, aliases: ["tsp", "teaspoon", "teaspoons"]),
        UnitDefinition("US fluid ounces", "fl oz", .volume, scale: 0.0295735295625, aliases: ["fl oz", "fluid ounce", "fluid ounces", "oz"]),

        UnitDefinition("meters per second", "m/s", .speed, aliases: ["m/s", "mps", "meters per second", "metres per second"]),
        UnitDefinition("kilometers per hour", "km/h", .speed, scale: 1 / 3.6, aliases: ["km/h", "kph", "kmph", "kilometers per hour", "kilometres per hour"]),
        UnitDefinition("miles per hour", "mph", .speed, scale: 0.44704, aliases: ["mph", "miles per hour"]),
        UnitDefinition("feet per second", "ft/s", .speed, scale: 0.3048, aliases: ["ft/s", "feet per second"]),
        UnitDefinition("knots", "kn", .speed, scale: 0.514444444444, aliases: ["kn", "knot", "knots", "kt"]),

        UnitDefinition("bytes", "B", .data, aliases: ["B", "byte", "bytes"]),
        UnitDefinition("bits", "b", .data, scale: 0.125, aliases: ["b", "bit", "bits"]),
        UnitDefinition("kilobytes", "kB", .data, scale: 1_000, aliases: ["kB", "KB", "kilobyte", "kilobytes"]),
        UnitDefinition("megabytes", "MB", .data, scale: 1_000_000, aliases: ["MB", "megabyte", "megabytes"]),
        UnitDefinition("gigabytes", "GB", .data, scale: 1_000_000_000, aliases: ["GB", "gigabyte", "gigabytes"]),
        UnitDefinition("terabytes", "TB", .data, scale: 1_000_000_000_000, aliases: ["TB", "terabyte", "terabytes"]),
        UnitDefinition("kibibytes", "KiB", .data, scale: 1_024, aliases: ["KiB", "kibibyte", "kibibytes"]),
        UnitDefinition("mebibytes", "MiB", .data, scale: 1_048_576, aliases: ["MiB", "mebibyte", "mebibytes"]),
        UnitDefinition("gibibytes", "GiB", .data, scale: 1_073_741_824, aliases: ["GiB", "gibibyte", "gibibytes"]),
        UnitDefinition("tebibytes", "TiB", .data, scale: 1_099_511_627_776, aliases: ["TiB", "tebibyte", "tebibytes"])
    ]

    static func results(
        for query: String,
        locale: Locale = .current
    ) -> [AppLauncherCalculatorResult] {
        guard query.utf8.count <= 512,
              let captures = captures(for: query),
              let valueText = captures[safe: 1],
              let sourceText = captures[safe: 2],
              let targetText = captures[safe: 3],
              let value = AppLauncherCalculatorMathParser.parseDecimal(valueText, locale: locale) else {
            return []
        }

        let sourceUnits = matchingUnits(for: sourceText)
        let targetUnits = matchingUnits(for: targetText)
        let pairs = sourceUnits.flatMap { source in
            targetUnits.compactMap { target -> (UnitDefinition, UnitDefinition)? in
                source.dimension == target.dimension ? (source, target) : nil
            }
        }
        guard !pairs.isEmpty else { return [] }

        let input = NSDecimalNumber(decimal: value).doubleValue
        guard input.isFinite else { return [] }

        return pairs.prefix(5).compactMap { source, target in
            let baseValue = convertToBase(input, using: source)
            let convertedValue = convertFromBase(baseValue, using: target)
            guard convertedValue.isFinite else { return nil }

            let sourceValue = AppLauncherCalculatorMathParser.format(value, locale: locale, maximumFractionDigits: 6)
            let targetValue = AppLauncherCalculatorMathParser.format(
                Decimal(convertedValue),
                locale: locale,
                maximumFractionDigits: 6
            )
            let answer = "\(sourceValue) \(source.symbol) → \(targetValue) \(target.symbol)"
            let interpretation = "Convert \(source.name) to \(target.name)"
            let swappedQuery = "\(targetValue) \(target.symbol) to \(source.symbol)"
            return AppLauncherCalculatorResult(
                query: query,
                answer: answer,
                interpretation: interpretation,
                swappedQuery: swappedQuery
            )
        }
    }

    // Built once: the alias alternation is sorted longest-first so the
    // regex prefers "kilometers" over "km" without backtracking.
    private static let unitPattern: String = {
        let aliases = Array(Set(units.flatMap(\.aliases)))
            .sorted { lhs, rhs in lhs.count == rhs.count ? lhs < rhs : lhs.count > rhs.count }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        let number = "([+-]?(?:[0-9]+(?:[.,][0-9]+)?|[.,][0-9]+))"
        return "^\\s*\(number)\\s*(\(aliases))\\s+(?:to|in|as)\\s+(\(aliases))\\s*$"
    }()

    private static func captures(for query: String) -> [String]? {
        calculatorCaptures(for: unitPattern, in: query)
    }

    private static func matchingUnits(for alias: String) -> [UnitDefinition] {
        let exactMatches = units.filter { $0.aliases.contains(alias) }
        if !exactMatches.isEmpty { return exactMatches }
        return units.filter { unit in
            unit.aliases.contains { $0.localizedCaseInsensitiveCompare(alias) == .orderedSame }
        }
    }

    private static func convertToBase(_ value: Double, using unit: UnitDefinition) -> Double {
        switch unit.temperatureScale {
        case .celsius:
            return value
        case .fahrenheit:
            return (value - 32) * 5 / 9
        case .kelvin:
            return value - 273.15
        case nil:
            return value * unit.scale
        }
    }

    private static func convertFromBase(_ value: Double, using unit: UnitDefinition) -> Double {
        switch unit.temperatureScale {
        case .celsius:
            return value
        case .fahrenheit:
            return value * 9 / 5 + 32
        case .kelvin:
            return value + 273.15
        case nil:
            return value / unit.scale
        }
    }
}
