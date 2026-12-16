import Foundation

nonisolated struct FinderOpenTrashAlertSelectionCache {
    private(set) var applicationURL: URL?

    mutating func update(
        with result: FinderCutPasteSelectionReader.Result,
        isSelectionChange: Bool
    ) {
        switch result {
        case let .selected(urls):
            guard urls.count == 1,
                  let url = urls.first,
                  url.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
                if isSelectionChange {
                    applicationURL = nil
                }
                return
            }
            applicationURL = url.standardizedFileURL
        case .selectionLimitExceeded:
            if isSelectionChange {
                applicationURL = nil
            }
        case .unavailable:
            break
        }
    }

    mutating func reset() {
        applicationURL = nil
    }
}
