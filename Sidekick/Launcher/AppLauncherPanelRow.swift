import Foundation

enum AppLauncherCommand: Equatable {
    case clipboardHistory

    var title: String {
        switch self {
        case .clipboardHistory: "Clipboard History"
        }
    }

    var detail: String {
        switch self {
        case .clipboardHistory: "Search clipboard history"
        }
    }

    var symbolName: String {
        switch self {
        case .clipboardHistory: "doc.on.clipboard"
        }
    }

    var searchableText: String {
        "\(title) \(detail)"
    }
}

enum AppLauncherPanelRow {
    enum Identifier: Equatable {
        case calculator(String)
        case calculatorHistory(UUID)
        case application(String)
        case command(AppLauncherCommand)
        case androidEmulator(String)
    }

    case calculator(AppLauncherCalculatorResult, isAlternative: Bool)
    case application(AppLauncherApplication)
    case command(AppLauncherCommand)

    static func searchResults(
        query: String,
        applications: [AppLauncherApplication],
        hiddenApplicationPaths: Set<String>,
        showsHiddenApplications: Bool,
        includesClipboardHistoryCommand: Bool
    ) -> [Self] {
        let calculatorRows = AppLauncherCalculatorQueryParser.results(for: query)
            .enumerated()
            .map { offset, result in Self.calculator(result, isAlternative: offset > 0) }
        let searchableApplications = showsHiddenApplications
            ? applications
            : applications.filter { !hiddenApplicationPaths.contains($0.id) }
        let applicationRows = AppLauncherSearch.results(for: query, in: searchableApplications)
            .map(Self.application)
        let commandRows: [Self] =
            includesClipboardHistoryCommand
                && (query.isEmpty || AppLauncherSearch.matches(
                    query,
                    against: AppLauncherCommand.clipboardHistory.searchableText
                ))
            ? [.command(.clipboardHistory)]
            : []
        return calculatorRows + applicationRows + commandRows
    }
    case androidEmulator(AppLauncherAndroidEmulator)

    var identifier: Identifier {
        switch self {
        case .calculator(let result, _):
            return .calculator(result.selectionIdentifier)
        case .application(let application):
            return .application(application.id)
        case .command(let command):
            return .command(command)
        case .androidEmulator(let emulator):
            return .androidEmulator(emulator.id)
        }
    }

    func selectionIdentifier(isHistoryEntry: Bool) -> Identifier {
        guard isHistoryEntry, case .calculator(let result, _) = self else { return identifier }
        return .calculatorHistory(result.id)
    }
}
