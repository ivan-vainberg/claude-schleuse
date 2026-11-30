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

    public func decision(state: SchleuseState?, externalQuitRequest: Bool = false) -> Decision {
        // An AppleEvent must not turn the signed GUI into a firewall-disable
        // deputy. Interactive Cmd+Q/menu actions still follow the exit setting.
        guard !externalQuitRequest else { return .keep }
        guard self == .disableWhenIdle else { return .keep }
        guard let state else { return .unavailable }
        guard state.isGuardActive else { return .keep }
        return state.protectedProcesses.isEmpty ? .disableIfIdle : .askToCloseApps
    }
}
