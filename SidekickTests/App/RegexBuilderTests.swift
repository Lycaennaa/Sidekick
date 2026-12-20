@testable import Sidekick
import XCTest

final class RegexBuilderTests: XCTestCase {
    func testLiteralEscapesRegexMetacharacters() {
        let steps = [RegexStep(part: .literal("a.b"))]
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "a\\.b")
        XCTAssertEqual(
            RegexBuilder.matches(in: "a.b axb aXb", steps: steps),
            ["a.b"]
        )
    }

    func testDigitQuantifier() {
        let steps = [RegexStep(part: .digit, quantifier: .exactly(3))]
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "\\d{3}")
        XCTAssertEqual(
            RegexBuilder.matches(in: "call 555 and 42 now", steps: steps),
            ["555"]
        )
    }

    func testMultiCharacterLiteralGroupsForQuantifier() {
        let steps = [RegexStep(part: .literal("the"), quantifier: .zeroOrMore)]
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "(?:the)*")
        // Zero-length matches are reported for every gap, as NSRegularExpression does.
        XCTAssertEqual(
            RegexBuilder.matches(in: "thethe cat", steps: steps),
            ["thethe", "", "", "", "", ""]
        )
    }

    func testCharacterClassesAndNegation() {
        XCTAssertEqual(RegexBuilder.pattern(for: [RegexStep(part: .oneOf(["a", "b"]))]), "[ab]")
        XCTAssertEqual(
            RegexBuilder.pattern(for: [RegexStep(part: .notOneOf(["a", "b"]))]),
            "[^ab]"
        )
        XCTAssertEqual(
            RegexBuilder.matches(
                in: "abca",
                steps: [RegexStep(part: .oneOf(["a", "b"]), quantifier: .oneOrMore)]
            ),
            ["ab", "a"]
        )
    }

    func testCapitalizedWord() {
        let steps = [RegexStep(part: .capitalizedWord)]
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "[A-Z][a-z]*")
        XCTAssertEqual(
            RegexBuilder.matches(in: "Apple banana Cherry", steps: steps),
            ["Apple", "Cherry"]
        )
    }

    func testWordBoundaryFindsStandaloneDigits() {
        let steps = [
            RegexStep(part: .wordBoundary),
            RegexStep(part: .digit, quantifier: .exactly(5))
        ]
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "\\b\\d{5}")
        // A boundary exists before each run, even when letters follow.
        XCTAssertEqual(RegexBuilder.matches(in: "code 90210x and 90210", steps: steps), ["90210", "90210"])
    }

    func testStartAndEndOfLineAnchors() {
        let steps = [
            RegexStep(part: .startOfLine),
            RegexStep(part: .letter, quantifier: .oneOrMore),
            RegexStep(part: .endOfLine)
        ]
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "^[A-Za-z]+$")
        XCTAssertEqual(RegexBuilder.matches(in: "hello\nworld x", steps: steps), ["hello"])
    }

    func testCaseInsensitiveMatching() {
        let steps = [RegexStep(part: .literal("hello"))]
        XCTAssertEqual(RegexBuilder.matches(in: "HELLO hello", steps: steps), ["hello"])
        XCTAssertEqual(
            RegexBuilder.matches(in: "HELLO hello", steps: steps, caseInsensitive: true),
            ["HELLO", "hello"]
        )
    }

    func testEmptyPatternIsInvalidAndMatchesNothing() {
        XCTAssertEqual(RegexBuilder.invalidReason(for: []), "Add at least one building block.")
        XCTAssertNil(RegexBuilder.invalidReason(for: [RegexStep(part: .digit)]))
        XCTAssertEqual(RegexBuilder.matches(in: "anything", steps: []), [])
    }

    func testExplanationNamesEachBlock() {
        let steps = [
            RegexStep(part: .digit, quantifier: .exactly(4)),
            RegexStep(part: .literal("-"))
        ]
        XCTAssertEqual(
            RegexBuilder.explanation(for: steps),
            "1. Any digit, exactly 4 times. 2. The exact text “-”."
        )
    }

    func testEveryPresetIsValidAndMatchesItsSample() {
        for preset in RegexBuilderPresets.all {
            XCTAssertTrue(
                RegexBuilder.isValidPattern(RegexBuilder.pattern(for: preset.steps)),
                "\(preset.title) should build a valid pattern"
            )
            XCTAssertFalse(
                RegexBuilder.matches(in: preset.sampleText, steps: preset.steps).isEmpty,
                "\(preset.title) should match its sample text"
            )
        }
    }

    func testEmailPresetFindsOnlyAddresses() {
        guard let email = RegexBuilderPresets.families.first { $0.title == "Email addresses" }?.presets.first
        else { return XCTFail("Missing Email addresses preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: email.sampleText, steps: email.steps),
            ["jane@example.com", "bob@corp.co.uk"]
        )
    }

    func testPhonePresetFindsFormattedNumbers() {
        guard let phone = RegexBuilderPresets.families.first { $0.title == "Phone numbers" }?.presets.first
        else { return XCTFail("Missing Phone numbers preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: phone.sampleText, steps: phone.steps),
            ["(555) 123-4567", "555.987.6543"]
        )
    }

    func testMatchThisGeneralizesDateExample() {
        let steps = RegexBuilder.steps(fromExample: "2024-01-31")
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "\\d{4}\\-\\d{2}\\-\\d{2}")
        XCTAssertEqual(
            RegexBuilder.matches(in: "Due 2025-12-25, not 12/25/2025.", steps: steps),
            ["2025-12-25"]
        )
    }

    func testMatchThisGeneralizesHexColorExample() {
        let steps = RegexBuilder.steps(fromExample: "#ff8800")
        XCTAssertEqual(RegexBuilder.pattern(for: steps), "#[0-9A-Fa-f]{6}")
        XCTAssertEqual(RegexBuilder.matches(in: "Use #00c2ff here", steps: steps), ["#00c2ff"])
    }

    func testMatchThisGeneralizesUUIDExample() {
        let example = "550e8400-e29b-41d4-a716-446655440000"
        let steps = RegexBuilder.steps(fromExample: example)
        XCTAssertTrue(RegexBuilder.isValidPattern(RegexBuilder.pattern(for: steps)))
        XCTAssertEqual(RegexBuilder.matches(in: example, steps: steps), [example])
    }

    func testMatchThisKeepsPlainWordsLiteral() {
        let steps = RegexBuilder.steps(fromExample: "hello-world")
        XCTAssertEqual(RegexBuilder.matches(in: "say hello-world now", steps: steps), ["hello-world"])
        XCTAssertEqual(RegexBuilder.matches(in: "say hello.world now", steps: steps), [])
    }

    func testHexColorPresetFindsSixDigitColors() {
        guard let preset = RegexBuilderPresets.families.first { $0.title == "Hex colors" }?.presets.first
        else { return XCTFail("Missing Hex colors preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: preset.sampleText, steps: preset.steps),
            ["#ff8800", "#00c2ff"]
        )
    }

    func testUUIDPresetFindsIdentifiers() {
        guard let preset = RegexBuilderPresets.families.first { $0.title == "UUIDs" }?.presets.first
        else { return XCTFail("Missing UUIDs preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: preset.sampleText, steps: preset.steps),
            ["550e8400-e29b-41d4-a716-446655440000"]
        )
    }

    func testFilePathPresetFindsPaths() {
        guard let preset = RegexBuilderPresets.families.first { $0.title == "File paths" }?.presets.first
        else { return XCTFail("Missing File paths preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: preset.sampleText, steps: preset.steps),
            ["/Users/jamz/notes.txt", "/tmp/report.pdf"]
        )
    }

    func testEveryFamilyHasAtLeastOnePreset() {
        for family in RegexBuilderPresets.families {
            XCTAssertFalse(family.presets.isEmpty, "\(family.title) has no presets")
        }
    }

    func testVariationPresetMatchesItsSample() {
        guard let dates = RegexBuilderPresets.families.first(where: { $0.title == "Dates" }),
              let usDate = dates.presets.first(where: { $0.title == "Dates (MM/DD/YYYY)" })
        else { return XCTFail("Missing Dates family or US variation") }
        XCTAssertEqual(
            RegexBuilder.matches(in: usDate.sampleText, steps: usDate.steps),
            ["01/31/2024"]
        )
    }

    func testDayFirstDateVariationMatchesDayFirstOnly() {
        guard let dates = RegexBuilderPresets.families.first(where: { $0.title == "Dates" }),
              let dayFirst = dates.presets.first(where: { $0.title == "Dates (DD/MM/YYYY)" })
        else { return XCTFail("Missing Dates family or DD/MM/YYYY variation") }
        XCTAssertEqual(
            RegexBuilder.matches(in: dayFirst.sampleText, steps: dayFirst.steps),
            ["31/01/2024"]
        )
    }

    func testMatchReturnsValidityAndRangesFromOneCompile() {
        let good = RegexBuilder.match(in: "call 555 now", pattern: "\\d{3}")
        XCTAssertTrue(good.isValid)
        XCTAssertEqual(good.ranges.count, 1)
        let bad = RegexBuilder.match(in: "call 555 now", pattern: "[unclosed")
        XCTAssertFalse(bad.isValid)
        XCTAssertEqual(bad.ranges, [])
        let empty = RegexBuilder.match(in: "call 555 now", pattern: "")
        XCTAssertFalse(empty.isValid)
        XCTAssertEqual(empty.ranges, [])
    }

    func testRawPatternMatchingValidatesHandEdits() {
        XCTAssertTrue(RegexBuilder.isValidPattern("\\d{3}"))
        XCTAssertFalse(RegexBuilder.isValidPattern("[unclosed"))
        XCTAssertFalse(RegexBuilder.isValidPattern(""))
        XCTAssertEqual(
            RegexBuilder.matchRanges(in: "call 555 now", pattern: "\\d{3}").count,
            1
        )
        XCTAssertEqual(RegexBuilder.matchRanges(in: "call 555 now", pattern: "[unclosed"), [])
    }

    func testStateApplyPresetClearsHandEditAndReplacesSteps() {
        var state = RegexBuilderState()
        state.setHandEditedPattern()
        state.applyPreset(RegexPreset(
            title: "T", blurb: "B", steps: [RegexStep(part: .digit)],
            sampleText: "123"))
        XCTAssertFalse(state.patternIsHandEdited)
        XCTAssertEqual(state.steps, [RegexStep(part: .digit)])
        XCTAssertEqual(state.displayPattern, "\\d")
    }

    func testStateSetRepeatRejectsAnchors() {
        var state = RegexBuilderState()
        state.addPiece(part: .startOfLine, quantifier: .oneOrMore)
        XCTAssertNil(state.steps.first?.quantifier)
        state.setRepeat(.oneOrMore)
        XCTAssertNil(state.steps.first?.quantifier)
    }

    func testStateAddPieceAppliesRepeatWhenAllowed() {
        var state = RegexBuilderState()
        state.addPiece(part: .digit, quantifier: .exactly(3))
        XCTAssertEqual(state.steps.first?.quantifier, .exactly(3))
    }

    func testStateHandEditedPatternHidesBuiltPattern() {
        var state = RegexBuilderState()
        state.addPiece(part: .digit, quantifier: nil)
        state.setHandEditedPattern()
        XCTAssertEqual(state.displayPattern, "")
        XCTAssertTrue(state.patternIsHandEdited)
    }

    func testStateResetClearsEverything() {
        var state = RegexBuilderState()
        state.addPiece(part: .digit, quantifier: nil)
        state.setCaseInsensitive(true)
        state.reset()
        XCTAssertEqual(state.steps, [])
        XCTAssertFalse(state.caseInsensitive)
        XCTAssertFalse(state.patternIsHandEdited)
    }

    func testStateMatchExampleClearsHandEditAndBuildsSteps() {
        var state = RegexBuilderState()
        state.setHandEditedPattern()
        state.matchExample("2024-01-31")
        XCTAssertFalse(state.patternIsHandEdited)
        XCTAssertFalse(state.steps.isEmpty)
        XCTAssertEqual(state.displayPattern, RegexBuilder.pattern(for: state.steps))
    }

    func testStateSetRepeatAppliesAndClearsHandEdit() {
        var state = RegexBuilderState()
        state.addPiece(part: .digit, quantifier: nil)
        state.setHandEditedPattern()
        state.setRepeat(.exactly(4))
        XCTAssertEqual(state.steps.first?.quantifier, .exactly(4))
        XCTAssertFalse(state.patternIsHandEdited)
    }

    func testEmailPresetMatchesDottedLocalPart() {
        guard let email = RegexBuilderPresets.families.first { $0.title == "Email addresses" }?.presets.first
        else { return XCTFail("Missing Email addresses preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: "Email jane.doe@example.com today.", steps: email.steps),
            ["jane.doe@example.com"])
    }

    func testCurrencyPresetsMatchThousandsSeparators() {
        guard let cents = RegexBuilderPresets.families.first { $0.title == "Currency amounts" }?.presets.first,
              let whole = RegexBuilderPresets.families.first { $0.title == "Currency amounts" }?.presets.last
        else { return XCTFail("Missing currency presets") }
        XCTAssertEqual(
            RegexBuilder.matches(in: cents.sampleText, steps: cents.steps),
            ["$12.99", "$1,299.50"])
        XCTAssertEqual(
            RegexBuilder.matches(in: whole.sampleText, steps: whole.steps),
            ["$12", "$1,299"])
    }

    func testWebsitePresetDoesNotSwallowTrailingPeriod() {
        guard let web = RegexBuilderPresets.families.first { $0.title == "Websites" }?.presets.first
        else { return XCTFail("Missing Websites preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: web.sampleText, steps: web.steps),
            ["https://example.com/page", "http://docs.example.org"])
    }

    func testHashtagPresetMatchesHyphenatedTags() {
        guard let tags = RegexBuilderPresets.families.first { $0.title == "Hashtags" }?.presets.first
        else { return XCTFail("Missing Hashtags preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: tags.sampleText, steps: tags.steps),
            ["#swiftui", "#hello-world"])
    }

    func testWebsitePresetKeepsTrailingSlashAndShortHosts() {
        guard let web = RegexBuilderPresets.families.first { $0.title == "Websites" }?.presets.first
        else { return XCTFail("Missing Websites preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: "Go to https://example.com/ now", steps: web.steps),
            ["https://example.com/"])
        XCTAssertEqual(
            RegexBuilder.matches(in: "Go to http://a now", steps: web.steps),
            ["http://a"])
    }

    func testHashtagPresetRejectsLeadingHyphen() {
        guard let tags = RegexBuilderPresets.families.first { $0.title == "Hashtags" }?.presets.first
        else { return XCTFail("Missing Hashtags preset") }
        XCTAssertEqual(RegexBuilder.matches(in: "Tag #-foo now", steps: tags.steps), [])
    }

    func testWebsitePresetExcludesClosingDelimiters() {
        guard let web = RegexBuilderPresets.families.first { $0.title == "Websites" }?.presets.first
        else { return XCTFail("Missing Websites preset") }
        XCTAssertEqual(
            RegexBuilder.matches(in: "(see http://example.com)", steps: web.steps),
            ["http://example.com"])
        XCTAssertEqual(
            RegexBuilder.matches(in: "\"http://example.com\"", steps: web.steps),
            ["http://example.com"])
    }

    func testEmailPresetRejectsLeadingAndDoubledDots() {
        guard let email = RegexBuilderPresets.families.first { $0.title == "Email addresses" }?.presets.first
        else { return XCTFail("Missing Email addresses preset") }
        XCTAssertEqual(RegexBuilder.matches(in: "Email .jane@example.com now", steps: email.steps), [])
        XCTAssertEqual(RegexBuilder.matches(in: "Email jane..doe@example.com now", steps: email.steps), [])
    }

    func testHashtagPresetMatchesSingleCharacterTags() {
        guard let tags = RegexBuilderPresets.families.first { $0.title == "Hashtags" }?.presets.first
        else { return XCTFail("Missing Hashtags preset") }
        XCTAssertEqual(RegexBuilder.matches(in: "Tag #a now", steps: tags.steps), ["#a"])
    }

    func testDayFirstAndMonthFirstDatePatternsShareShape() {
        // MM/DD/YYYY and DD/MM/YYYY are the same regex shape; the
        // distinction is only which group is the day.
        guard let dates = RegexBuilderPresets.families.first(where: { $0.title == "Dates" }),
              let usDate = dates.presets.first(where: { $0.title == "Dates (MM/DD/YYYY)" }),
              let dayFirst = dates.presets.first(where: { $0.title == "Dates (DD/MM/YYYY)" })
        else { return XCTFail("Missing Dates family or variations") }
        XCTAssertEqual(
            RegexBuilder.pattern(for: usDate.steps),
            RegexBuilder.pattern(for: dayFirst.steps))
    }

    @MainActor
    func testRegexBuilderViewLoadsWithoutCrashing() {
        let view = RegexBuilderView()
        XCTAssertNotNil(view.subviews.first)
    }
}
