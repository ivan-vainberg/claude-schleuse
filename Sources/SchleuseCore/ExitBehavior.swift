import Foundation

public enum ExitBehavior: String, CaseIterable, Sendable {
    case disableWhenIdle, keepProtection

    public var title: String {
        switch self {
        case .disableWhenIdle: return "Выключать защиту"
        case .keepProtection: return "Оставлять защиту включённой"
        }
    }

    public enum Decision: Equatable { case keep, disableIfIdle, askToCloseApps, unavailable }

    public func decision(state: SchleuseState?) -> Decision {
        guard self == .disableWhenIdle else { return .keep }
        guard let state else { return .unavailable }
        guard state.isGuardActive else { return .keep }
        return state.protectedProcesses.isEmpty ? .disableIfIdle : .askToCloseApps
    }
}
