import Foundation

/// UI state is never evidence by itself. Launching requires fresh daemon evidence.
public enum LaunchReadiness {
    /// The UI may offer launch when these prerequisites hold. The launch action still runs a new probe.
    public static func preflightRefusal(state: SchleuseState?, installed: Bool, service: String = "Claude") -> String? {
        guard installed else { return "Сначала установите службу защиты." }
        guard let state else { return "Служба не ответила. Запуск заблокирован." }
        let selected = service == "Browsers" ? (state.browserProtection?.enabled == true && state.browserProtection?.services.isEmpty == false) : state.enabledServices.contains(service)
        guard selected else { return "Включите профиль защиты выбранного приложения." }
        guard state.isFirewallLive, state.leakProbePassed == true, state.lastError == nil else {
            return "Нет подтверждения блокировки прямых соединений."
        }
        if let ip = state.ipGuard, ip.settings.enabled {
            guard ip.status == .matched, !ip.trafficBlocked else { return "Трафик заблокирован до подтверждения внешнего IP." }
        }
        guard state.isVPN, state.tunnelMode == .tun, NetworkGuard.isTunnelInterface(state.currentInterface), !state.isBreached else {
            return "Нужен активный VPN в режиме TUN."
        }
        return nil
    }

    public static func refusal(state: SchleuseState?, installed: Bool, verifiedAt: Date?, now: Date = Date(), service: String = "Claude") -> String? {
        if let reason = preflightRefusal(state: state, installed: installed, service: service) { return reason }
        guard let verifiedAt, now.timeIntervalSince(verifiedAt) >= 0, now.timeIntervalSince(verifiedAt) <= 10 else {
            return "Проверка защиты устарела. Выполните её ещё раз."
        }
        return nil
    }
}

public enum FirewallEvidence {
    /// TUN can discard the generated TCP reset. A timeout alone proves nothing,
    /// but an increased counter on an isolated, single-target block proves filtering.
    public static func strictGateProved(before: UInt64?, after: UInt64?, connected: Bool) -> Bool {
        guard !connected, let before, let after else { return false }
        return after > before
    }

    /// Parse the kernel's verbose rule counters, not the application's expected rules.
    public static func blockPackets(in text: String) -> UInt64? {
        let lines = text.components(separatedBy: .newlines)
        var inBlock = false
        for line in lines {
            if line.contains("block") && line.contains("schleuse_targets") { inBlock = true; continue }
            guard inBlock else { continue }
            if line.hasPrefix("@") { return nil }
            if let range = line.range(of: #"Packets:\s*(\d+)"#, options: .regularExpression) {
                return UInt64(line[range].split(separator: ":").last!.trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    public static func proved(before: UInt64?, after: UInt64?, blocked: Int, leaking: Int, untested: Int) -> Bool {
        guard let before, let after else { return false }
        return after > before && blocked > 0 && leaking == 0 && untested == 0
    }
}
