import Foundation

/// PF cannot identify a hostname inside encrypted traffic. Resolved-address
/// mode deliberately trades broad-range coverage for fewer collateral blocks.
public enum GoogleFilteringMode: String, Codable, Sendable, CaseIterable {
    case strict, resolvedAddresses
    public var title: String {
        self == .strict ? "Строгий: диапазоны Google" : "По адресам ИИ (DNS)"
    }
}

public enum GoogleFilteringPolicy {
    public static let services: Set<String> = ["Gemini", "Antigravity"]
    public static func fallbackRanges(services selected: Set<String>, mode: GoogleFilteringMode,
                                      resolved: [String: [String]]) -> Set<String> {
        guard mode == .resolvedAddresses else { return [] }
        let required: [String: [String]] = [
            "Gemini": ["gemini.google.com", "generativelanguage.googleapis.com"],
            "Antigravity": ["cloudcode-pa.googleapis.com"]
        ]
        let missing = selected.intersection(services).filter { service in
            required[service, default: []].contains { host in
                // Fake-IP DNS answers and private addresses cannot establish
                // coverage for public Google endpoints after the VPN drops.
                !(resolved[host] ?? []).contains(where: isPublicAddress)
            }
        }
        return Set(TargetDomains.services.filter { missing.contains($0.key) }.flatMap(\.cidrs))
    }
    private static func isPublicAddress(_ address: String) -> Bool {
        guard TargetDomains.isNumericIP(address) else { return false }
        let reserved = ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
                        "172.16.0.0/12", "192.168.0.0/16", "198.18.0.0/15", "224.0.0.0/3",
                        "::/128", "::1/128", "::ffff:0:0/96", "fc00::/7", "fe80::/10", "ff00::/8"]
        return !reserved.contains { IPNetwork($0)?.contains(address) == true }
    }
}
