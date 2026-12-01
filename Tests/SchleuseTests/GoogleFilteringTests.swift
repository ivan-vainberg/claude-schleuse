import Foundation
import Testing
@testable import SchleuseCore

private let googleResolved = [
    "gemini.google.com": ["142.251.150.2", "2a00:1450:4001:800::200e"],
    "generativelanguage.googleapis.com": ["172.217.112.4"],
    "cloudcode-pa.googleapis.com": ["142.250.74.10"]
]

@Test func googleStrictModeRemainsTheDefault() throws {
    let keys: Set<String> = ["Gemini", "Antigravity"]
    #expect(TargetDomains.staticCIDRs(for: keys).contains("142.250.0.0/15"))
    #expect(TargetDomains.staticCIDRs(for: keys) == TargetDomains.staticCIDRs(for: keys, googleMode: .strict))
    let old = SchleuseState(isGuardActive: true)
    let decoded = try JSONDecoder().decode(SchleuseState.self, from: JSONEncoder().encode(old))
    #expect(decoded.googleFilteringMode == nil)
    #expect(!IPCCommand.configureGoogleFiltering(mode: .resolvedAddresses).isReadOnly)
}

@Test func resolvedGoogleLeavesSearchOutButKeepsKnownAIBlocked() {
    let keys: Set<String> = ["Gemini", "Antigravity", "Claude"]
    let ranges = TargetDomains.staticCIDRs(for: keys, googleMode: .resolvedAddresses)
    let targets = ranges.union(googleResolved.values.flatMap { $0 })
    #expect(ranges.contains("160.79.104.0/23"))
    #expect(ranges.isSuperset(of: TargetDomains.cloudflareCIDRs))
    #expect(!targets.contains { IPNetwork($0)?.contains("142.251.150.119") == true })
    #expect(targets.contains { IPNetwork($0)?.contains("142.251.150.2") == true })
    #expect(targets.contains { IPNetwork($0)?.contains("2a00:1450:4001:800::200e") == true })
    let rules = PFController().generateRules(targetIPs: targets)
    #expect(!rules.contains("142.250.0.0/15"))
    #expect(rules.contains("block return out quick to <schleuse_targets>"))
    #expect(!rules.contains("pass out quick to <schleuse_targets>"))
}

@Test func googleDNSFailuresRestoreStrictRangesWithoutPermanentBroadCache() {
    let keys: Set<String> = ["Gemini", "Antigravity"]
    #expect(GoogleFilteringPolicy.fallbackRanges(services: keys, mode: .resolvedAddresses, resolved: [:]).contains("142.250.0.0/15"))
    var partial = googleResolved; partial.removeValue(forKey: "gemini.google.com")
    #expect(!GoogleFilteringPolicy.fallbackRanges(services: keys, mode: .resolvedAddresses, resolved: partial).isEmpty)
    #expect(GoogleFilteringPolicy.fallbackRanges(services: keys, mode: .resolvedAddresses, resolved: googleResolved).isEmpty)
    #expect(GoogleFilteringPolicy.fallbackRanges(services: ["Claude"], mode: .resolvedAddresses, resolved: [:]).isEmpty)
    #expect(GoogleFilteringPolicy.fallbackRanges(services: keys, mode: .strict, resolved: [:]).isEmpty)
}

@Test func fakeOrPrivateGoogleDNSCannotDisableRangeFallback() {
    for address in ["198.18.0.5", "198.19.255.254", "10.0.0.1", "127.0.0.1", "::1", "::ffff:198.18.0.5", "fe80::1", "fc00::1", "invalid"] {
        var replies = googleResolved; replies["gemini.google.com"] = [address]
        #expect(!GoogleFilteringPolicy.fallbackRanges(services: ["Gemini"], mode: .resolvedAddresses, resolved: replies).isEmpty)
    }
}

@Test func exactGoogleModeKeepsDirectExceptionsAndOtherProfilesIndependent() {
    let keys: Set<String> = ["Claude", "Gemini"]
    let hosts = TargetDomains.routingHosts(services: keys, directDomains: ["polza.ai"], additionalVPNHosts: ["api.example.com"])
    #expect(!hosts.contains("polza.ai"))
    #expect(hosts.contains("gemini.google.com"))
    #expect(hosts.contains("api.example.com"))
    #expect(TargetDomains.staticCIDRs(for: ["Claude"]) == TargetDomains.staticCIDRs(for: ["Claude"], googleMode: .resolvedAddresses))
}
