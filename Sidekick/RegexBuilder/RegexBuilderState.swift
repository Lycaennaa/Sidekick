import Foundation

/// Pure state for the Regex Builder page: the steps, whether the user
/// hand-edited the pattern field, and case sensitivity. The view owns
/// only AppKit controls; every transition lives here so the hand-edit
/// takeover contract is unit-testable without a window.
struct RegexBuilderState: Equatable, Sendable {
    var steps: [RegexStep] = []
    var caseInsensitive = false
    /// True once the user types in the pattern field; the field then
    /// owns the pattern until a preset, example, or piece replaces it.
    var patternIsHandEdited = false

    /// The pattern to display: the built steps, or "" when hand-edited
    /// (the view keeps the user's text in the field).
    var displayPattern: String {
        patternIsHandEdited ? "" : RegexBuilder.pattern(for: steps)
    }

    /// Apply a preset: its steps take over, test text is the sample.
    mutating func applyPreset(_ preset: RegexPreset) {
        steps = preset.steps
        patternIsHandEdited = false
    }

    /// Build steps from a pasted example; the example becomes test text.
    mutating func matchExample(_ example: String) {
        steps = RegexBuilder.steps(fromExample: example)
        patternIsHandEdited = false
    }

    /// Append a piece, applying the repeat pop-up's choice when it
    /// can apply to the piece's part.
    mutating func addPiece(part: RegexPart, quantifier: RegexQuantifier?) {
        var step = RegexStep(part: part)
        if let quantifier, RegexQuantifier.canApply(quantifier, to: part) {
            step.quantifier = quantifier
        }
        steps.append(step)
        patternIsHandEdited = false
    }

    /// Set the repeat on the last step, when it can apply.
    mutating func setRepeat(_ quantifier: RegexQuantifier) {
        guard let last = steps.indices.last,
              RegexQuantifier.canApply(quantifier, to: steps[last].part)
        else { return }
        steps[last].quantifier = quantifier
        patternIsHandEdited = false
    }

    /// The user typed in the pattern field; the field owns the pattern.
    mutating func setHandEditedPattern() {
        patternIsHandEdited = true
    }

    mutating func setCaseInsensitive(_ enabled: Bool) {
        caseInsensitive = enabled
    }

    mutating func reset() {
        steps = []
        caseInsensitive = false
        patternIsHandEdited = false
    }
}
