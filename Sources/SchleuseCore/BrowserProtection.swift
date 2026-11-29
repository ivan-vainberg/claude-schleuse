import Foundation

/// An additive site profile. Address rules apply across processes; browsers themselves
/// are never frozen or quit, because unrelated tabs are outside this protection scope.
public struct BrowserProtectionSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var services: [String]
    public init(enabled: Bool = false, services: [String] = ["Claude"]) { self.enabled = enabled; self.services = services }
    public var isValid: Bool {
        (!enabled || !services.isEmpty) && Set(services).isSubset(of: Set(TargetDomains.allServiceKeys))
    }
    public func effectiveServices(native: [String]) -> Set<String> {
        Set(native).union(enabled ? services : [])
    }
}
