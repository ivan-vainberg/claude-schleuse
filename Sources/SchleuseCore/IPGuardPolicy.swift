import Foundation

public struct IPGuardSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var allowedIPs: String
    public var intervalSeconds: Int
    public init(enabled: Bool = false, allowedIPs: String = "", intervalSeconds: Int = 30) {
        self.enabled = enabled; self.allowedIPs = allowedIPs; self.intervalSeconds = intervalSeconds
    }
    public var isValid: Bool {
        [15, 30, 60, 120].contains(intervalSeconds) && ((!enabled && allowedIPs.isEmpty) || IPNetwork.parseList(allowedIPs) != nil)
    }
}

public enum IPGuardStatus: String, Codable, Sendable {
    case off, pending, matched, mismatch, disagreement, unavailable, changed, expired, invalidRules
}

public struct IPGuardState: Codable, Sendable {
    public var settings: IPGuardSettings
    public var status: IPGuardStatus
    public var report: ExternalIPReport?
    public var checking: Bool
    /// True only after the full block has been installed in the PF anchor.
    public var trafficBlocked: Bool
    public var ipv6Blocked: Bool = false
    public var eventSequence: Int
    public init(settings: IPGuardSettings = .init(), status: IPGuardStatus = .off,
                report: ExternalIPReport? = nil, checking: Bool = false, trafficBlocked: Bool = false, eventSequence: Int = 0) {
        self.settings = settings; self.status = status; self.report = report; self.checking = checking
        self.trafficBlocked = trafficBlocked; self.eventSequence = eventSequence
    }
}

public enum IPGuardPolicy {
    public static func status(settings: IPGuardSettings, report: ExternalIPReport?, context: ExternalIPContext?, now: Date = Date()) -> IPGuardStatus {
        guard settings.enabled else { return .off }
        guard settings.isValid else { return .invalidRules }
        guard let report else { return .pending }
        guard let context, report.context == context else { return .changed }
        guard now.timeIntervalSince(report.checkedAt) >= 0,
              now.timeIntervalSince(report.checkedAt) <= Double(settings.intervalSeconds + 15) else { return .expired }
        switch report.verdict {
        case .matched: return .matched
        case .mismatch: return .mismatch
        case .disagreement: return .disagreement
        case .invalidRules: return .invalidRules
        case .changed: return .changed
        case .unavailable, .noVPN: return .unavailable
        }
    }
    public static func mustBlock(_ status: IPGuardStatus) -> Bool { status != .off && status != .matched }
}
