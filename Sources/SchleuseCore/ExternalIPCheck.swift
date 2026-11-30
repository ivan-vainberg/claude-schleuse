import Foundation
import Darwin

public struct IPNetwork: Sendable, Equatable {
    public let bytes: [UInt8]
    public let prefix: Int
    public var family: Int { bytes.count == 4 ? 4 : 6 }

    public init?(_ text: String) {
        let pieces = text.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count <= 2, let host = pieces.first, !host.isEmpty else { return nil }
        var v4 = in_addr(); var v6 = in6_addr()
        let value = String(host)
        guard value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 46 || $0 == 58 }) else { return nil }
        if inet_pton(AF_INET, value, &v4) == 1 {
            bytes = withUnsafeBytes(of: v4) { Array($0) }
        } else if inet_pton(AF_INET6, value, &v6) == 1 {
            bytes = withUnsafeBytes(of: v6) { Array($0) }
        } else { return nil }
        if pieces.count == 2 {
            guard !pieces[1].isEmpty, pieces[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let parsed = Int(pieces[1]), (0...bytes.count * 8).contains(parsed) else { return nil }
            prefix = parsed
        } else { prefix = bytes.count * 8 }
    }

    public func contains(_ address: String) -> Bool {
        guard !address.contains("/"), let other = IPNetwork(address), other.bytes.count == bytes.count else { return false }
        let whole = prefix / 8, remainder = prefix % 8
        guard bytes.prefix(whole) == other.bytes.prefix(whole) else { return false }
        return remainder == 0 || (bytes[whole] >> (8 - remainder)) == (other.bytes[whole] >> (8 - remainder))
    }

    public static func parseList(_ text: String) -> [IPNetwork]? {
        let items = text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }).map(String.init)
        guard !items.isEmpty, items.count <= 64 else { return nil }
        let parsed = items.compactMap(IPNetwork.init)
        return parsed.count == items.count ? parsed : nil
    }

    public static func canonicalAddress(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 64, !text.contains("/"), let ip = IPNetwork(text) else { return nil }
        var bytes = ip.bytes
        var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard bytes.withUnsafeMutableBytes({ inet_ntop(ip.family == 4 ? AF_INET : AF_INET6, $0.baseAddress!, &output, socklen_t(output.count)) }) != nil else { return nil }
        return String(decoding: output.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

public struct ExternalIPContext: Codable, Sendable, Equatable {
    public let interface: String
    public let isVPN: Bool
    public let checkIPv6: Bool
    public let signature: String
    public init(interface: String, isVPN: Bool, checkIPv6: Bool = false, signature: String = "") {
        self.interface = interface; self.isVPN = isVPN; self.checkIPv6 = checkIPv6
        self.signature = signature.isEmpty ? interface : signature
    }

    public static func current() -> Self {
        let route = NetworkGuard.shared.checkRoute()
        var addresses: [String] = []; var ipv6 = false
        var head: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&head) == 0 {
            defer { freeifaddrs(head) }
            var ptr = head
            while let item = ptr {
                defer { ptr = item.pointee.ifa_next }
                guard let address = item.pointee.ifa_addr,
                      [Int32(AF_INET), Int32(AF_INET6)].contains(Int32(address.pointee.sa_family)),
                      item.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
                let name = String(cString: item.pointee.ifa_name)
                guard name == route.interface || name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                addresses.append(name + ":" + ip)
                if name == route.interface, address.pointee.sa_family == AF_INET6,
                   let first = IPNetwork(ip)?.bytes.first, first & 0xe0 == 0x20 || first & 0xfe == 0xfc { ipv6 = true }
            }
        }
        return Self(interface: route.interface, isVPN: route.isVPN && route.tunnelMode == .tun,
                    checkIPv6: ipv6, signature: ([route.interface, route.gateway ?? ""] + addresses.sorted()).joined(separator: "|"))
    }
}

public struct IPObservation: Codable, Sendable, Equatable {
    public let source: String
    public let family: Int
    public let address: String?
    public init(source: String, family: Int, address: String?) {
        self.source = source; self.family = family
        self.address = address.flatMap(IPNetwork.canonicalAddress).flatMap { IPNetwork($0)?.family == family ? $0 : nil }
    }
}

public struct ExternalIPReport: Codable, Sendable {
    public enum Verdict: String, Codable, Sendable { case matched, mismatch, disagreement, unavailable, invalidRules, noVPN, changed }
    public let verdict: Verdict
    public let observations: [IPObservation]
    public let context: ExternalIPContext
    public let checkedAt: Date
    public init(verdict: Verdict, observations: [IPObservation], context: ExternalIPContext, checkedAt: Date) {
        self.verdict = verdict; self.observations = observations; self.context = context; self.checkedAt = checkedAt
    }
    public var addresses: [String] { Array(Set(observations.compactMap(\.address))).sorted() }
    public func isFresh(context: ExternalIPContext, now: Date = Date()) -> Bool {
        verdict == .matched && self.context == context && (0...60).contains(now.timeIntervalSince(checkedAt))
    }
    public static func evaluate(_ observations: [IPObservation], rules: String, context: ExternalIPContext, checkedAt: Date = Date()) -> Self {
        func result(_ verdict: Verdict) -> Self { Self(verdict: verdict, observations: observations, context: context, checkedAt: checkedAt) }
        guard let networks = IPNetwork.parseList(rules) else { return result(.invalidRules) }
        for family in context.checkIPv6 ? [4, 6] : [4] {
            let good = observations.filter { $0.family == family && $0.address != nil }
            let ips = Set(good.compactMap(\.address))
            if ips.count > 1 { return result(.disagreement) }
            guard Set(good.map(\.source)).count >= 2, let ip = ips.first else { return result(.unavailable) }
            guard networks.contains(where: { $0.contains(ip) }) else { return result(.mismatch) }
        }
        return result(.matched)
    }
}

/// Uses Apple's bundled curl. No packages, keys, proxy settings, cookies or firewall changes.
public actor ExternalIPChecker {
    public typealias Fetch = @Sendable (String, Int, String) async -> String?
    private let fetch: Fetch
    private var lastIfconfigRequest: Date?
    private var running = false
    public init(fetch: @escaping Fetch = ExternalIPChecker.systemFetch) { self.fetch = fetch }

    public static let providers = ["ident.me", "checkip.amazonaws.com", "api.ipify.org", "icanhazip.com", "ifconfig.co"]
    private func url(source: Int, family: Int) -> String {
        switch source {
        case 0: return family == 4 ? "https://4.ident.me/" : "https://6.ident.me/"
        case 1: return "https://checkip.amazonaws.com/"
        case 2: return family == 4 ? "https://api.ipify.org/" : "https://api6.ipify.org/"
        case 3: return "https://icanhazip.com/"
        default: return "https://ifconfig.co/ip"
        }
    }

    public func check(rules: String, context: ExternalIPContext) async -> ExternalIPReport {
        guard !running else { return .evaluate([], rules: rules, context: context) }
        running = true; defer { running = false }
        guard IPNetwork.parseList(rules) != nil else { return .evaluate([], rules: rules, context: context) }
        var observations: [IPObservation] = []
        for family in context.checkIPv6 ? [4, 6] : [4] {
            let primaries = family == 4 ? [0, 1] : [0, 2]
            func request(_ indexes: [Int]) async -> [IPObservation] {
                await withTaskGroup(of: IPObservation.self) { group in
                    for index in indexes {
                        let url = self.url(source: index, family: family), source = Self.providers[index], fetch = self.fetch
                        group.addTask {
                            let value = await fetch(url, family, context.interface)
                            let normalized = value.flatMap(IPNetwork.canonicalAddress)
                            let address = normalized.flatMap { IPNetwork($0)?.family == family ? $0 : nil }
                            return IPObservation(source: source, family: family, address: address)
                        }
                    }
                    var result: [IPObservation] = []; for await item in group { result.append(item) }; return result
                }
            }
            var familyResults = await request(primaries)
            // Every valid observation must agree; extra votes never hide a disagreement.
            if Set(familyResults.compactMap(\.address)).count <= 1 && familyResults.compactMap(\.address).count < 2 {
                var backups = [0, 1, 2, 3].filter { !primaries.contains($0) && (family == 4 || $0 != 1) }
                if lastIfconfigRequest.map({ Date().timeIntervalSince($0) >= 60 }) ?? true {
                    lastIfconfigRequest = Date(); backups.append(4)
                }
                familyResults += await request(backups)
            }
            observations += familyResults
        }
        return .evaluate(observations, rules: rules, context: context)
    }

    public static func systemFetch(_ url: String, _ family: Int, _ interface: String) async -> String? {
        guard interface != "unknown", !interface.isEmpty else { return nil }
        return await Task.detached {
            let args = ["--disable", family == 4 ? "-4" : "-6", "--silent", "--fail", "--noproxy", "*",
                        "--proto", "=https", "--connect-timeout", "3", "--max-time", "5", "--max-filesize", "128",
                        "--interface", interface, "--user-agent", "ClaudeSchleuse/1.5", url]
            guard let response = Shell.run("/usr/bin/curl", args), response.status == 0 else { return nil }
            return response.out
        }.value
    }
}

extension IPNetwork {
    /// Split a CIDR around exact transport endpoints so state cleanup never kills the VPN itself.
    public func excluding(addresses: Set<String>) -> [String] {
        let excluded = addresses.compactMap { text -> [UInt8]? in
            guard contains(text), let ip = IPNetwork(text) else { return nil }; return ip.bytes
        }
        var base = bytes
        if prefix < bytes.count * 8 {
            for bit in prefix..<bytes.count * 8 { base[bit / 8] &= ~(UInt8(1) << (7 - bit % 8)) }
        }
        func render(_ bytes: [UInt8], _ bits: Int) -> String {
            let address: String
            if bytes.count == 4 { address = bytes.map(String.init).joined(separator: ".") }
            else { address = stride(from: 0, to: 16, by: 2).map { String(UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]), radix: 16) }.joined(separator: ":") }
            return address + "/\(bits)"
        }
        func split(_ base: [UInt8], _ bits: Int, _ excluded: [[UInt8]]) -> [String] {
            guard !excluded.isEmpty else { return [render(base, bits)] }
            guard bits < base.count * 8 else { return [] }
            let index = bits / 8, mask = UInt8(1) << (7 - bits % 8)
            var right = base; right[index] |= mask
            return split(base, bits + 1, excluded.filter { $0[index] & mask == 0 })
                + split(right, bits + 1, excluded.filter { $0[index] & mask != 0 })
        }
        return split(base, prefix, excluded)
    }
}
