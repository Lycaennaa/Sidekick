import Foundation

nonisolated enum FinderOpenTrashAlertMatcher {
    static func matches(dialogText: String, applicationNames: [String]) -> Bool {
        let normalizedText = normalize(dialogText)
        guard normalizedText.contains("trash"),
              normalizedText.contains("open") || normalizedText.contains("in use") else {
            return false
        }

        return applicationNames.contains { name in
            let normalizedName = normalize(name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedName.isEmpty,
                  let range = normalizedText.range(of: normalizedName) else {
                return false
            }

            let before = range.lowerBound == normalizedText.startIndex
                ? nil
                : normalizedText[normalizedText.index(before: range.lowerBound)]
            let after = range.upperBound == normalizedText.endIndex
                ? nil
                : normalizedText[range.upperBound]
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