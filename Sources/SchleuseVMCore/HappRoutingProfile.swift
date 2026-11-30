import Foundation

/// Optional setup aid for Happ, using its documented routing-link format.
/// Contains routing and public DNS settings only, never VPN credentials.
public enum HappRoutingProfile {
    public static let name = "Claude Schleuse VPN"
    public static func data() throws -> Data {
        let profile: [String: Any] = [
            "Name": name, "GlobalProxy": "true", "FakeDNS": "false",
            "RemoteDNSType": "DoH", "RemoteDNSDomain": "https://cloudflare-dns.com/dns-query", "RemoteDNSIP": "1.1.1.1",
            "DomesticDNSType": "DoH", "DomesticDNSDomain": "https://cloudflare-dns.com/dns-query", "DomesticDNSIP": "1.1.1.1",
            "DnsHosts": ["cloudflare-dns.com": "1.1.1.1"],
            "Geoipurl": "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat",
            "Geositeurl": "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat",
            "DomainStrategy": "AsIs", "LastUpdated": "",
            "DirectSites": [String](), "DirectIp": [String](),
            "ProxySites": [String](), "ProxyIp": [String](),
            "BlockSites": [String](), "BlockIp": [String]()
        ]
        return try JSONSerialization.data(withJSONObject: profile, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
    public static func addURL() throws -> URL {
        // `add` preserves an already active profile. `onadd` would activate it.
        guard let url = URL(string: "happ://routing/add/" + (try data()).base64EncodedString()) else { throw VMStorageError.invalidNetwork }
        return url
    }
}
