import Foundation

enum AppLauncherPanelRow {
    enum Identifier: Equatable {
        case calculator(String)
        case calculatorHistory(UUID)
        case application(String)
    }

    case calculator(AppLauncherCalculatorResult, isAlternative: Bool)
    case application(AppLauncherApplication)

    var identifier: Identifier {
        switch self {
        case .calculator(let result, _):
            return .calculator(result.selectionIdentifier)
        case .application(let application):
            return .application(application.id)
        }
    }

    func selectionIdentifier(isHistoryEntry: Bool) -> Identifier {
        guard isHistoryEntry, case .calculator(let result, _) = self else { return identifier }
        return .calculatorHistory(result.id)
    }
}
