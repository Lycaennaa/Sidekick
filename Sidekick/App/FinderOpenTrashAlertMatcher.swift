import Foundation

nonisolated struct FinderGatekeeperWarning: Sendable {
    let applicationName: String
    let dialogText: String
    let applicationURL: URL?
}

nonisolated enum FinderOpenTrashAlertMatcher {
    static func matches(dialogText: String, applicationNames: [String]) -> Bool {
        let normalizedText = normalize(dialogText)
        guard normalizedText.contains("trash"),
              normalizedText.contains("open") || normalizedText.contains("in use") else {
            return false
        }

        return containsApplicationName(in: normalizedText, names: applicationNames)
    }

    static func matchesGatekeeperWarning(
        dialogText: String,
        applicationNames: [String]
    ) -> Bool {
        guard hasGatekeeperWarningSignature(dialogText: dialogText) else {
            return false
        }
        return containsApplicationName(
            in: normalize(dialogText),
            names: applicationNames
        )
    }

    static func hasGatekeeperWarningSignature(dialogText: String) -> Bool {
        let normalizedText = normalize(dialogText)
        return normalizedText.contains("move to trash")
            && normalizedText.contains("not opened")
            && normalizedText.contains("done")
    }

    static func gatekeeperApplicationName(dialogText: String) -> String? {
        let pattern = #"[“\"]([^”\"\r\n]{1,255}\.app)[”\"][[:space:]]+Not Opened\b"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let searchRange = NSRange(dialogText.startIndex..<dialogText.endIndex, in: dialogText)
        guard let match = expression.firstMatch(in: dialogText, range: searchRange) else {
            return nil
        }
        for group in 1..<match.numberOfRanges {
            guard let range = Range(match.range(at: group), in: dialogText) else { continue }
            return String(dialogText[range])
        }
        return nil
    }
    private static func containsApplicationName(in text: String, names: [String]) -> Bool {
        names.contains { name in
            let normalizedName = normalize(name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedName.isEmpty,
                  let range = text.range(of: normalizedName) else {
                return false
            }

            let before = range.lowerBound == text.startIndex
                ? nil
                : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex
                ? nil
                : text[range.upperBound]
            return !isAlphanumeric(before) && !isAlphanumeric(after)
        }
    }

    static func isDialog(role: String?, subrole: String?) -> Bool {
        role == "AXSheet"
            || role == "AXDialog"
            || subrole == "AXDialog"
            || subrole == "AXSystemDialog"
    }

    private static func normalize(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    private static func isAlphanumeric(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber
    }
}