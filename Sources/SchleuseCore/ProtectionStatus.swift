import Foundation

/// Persistent protection state, independent of the ten-second launch proof.
public enum ProtectionStatus: String, Sendable {
    case notInstalled, unavailable, off, paused, needsCheck, vpnMissing, active

    public static func resolve(installed: Bool, state: SchleuseState?) -> Self {
        guard installed else { return .notInstalled }
        guard let state else { return .unavailable }
        guard state.isGuardActive else { return .off }
        guard !state.isPaused else { return .paused }
        guard state.isFirewallLive, state.leakProbePassed == true, state.lastError == nil,
              (!state.enabledServices.isEmpty || (state.browserProtection?.enabled == true && state.browserProtection?.services.isEmpty == false)) else { return .needsCheck }
        guard state.isVPN, state.tunnelMode == .tun,
              NetworkGuard.isTunnelInterface(state.currentInterface), !state.isBreached else { return .vpnMissing }
        return .active
    }

    public var isEnabled: Bool { self == .active || self == .vpnMissing }

    public var title: String {
        switch self {
        case .active, .vpnMissing: return "Защита включена"
        case .off: return "Защита выключена"
        case .notInstalled: return "Нужна установка защиты"
        case .unavailable: return "Нет связи со службой"
        case .paused: return "Защита приостановлена"
        case .needsCheck: return "Защиту нужно проверить"
        }
    }

    public var detail: String {
        switch self {
        case .active: return "Прямые соединения к защищённым адресам Claude заблокированы. VPN подключён."
        case .vpnMissing: return "VPN отключён или не подтверждён. Прямой выход к Claude остаётся заблокирован. Подключите VPN."
        case .off: return "Прямые соединения к Claude сейчас не блокируются. Включите защиту перед работой."
        case .notInstalled: return "Установите системную службу. macOS запросит подтверждение администратора."
        case .unavailable: return "Состояние защиты неизвестно. Дождитесь ответа службы или повторите проверку."
        case .paused: return "Блокировка прямых соединений приостановлена. Возобновите защиту перед работой."
        case .needsCheck: return "Служба включена, но блокировка не подтверждена. Нажмите «Проверить защиту»."
        }
    }
}
