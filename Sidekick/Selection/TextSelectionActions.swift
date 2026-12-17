import AppKit

enum TextSelectionAction: String, CaseIterable, Hashable, Identifiable, Sendable {
    case copy
    case cut
    case search
    case openInFinder

    var id: Self { self }

    var title: String {
        switch self {
        case .copy: "Copy"
        case .cut: "Cut"
        case .search: "Search"
        case .openInFinder: "Open in Finder"
        }
    }

    var symbolName: String {
        switch self {
        case .copy: "doc.on.doc"
        case .cut: "scissors"
        case .search: "magnifyingglass"
        case .openInFinder: "folder"
        }
    }

    static let defaultOrder: [TextSelectionAction] = [.copy, .cut, .search, .openInFinder]

    static func visibleActions(
        order: [TextSelectionAction],
        enabled: Set<TextSelectionAction>,
        canCut: Bool,
        hasLocalFilePath: Bool = false
    ) -> [TextSelectionAction] {
        var seen = Set<TextSelectionAction>()
        return order.filter { action in
            guard seen.insert(action).inserted, enabled.contains(action) else { return false }
            return switch action {
            case .cut: canCut
            case .openInFinder: hasLocalFilePath
            default: true
            }
        }
    }
}

enum TextSelectionSearchEngine: String, CaseIterable, Identifiable, Sendable {
    case google
    case duckDuckGo
    case bing
    case brave

    var id: Self { self }

    var title: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .bing: "Bing"
        case .brave: "Brave Search"
        }
    }

    func url(for query: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        return components.url
    }

    private var host: String {
        switch self {
        case .google: "www.google.com"
        case .duckDuckGo: "duckduckgo.com"
        case .bing: "www.bing.com"
        case .brave: "search.brave.com"
        }
    }

    private var path: String {
        switch self {
        case .google: "/search"
        case .duckDuckGo: "/"
        case .bing: "/search"
        case .brave: "/search"
        }
    }
}

@MainActor
enum TextSelectionActionPerformer {
    static var defaultPasteboard: NSPasteboard { .general }
    static func copyToClipboard(_ text: String, pasteboard: NSPasteboard = defaultPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    static func cutSelection(
        _ text: String,
        pasteboard: NSPasteboard = .general,
        deleteSelection: @MainActor () async -> Bool
    ) async -> Bool {
        guard copyToClipboard(text, pasteboard: pasteboard) else { return false }
        return await deleteSelection()
    }

    static func openSearchInDefaultBrowser(
        for text: String,
        using engine: TextSelectionSearchEngine
    ) -> Bool {
        guard let url = engine.url(for: text) else { return false }
        return NSWorkspace.shared.open(url)
    }

    nonisolated static func localFileURL(for selection: String) -> URL? {
        localFileURL(for: selection, cancellationCheck: {})
    }

    nonisolated static func localFileURL(
        for selection: String,
        cancellationCheck: () throws -> Void
    ) rethrows -> URL? {
        let selectedPath = try unwrappedPath(from: selection, cancellationCheck: cancellationCheck)
        guard !selectedPath.isEmpty,
              !selectedPath.hasPrefix("//"),
              !selectedPath.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else {
            return nil
        }
        try cancellationCheck()

        let candidateURL: URL
        if selectedPath.prefix(5).lowercased() == "file:" {
            guard let url = URL(string: selectedPath), url.isFileURL else { return nil }
            candidateURL = url
        } else {
            guard selectedPath.hasPrefix("/") || selectedPath == "~" || selectedPath.hasPrefix("~/") else {
                return nil
            }
            let expandedPath = (selectedPath as NSString).expandingTildeInPath
            candidateURL = URL(fileURLWithPath: expandedPath)
        }

        try cancellationCheck()
        let standardizedURL = candidateURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardizedURL.path) else {
            return nil
        }
        return standardizedURL
    }

    nonisolated private static func unwrappedPath(
        from selection: String,
        cancellationCheck: () throws -> Void
    ) rethrows -> String {
        try cancellationCheck()
        var leadingIndex = selection.startIndex
        var scannedCharacters = 0
        while leadingIndex < selection.endIndex {
            if scannedCharacters & 0xff == 0 { try cancellationCheck() }
            guard selection[leadingIndex].isWhitespace else { break }
            selection.formIndex(after: &leadingIndex)
            scannedCharacters += 1
        }
        guard leadingIndex < selection.endIndex else { return "" }

        let wrappers: [(Character, Character)] = [
            ("\u{60}", "\u{60}"),
            ("'", "'"),
            ("\"", "\""),
            ("‘", "’"),
            ("“", "”")
        ]
        if let wrapper = wrappers.first(where: { $0.0 == selection[leadingIndex] }) {
            let bounds = try trimmedRange(
                in: selection,
                lowerBound: leadingIndex,
                upperBound: selection.endIndex,
                cancellationCheck: cancellationCheck
            )
            guard bounds.lowerBound < bounds.upperBound else { return "" }
            let closingIndex = selection.index(before: bounds.upperBound)
            guard selection[closingIndex] == wrapper.1 else { return "" }

            let contentStart = selection.index(after: bounds.lowerBound)
            let contentBounds = try trimmedRange(
                in: selection,
                lowerBound: contentStart,
                upperBound: closingIndex,
                cancellationCheck: cancellationCheck
            )
            guard contentBounds.lowerBound < contentBounds.upperBound,
                  isLocalPathCandidate(in: selection[contentBounds]) else {
                return ""
            }
            return try copyCharacters(from: selection, in: contentBounds, cancellationCheck: cancellationCheck)
        }

        let candidate = selection[leadingIndex..<selection.endIndex]
        guard isLocalPathCandidate(in: candidate) else { return "" }
        let bounds = try trimmedRange(
            in: selection,
            lowerBound: leadingIndex,
            upperBound: selection.endIndex,
            cancellationCheck: cancellationCheck
        )
        guard bounds.lowerBound < bounds.upperBound else { return "" }
        return try copyCharacters(from: selection, in: bounds, cancellationCheck: cancellationCheck)
    }

    nonisolated private static func isLocalPathCandidate(in text: Substring) -> Bool {
        guard let first = text.first else { return false }
        if first == "/" {
            return !text.hasPrefix("//")
        }
        return first == "~" || text.prefix(5).lowercased() == "file:"
    }

    nonisolated private static func trimmedRange(
        in text: String,
        lowerBound: String.Index,
        upperBound: String.Index,
        cancellationCheck: () throws -> Void
    ) rethrows -> Range<String.Index> {
        var lowerBound = lowerBound
        var upperBound = upperBound
        var scannedCharacters = 0
        while lowerBound < upperBound {
            if scannedCharacters & 0xff == 0 { try cancellationCheck() }
            guard text[lowerBound].isWhitespace else { break }
            text.formIndex(after: &lowerBound)
            scannedCharacters += 1
        }
        scannedCharacters = 0
        while lowerBound < upperBound {
            var previousIndex = upperBound
            text.formIndex(before: &previousIndex)
            guard text[previousIndex].isWhitespace else { break }
            if scannedCharacters & 0xff == 0 { try cancellationCheck() }
            upperBound = previousIndex
            scannedCharacters += 1
        }
        try cancellationCheck()
        return lowerBound..<upperBound
    }

    nonisolated private static func copyCharacters(
        from text: String,
        in range: Range<String.Index>,
        cancellationCheck: () throws -> Void
    ) rethrows -> String {
        var result = ""
        var copiedCharacters = 0
        for character in text[range] {
            if copiedCharacters & 0xff == 0 { try cancellationCheck() }
            result.append(character)
            copiedCharacters += 1
        }
        try cancellationCheck()
        return result
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
