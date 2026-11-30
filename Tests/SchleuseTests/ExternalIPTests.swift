import Foundation
import Testing
@testable import SchleuseCore

private let vpn = ExternalIPContext(interface: "utun4", isVPN: true)
private func observations(_ ips: [String?], family: Int = 4) -> [IPObservation] {
    ips.enumerated().map { IPObservation(source: "source\($0.offset)", family: family, address: $0.element) }
}

@Test func ipAllowlistParsesAndMatchesNetworkBoundaries() {
    #expect(IPNetwork("203.0.113.17/24")?.contains("203.0.113.255") == true)
    #expect(IPNetwork("203.0.113.17/24")?.contains("203.0.114.0") == false)
    #expect(IPNetwork("203.0.113.17")?.contains("203.0.113.18") == false)
    #expect(IPNetwork("0.0.0.0/0")?.contains("198.51.100.4") == true)
    #expect(IPNetwork("2001:db8:abcd::/48")?.contains("2001:db8:abcd:ffff::1") == true)
    #expect(IPNetwork("2001:db8:abcd::/48")?.contains("2001:db8:abce::1") == false)
    #expect(IPNetwork("2001:db8::/33")?.contains("2001:db8:8000::") == false)
    #expect(IPNetwork("::/0")?.contains("203.0.113.1") == false)
    for invalid in ["", "example.com", "1.2.3.4/33", "::/129", "1.2.3.4/-1", "1.2.3.4/", "1.2.3.4/1/2", "fe80::1%en0", "1.2.3.4;echo"] {
        #expect(IPNetwork(invalid) == nil)
    }
    #expect(IPNetwork.parseList("203.0.113.1, 2001:db8::/32\n198.51.100.0/24")?.count == 3)
    #expect(IPNetwork.parseList("203.0.113.1, garbage") == nil)
    #expect(IPNetwork.canonicalAddress(" 2001:0db8:0:0::1\n") == "2001:db8::1")
    #expect(IPNetwork.canonicalAddress("1.2.3.4/32") == nil)
}

@Test func consensusNeedsIndependentSourcesAndNeverOutvotesDisagreement() {
    #expect(ExternalIPReport.evaluate(observations(["203.0.113.1", "203.0.113.1"]), rules: "203.0.113.1", context: vpn).verdict == .matched)
    #expect(ExternalIPReport.evaluate(observations(["203.0.113.1", nil]), rules: "203.0.113.1", context: vpn).verdict == .unavailable)
    #expect(ExternalIPReport.evaluate(observations(["203.0.113.1", "203.0.113.1", "203.0.113.2"]), rules: "203.0.113.0/24", context: vpn).verdict == .disagreement)
    let duplicate = IPObservation(source: "same", family: 4, address: "203.0.113.1")
    #expect(ExternalIPReport.evaluate([duplicate, duplicate], rules: "203.0.113.1", context: vpn).verdict == .unavailable)
    #expect(ExternalIPReport.evaluate(observations(["198.51.100.1", "198.51.100.1"]), rules: "203.0.113.0/24", context: vpn).verdict == .mismatch)
    #expect(ExternalIPReport.evaluate([], rules: "", context: vpn).verdict == .invalidRules)
}

@Test func directAndIPv6ResultsCannotBecomeVPNProof() {
    let direct = ExternalIPContext(interface: "en0", isVPN: false)
    #expect(ExternalIPReport.evaluate(observations(["203.0.113.1", "203.0.113.1"]), rules: "203.0.113.1", context: direct).verdict == .matched)
    let dual = ExternalIPContext(interface: "utun4", isVPN: true, checkIPv6: true)
    let v4 = observations(["203.0.113.1", "203.0.113.1"])
    #expect(ExternalIPReport.evaluate(v4, rules: "203.0.113.1", context: dual).verdict == .unavailable)
    let both = v4 + observations(["2001:db8::1", "2001:db8::1"], family: 6)
    #expect(ExternalIPReport.evaluate(both, rules: "203.0.113.1", context: dual).verdict == .mismatch)
    #expect(ExternalIPReport.evaluate(both, rules: "203.0.113.1 2001:db8::/32", context: dual).verdict == .matched)
}

@Test func proofExpiresAndCannotSurviveNetworkChanges() {
    let time = Date()
    let result = ExternalIPReport.evaluate(observations(["203.0.113.1", "203.0.113.1"]), rules: "203.0.113.1", context: vpn, checkedAt: time)
    #expect(result.isFresh(context: vpn, now: time.addingTimeInterval(59)))
    #expect(!result.isFresh(context: vpn, now: time.addingTimeInterval(61)))
    #expect(!result.isFresh(context: vpn, now: time.addingTimeInterval(-1)))
    #expect(!result.isFresh(context: ExternalIPContext(interface: "utun5", isVPN: true), now: time))
    #expect(!result.isFresh(context: ExternalIPContext(interface: "utun4", isVPN: true, signature: "new network"), now: time))
}

private actor FakeIPTransport {
    var calls: [String] = []
    func fetch(_ url: String, _ family: Int, _ interface: String) -> String? {
        calls.append(url)
        if url.contains("ident.me") || url.contains("amazonaws.com") { return nil }
        return "203.0.113.1\n"
    }
}

@Test func unavailablePrimariesUseBackupsAndRateLimitLastProvider() async {
    let fake = FakeIPTransport()
    let checker = ExternalIPChecker { await fake.fetch($0, $1, $2) }
    let first = await checker.check(rules: "203.0.113.1", context: vpn)
    #expect(first.verdict == .matched)
    #expect(first.observations.count == 5)
    let second = await checker.check(rules: "203.0.113.1", context: vpn)
    #expect(second.verdict == .matched)
    #expect(second.observations.count == 4)
    #expect(await fake.calls.filter { $0.contains("ifconfig.co") }.count == 1)
}

@Test func healthyPrimariesDoNotSpendBackupRequests() async {
    let checker = ExternalIPChecker { _, _, _ in "203.0.113.1" }
    let report = await checker.check(rules: "203.0.113.0/24", context: vpn)
    #expect(report.verdict == .matched)
    #expect(report.observations.count == 2)
}

@Test func applicationProfilesSelectIndependentLaunchAndAntigravityProcesses() {
    #expect(ProcessManager.category(forExecutablePath: "/Applications/Antigravity.app/Contents/MacOS/Electron") == "Antigravity")
    #expect(ProcessManager.category(forExecutablePath: "/usr/local/bin/gemini") == "Gemini")
    #expect(TargetDomains.allServiceKeys.contains("Antigravity"))
    #expect(TargetDomains.hosts(for: ["Antigravity"]).contains("cloudcode-pa.googleapis.com"))
    #expect(TargetDomains.hosts(for: ["Antigravity"]).contains("businessaicode.googleapis.com"))
    #expect(!TargetDomains.hosts(for: ["Gemini"]).contains("antigravity.google"))
    var state = SchleuseState(isGuardActive: true, currentInterface: "utun4", isVPN: true, tunnelMode: .tun,
        pfRuleCount: 46, pfAttachMode: .wildcard, leakProbePassed: true, enabledServices: ["Antigravity"])
    #expect(LaunchReadiness.preflightRefusal(state: state, installed: true, service: "Antigravity") == nil)
    #expect(LaunchReadiness.preflightRefusal(state: state, installed: true, service: "Claude") != nil)
    state.isVPN = false
    #expect(LaunchReadiness.preflightRefusal(state: state, installed: true, service: "Antigravity") != nil)
}
