import Foundation

public enum RoutingPreferences {
    public static func normalize(_ entries: [String]) -> [String]? {
        guard entries.count <= 100 else { return nil }
        var hosts = Set<String>()
        for entry in entries {
            let host = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !host.isEmpty, !TargetDomains.isNumericIP(host),
                  !host.contains(":"), !host.contains("/"), !host.contains("@"),
                  TargetDomains.isAcceptableHost(host) else { return nil }
            hosts.insert(host)
        }
        return hosts.sorted()
    }

    public static func matches(_ host: String, domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    public static func isRequiredClaudeDomain(_ domain: String) -> Bool {
        ["claude.ai", "claude.com", "anthropic.com"].contains {
            matches(domain, domain: $0) || matches($0, domain: domain)
        }
    }

    public static func conflict(direct: [String], vpn: [String]) -> String? {
        if let host = direct.first(where: isRequiredClaudeDomain) {
            return "\(host) нужен для защиты Claude. Его нельзя исключить из VPN."
        }
        if let host = direct.first(where: { d in vpn.contains { matches(d, domain: $0) || matches($0, domain: d) } }) {
            return "\(host) указан в обоих списках. Оставьте его в одном."
        }
        return nil
    }
}
