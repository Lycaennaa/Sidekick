import Foundation

/// A ready-made pattern described in plain words, plus example text that
/// shows what it finds. Picking a preset fills the builder instead of
/// asking the user to know regex.
struct RegexPreset: Equatable, Sendable {
    let title: String
    let blurb: String
    let steps: [RegexStep]
    let sampleText: String
}

/// A group of related presets. The first is the default; the rest are
/// variations the user can pick from a pop-up after choosing the family.
struct RegexPresetFamily: Equatable, Sendable {
    let title: String
    let presets: [RegexPreset]

    var hasVariations: Bool { presets.count > 1 }
}

/// Steps that build a "word" as one letter/digit/underscore run. Used by
/// several presets so they stay consistent.
private func wordRun() -> RegexStep {
    RegexStep(part: .letterDigitOrUnderscore, quantifier: .oneOrMore)
}

enum RegexBuilderPresets {
    static let families: [RegexPresetFamily] = [
        RegexPresetFamily(
            title: "Email addresses",
            presets: [
            RegexPreset(
                title: "Email addresses",
                blurb: "Finds addresses like jane@example.com",
                steps: [
                    RegexStep(part: .wordCharStart),
                    RegexStep(part: .wordCharacter, quantifier: .zeroOrMore),
                    RegexStep(part: .dotWordGroup, quantifier: .zeroOrMore),
                    RegexStep(part: .literal("@")),
                    RegexStep(part: .notOneOf(["@", ".", " "]), quantifier: .oneOrMore),
                    RegexStep(part: .literal(".")),
                    RegexStep(part: .letter, quantifier: .atLeast(2)),
                    RegexStep(part: .literal("."), quantifier: .zeroOrOne),
                    RegexStep(part: .letter, quantifier: .zeroOrMore)
                ],
                sampleText: "Email jane@example.com or bob@corp.co.uk today."
            ),
            RegexPreset(
                title: "Email addresses (common endings)",
                blurb: "Only .com, .org, .net, .io, or .co.uk addresses",
                steps: [
                    RegexStep(part: .wordCharStart),
                    RegexStep(part: .wordCharacter, quantifier: .zeroOrMore),
                    RegexStep(part: .dotWordGroup, quantifier: .zeroOrMore),
                    RegexStep(part: .literal("@")),
                    RegexStep(part: .notOneOf(["@", ".", " "]), quantifier: .oneOrMore),
                    RegexStep(part: .literal(".")),
                    RegexStep(part: .oneOfWords(["com", "org", "net", "io", "co.uk"]))
                ],
                sampleText: "Email jane@example.com or bob@corp.co.uk today."
            )
            ]
        ),
        RegexPresetFamily(
            title: "Websites",
            presets: [
                RegexPreset(
                    title: "Websites (http/https)",
                    blurb: "Finds web addresses like https://example.com/page",
                    steps: [
                        RegexStep(part: .literal("http")),
                        RegexStep(part: .literal("s"), quantifier: .zeroOrOne),
                        RegexStep(part: .literal("://")),
                        RegexStep(part: .urlTail)
                    ],
                    sampleText: "Check https://example.com/page and http://docs.example.org."
                ),
                RegexPreset(
                    title: "Websites (www only)",
                    blurb: "Finds addresses like www.example.com",
                    steps: [
                        RegexStep(part: .literal("www.")),
                        RegexStep(part: .notOneOf([" ", "."]), quantifier: .oneOrMore),
                        RegexStep(part: .literal(".")),
                        RegexStep(part: .letter, quantifier: .atLeast(2))
                    ],
                    sampleText: "Visit www.example.com or www.docs.org today."
                )
            ]
        ),
        RegexPresetFamily(
            title: "Phone numbers",
            presets: [
            RegexPreset(
                title: "Phone numbers",
                blurb: "Finds numbers like 555-123-4567 or (555) 123-4567",
                steps: [
                    RegexStep(part: .literal("("), quantifier: .zeroOrOne),
                    RegexStep(part: .digit, quantifier: .exactly(3)),
                    RegexStep(part: .literal(")"), quantifier: .zeroOrOne),
                    RegexStep(part: .oneOf(["-", ".", " "]), quantifier: .zeroOrOne),
                    RegexStep(part: .digit, quantifier: .exactly(3)),
                    RegexStep(part: .oneOf(["-", ".", " "]), quantifier: .zeroOrOne),
                    RegexStep(part: .digit, quantifier: .exactly(4))
                ],
                sampleText: "Call (555) 123-4567 or 555.987.6543 today."
            ),
            RegexPreset(
                title: "Phone numbers (plain digits)",
                blurb: "Finds 10-digit numbers like 5551234567",
                steps: [
                    RegexStep(part: .wordBoundary),
                    RegexStep(part: .digit, quantifier: .exactly(10))
                ],
                sampleText: "Call 5551234567 or 555-123-4567 today."
            )
            ]
        ),
        RegexPresetFamily(
            title: "ZIP codes",
            presets: [
            RegexPreset(
                title: "ZIP codes",
                blurb: "Finds 5-digit codes like 90210",
                steps: [
                    RegexStep(part: .wordBoundary),
                    RegexStep(part: .digit, quantifier: .exactly(5))
                ],
                sampleText: "Ship to 90210 or 10001 please."
            ),
            RegexPreset(
                title: "ZIP codes (+4)",
                blurb: "Finds codes like 90210-1234",
                steps: [
                    RegexStep(part: .wordBoundary),
                    RegexStep(part: .digit, quantifier: .exactly(5)),
                    RegexStep(part: .literal("-")),
                    RegexStep(part: .digit, quantifier: .exactly(4))
                ],
                sampleText: "Ship to 90210-1234 or 10001-5678 please."
            )
            ]
        ),
        RegexPresetFamily(
            title: "Dates",
            presets: [
                RegexPreset(
                    title: "Dates (YYYY-MM-DD)",
                    blurb: "Finds dates like 2024-01-31",
                    steps: [
                        RegexStep(part: .digit, quantifier: .exactly(4)),
                        RegexStep(part: .literal("-")),
                        RegexStep(part: .digit, quantifier: .exactly(2)),
                        RegexStep(part: .literal("-")),
                        RegexStep(part: .digit, quantifier: .exactly(2))
                    ],
                    sampleText: "Due 2024-01-31, not 01/31/2024."
                ),
                RegexPreset(
                    title: "Dates (MM/DD/YYYY)",
                    blurb: "Finds US dates like 01/31/2024 (month first; same shape as DD/MM/YYYY)",
                    steps: [
                        RegexStep(part: .digit, quantifier: .exactly(2)),
                        RegexStep(part: .literal("/")),
                        RegexStep(part: .digit, quantifier: .exactly(2)),
                        RegexStep(part: .literal("/")),
                        RegexStep(part: .digit, quantifier: .exactly(4))
                    ],
                    sampleText: "Due 01/31/2024, not 2024-01-31."
                ),
                RegexPreset(
                    title: "Dates (DD/MM/YYYY)",
                    blurb: "Finds European dates like 31/01/2024 (day first; same shape as MM/DD/YYYY)",
                    steps: [
                        RegexStep(part: .digit, quantifier: .exactly(2)),
                        RegexStep(part: .literal("/")),
                        RegexStep(part: .digit, quantifier: .exactly(2)),
                        RegexStep(part: .literal("/")),
                        RegexStep(part: .digit, quantifier: .exactly(4))
                    ],
                    sampleText: "Due 31/01/2024, not 2024-01-31."
                ),
                RegexPreset(
                    title: "Dates (DD-MM-YYYY)",
                    blurb: "Finds dates like 31-01-2024",
                    steps: [
                        RegexStep(part: .digit, quantifier: .exactly(2)),
                        RegexStep(part: .literal("-")),
                        RegexStep(part: .digit, quantifier: .exactly(2)),
                        RegexStep(part: .literal("-")),
                        RegexStep(part: .digit, quantifier: .exactly(4))
                    ],
                    sampleText: "Due 31-01-2024, not 2024-01-31."
                )
            ]
        ),
        RegexPresetFamily(
            title: "Currency amounts",
            presets: [
                RegexPreset(
                    title: "Currency amounts",
                    blurb: "Finds amounts like $12.99 or $1,299.50",
                    steps: [
                        RegexStep(part: .literal("$")),
                        RegexStep(part: .digit, quantifier: .oneOrMore),
                        RegexStep(part: .commaGroup, quantifier: .zeroOrMore),
                        RegexStep(part: .literal(".")),
                        RegexStep(part: .digit, quantifier: .exactly(2))
                    ],
                    sampleText: "It costs $12.99, and the other one is $1,299.50."
                ),
                RegexPreset(
                    title: "Currency amounts (whole dollars)",
                    blurb: "Finds $12 and $1,299, without cents",
                    steps: [
                        RegexStep(part: .literal("$")),
                        RegexStep(part: .digit, quantifier: .oneOrMore),
                        RegexStep(part: .commaGroup, quantifier: .zeroOrMore)
                    ],
                    sampleText: "It costs $12, and the other one is $1,299."
                )
            ]
        ),
        RegexPresetFamily(
            title: "Hashtags",
            presets: [
            RegexPreset(
                title: "Hashtags",
                blurb: "Finds tags like #swiftui and #hello-world",
                steps: [
                    RegexStep(part: .literal("#")),
                    RegexStep(part: .wordCharacter),
                    RegexStep(part: .wordOrHyphenTail, quantifier: .zeroOrOne)
                ],
                sampleText: "Loving #swiftui and #hello-world today."
            )
            ]
        ),
        RegexPresetFamily(
            title: "Usernames",
            presets: [
                RegexPreset(
                    title: "Usernames",
                    blurb: "Finds @handles like @jane_doe",
                    steps: [
                        RegexStep(part: .literal("@")),
                        RegexStep(part: .wordCharacter, quantifier: .oneOrMore)
                    ],
                    sampleText: "Mention @jane_doe and @bob42, not just @."
                ),
                RegexPreset(
                    title: "Usernames (letters only)",
                    blurb: "Finds @handles with no numbers, like @jane",
                    steps: [
                        RegexStep(part: .literal("@")),
                        RegexStep(part: .letter, quantifier: .oneOrMore)
                    ],
                    sampleText: "Mention @jane and @bob, not @bob42."
                )
            ]
        ),
        RegexPresetFamily(
            title: "Any word",
            presets: [
            RegexPreset(
                title: "Any word",
                blurb: "Finds every run of letters, digits, and underscores",
                steps: [wordRun()],
                sampleText: "The quick brown fox jumps over the lazy dog."
            )
            ]
        ),
        RegexPresetFamily(
            title: "Capitalized words",
            presets: [
            RegexPreset(
                title: "Capitalized words",
                blurb: "Finds words like Apple or Sidekick",
                steps: [RegexStep(part: .capitalizedWord)],
                sampleText: "Apple and Sidekick are capitalized; apple is not."
            )
            ]
        ),
        RegexPresetFamily(
            title: "Hex colors",
            presets: [
            RegexPreset(
                title: "Hex colors",
                blurb: "Finds 6-digit colors like #ff8800",
                steps: [
                    RegexStep(part: .literal("#")),
                    RegexStep(part: .hexDigit, quantifier: .exactly(6))
                ],
                sampleText: "Use #ff8800 for the banner and #00c2ff for text."
            ),
            RegexPreset(
                title: "Hex colors (short form)",
                blurb: "Finds 3-digit colors like #fff and #abc",
                steps: [
                    RegexStep(part: .literal("#")),
                    RegexStep(part: .hexDigit, quantifier: .exactly(3))
                ],
                sampleText: "Use #fff for text and #abc for the border."
            )
            ]
        ),
        RegexPresetFamily(
            title: "File paths",
            presets: [
            RegexPreset(
                title: "File paths",
                blurb: "Finds paths like /Users/jamz/notes.txt",
                steps: [
                    RegexStep(part: .literal("/")),
                    RegexStep(part: .notOneOf([" "]), quantifier: .oneOrMore),
                    RegexStep(part: .literal(".")),
                    RegexStep(part: .letter, quantifier: .oneOrMore)
                ],
                sampleText: "Open /Users/jamz/notes.txt and /tmp/report.pdf."
            ),
            RegexPreset(
                title: "File paths (no extension)",
                blurb: "Finds paths like /Users/jamz/notes",
                steps: [
                    RegexStep(part: .literal("/")),
                    RegexStep(part: .notOneOf([" ", "."]), quantifier: .oneOrMore)
                ],
                sampleText: "Open /Users/jamz/notes and /tmp/report."
            )
            ]
        ),
        RegexPresetFamily(
            title: "UUIDs",
            presets: [
            RegexPreset(
                title: "UUIDs",
                blurb: "Finds identifiers like 550e8400-e29b-41d4-a716-446655440000",
                steps: [
                    RegexStep(part: .hexDigit, quantifier: .exactly(8)),
                    RegexStep(part: .literal("-")),
                    RegexStep(part: .hexDigit, quantifier: .exactly(4)),
                    RegexStep(part: .literal("-")),
                    RegexStep(part: .hexDigit, quantifier: .exactly(4)),
                    RegexStep(part: .literal("-")),
                    RegexStep(part: .hexDigit, quantifier: .exactly(4)),
                    RegexStep(part: .literal("-")),
                    RegexStep(part: .hexDigit, quantifier: .exactly(12))
                ],
                sampleText: "ID 550e8400-e29b-41d4-a716-446655440000 is the session."
            ),
            RegexPreset(
                title: "UUIDs (no dashes)",
                blurb: "Finds 32 hex digits like 550e8400e29b41d4a716446655440000",
                steps: [
                    RegexStep(part: .hexDigit, quantifier: .exactly(32))
                ],
                sampleText: "ID 550e8400e29b41d4a716446655440000 is the session."
            )
            ]
        )
    ]

    /// Every preset across all families, in display order.
    static var all: [RegexPreset] {
        families.flatMap(\.presets)
    }
}
