import Foundation
import Testing
@testable import SchleuseCore

private func goodIPReport(context: ExternalIPContext, checkedAt: Date = Date()) -> ExternalIPReport {
    ExternalIPReport.evaluate([IPObservation(source: "a", family: 4, address: "203.0.113.1"),
        IPObservation(source: "b", family: 4, address: "203.0.113.1")], rules: "203.0.113.1", context: context, checkedAt: checkedAt)
}

@Test func ipGateIsClosedUntilFreshConsensusAndIndependentOfVPNFlag() {
    let settings = IPGuardSettings(enabled: true, allowedIPs: "203.0.113.1", intervalSeconds: 30)
    let context = ExternalIPContext(interface: "en0", isVPN: false)
    #expect(IPGuardPolicy.mustBlock(IPGuardPolicy.status(settings: settings, report: nil, context: context)))
    let report = goodIPReport(context: context)
    #expect(IPGuardPolicy.status(settings: settings, report: report, context: context) == .matched)
    #expect(!IPGuardPolicy.mustBlock(.matched))
    let changed = ExternalIPContext(interface: "en0", isVPN: false, signature: "different-network")
    #expect(IPGuardPolicy.status(settings: settings, report: report, context: changed) == .changed)
    #expect(IPGuardPolicy.mustBlock(.changed))
    #expect(IPGuardPolicy.status(settings: settings, report: report, context: context, now: report.checkedAt.addingTimeInterval(46)) == .expired)
}

@Test func ipGateStaysClosedWhenServicesFailDisagreeOrReturnWrongIP() {
    let settings = IPGuardSettings(enabled: true, allowedIPs: "203.0.113.1")
    let context = ExternalIPContext(interface: "utun4", isVPN: true)
    for verdict in [ExternalIPReport.Verdict.mismatch, .disagreement, .unavailable, .invalidRules, .changed] {
        let report = ExternalIPReport(verdict: verdict, observations: [], context: context, checkedAt: Date())
        #expect(IPGuardPolicy.mustBlock(IPGuardPolicy.status(settings: settings, report: report, context: context)))
    }
    #expect(IPGuardPolicy.status(settings: .init(), report: nil, context: nil) == .off)
    #expect(!IPGuardPolicy.mustBlock(.off))
    #expect(!IPGuardSettings(enabled: true, allowedIPs: "").isValid)
    #expect(!IPGuardSettings(enabled: true, allowedIPs: "203.0.113.1", intervalSeconds: 1).isValid)
}

@Test func fullIPGateHasNoTunnelPassAndDiagnosticsAreRootOnly() {
    let rules = PFController.shared.generateRules(targetIPs: ["160.79.104.0/23", "2607:6bc0::/48"],
        vpnEndpoints: ["198.51.100.1"], blockAllTargets: true, ipCheckSourceIPs: ["203.0.113.1"])
    #expect(!rules.contains("pass out quick on"))
    #expect(rules.contains("block return out quick to <schleuse_targets>"))
    #expect(rules.contains("pass out quick proto tcp to <schleuse_ip_sources> port 443 user root no state"))
    #expect(!rules.contains("pass out quick to <schleuse_ip_sources>"))
    #expect(!rules.contains("keep state"))
}

@Test func stateCleanupSpellsExactHolesAroundVPNEndpoints() {
    let networks = IPNetwork("203.0.113.0/30")!.excluding(addresses: ["203.0.113.1"])
    #expect(networks == ["203.0.113.0/32", "203.0.113.2/31"])
    #expect(!networks.compactMap(IPNetwork.init).contains { $0.contains("203.0.113.1") })
    for address in ["203.0.113.0", "203.0.113.2", "203.0.113.3"] {
        #expect(networks.compactMap(IPNetwork.init).contains { $0.contains(address) })
    }
    let v6 = IPNetwork("2001:db8::/126")!.excluding(addresses: ["2001:db8::1"])
    #expect(!v6.compactMap(IPNetwork.init).contains { $0.contains("2001:db8::1") })
    #expect(v6.compactMap(IPNetwork.init).contains { $0.contains("2001:db8::2") })
}

@Test func ipGuardProtocolPersistsSettingsAndOlderStatesRemainReadable() throws {
    let settings = IPGuardSettings(enabled: true, allowedIPs: "203.0.113.0/24")
    let command = IPCCommand.configureIPGuard(settings: settings)
    #expect(!command.isReadOnly)
    #expect(!IPCCommand.checkExternalIP.isReadOnly)
    if case .configureIPGuard(let decoded) = try JSONDecoder().decode(IPCCommand.self, from: JSONEncoder().encode(command)) {
        #expect(decoded == settings)
    } else { Issue.record("Wrong command") }
    var state = SchleuseState()
    state.ipGuard = IPGuardState(settings: settings, status: .mismatch, trafficBlocked: true)
    let decoded = try JSONDecoder().decode(SchleuseState.self, from: JSONEncoder().encode(state))
    #expect(decoded.ipGuard?.trafficBlocked == true)
    #expect(decoded.ipGuard?.settings == settings)
    #expect(try JSONDecoder().decode(SchleuseState.self, from: Data("{}".utf8)).ipGuard == nil)
}

@Test func unverifiedIPv6CannotBypassAMatchedIPv4Pin() {
    let rules = PFController.shared.generateRules(targetIPs: ["160.79.104.0/23", "2607:6bc0::/48"], blockIPv6Targets: true)
    let lines = rules.components(separatedBy: .newlines)
    let v6 = lines.firstIndex { $0 == "block return out quick inet6 to <schleuse_targets>" }
    let tunnel = lines.firstIndex { $0.hasPrefix("pass out quick on") }
    #expect(v6 != nil && tunnel != nil)
    #expect(v6! < tunnel!)
}

@Test func browserSiteProfileAddsOnlySelectedServicesAndNeverRemovesNativeRules() {
    let browsers = BrowserProtectionSettings(enabled: true, services: ["Gemini"])
    #expect(browsers.isValid)
    #expect(browsers.effectiveServices(native: ["Claude"]) == ["Claude", "Gemini"])
    #expect(BrowserProtectionSettings(enabled: false, services: ["Gemini"]).effectiveServices(native: ["Claude"]) == ["Claude"])
    #expect(!BrowserProtectionSettings(enabled: true, services: []).isValid)
    #expect(!BrowserProtectionSettings(enabled: true, services: ["unknown"]).isValid)
    #expect(!IPCCommand.configureBrowserProtection(settings: browsers).isReadOnly)
}

@Test func browserTrackingDoesNotFreezeOrQuitUnrelatedTabs() {
    let tree: [Int32: (ppid: Int32, comm: String, stat: String)] = [
        1: (0, "/sbin/launchd", "Ss"),
        100: (1, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "S"),
        101: (100, "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", "S"),
        200: (1, "/Applications/Claude.app/Contents/MacOS/Claude", "S")
    ]
    let forFreeze = ProcessManager.collectProtectedProcesses(from: tree, categories: ["Claude"], currentPID: 999)
    #expect(Set(forFreeze.map(\.pid)) == [200])
    let forExit = ProcessManager.collectProtectedProcesses(from: tree, categories: ["Claude"], includeBrowsers: true, currentPID: 999)
    #expect(Set(forExit.map(\.pid)) == [100, 101, 200])
    #expect(forExit.first { $0.pid == 100 }?.category == "Browsers")
    #expect(!ProcessManager.isBrowserPath("/Applications/Antigravity.app/Contents/MacOS/Electron"))
}

@Test func strictGateRequiresKernelEvidenceAndNeverAcceptsAConnection() {
    #expect(FirewallEvidence.strictGateProved(before: 0, after: 3, connected: false))
    #expect(!FirewallEvidence.strictGateProved(before: 0, after: 0, connected: false))
    #expect(!FirewallEvidence.strictGateProved(before: nil, after: 3, connected: false))
    #expect(!FirewallEvidence.strictGateProved(before: 0, after: 3, connected: true))
}
