import Testing
import Foundation
import Darwin
@testable import SchleuseCore

private func healthy() -> SchleuseState {
    SchleuseState(isGuardActive: true, currentInterface: "utun7", isVPN: true, tunnelMode: .tun,
                  pfRuleCount: 3, pfAttachMode: .wildcard, leakProbePassed: true, enabledServices: ["Claude"])
}

@Test func noLaunchBeforeInstallationAndProof() {
    let now = Date()
    #expect(LaunchReadiness.refusal(state: nil, installed: false, verifiedAt: nil, now: now) != nil)
    #expect(LaunchReadiness.refusal(state: healthy(), installed: true, verifiedAt: nil, now: now) != nil)
    #expect(LaunchReadiness.refusal(state: healthy(), installed: true, verifiedAt: now, now: now) == nil)
    #expect(LaunchReadiness.refusal(state: healthy(), installed: true, verifiedAt: now.addingTimeInterval(-11), now: now) != nil)
    #expect(LaunchReadiness.refusal(state: healthy(), installed: true, verifiedAt: now.addingTimeInterval(1), now: now) != nil)
}

@Test func rejectIncompleteProtection() {
    let now = Date()
    var variants: [SchleuseState] = []
    var s = healthy(); s.leakProbePassed = nil; variants.append(s)
    s = healthy(); s.leakProbePassed = false; variants.append(s)
    s = healthy(); s.pfRuleCount = 0; variants.append(s)
    s = healthy(); s.pfAttachMode = .none; variants.append(s)
    s = healthy(); s.isPaused = true; variants.append(s)
    s = healthy(); s.isVPN = false; variants.append(s)
    s = healthy(); s.currentInterface = "en0"; variants.append(s)
    s = healthy(); s.tunnelMode = .systemProxy; variants.append(s)
    s = healthy(); s.isBreached = true; variants.append(s)
    s = healthy(); s.lastError = "probe failed"; variants.append(s)
    s = healthy(); s.enabledServices = ["ChatGPT"]; variants.append(s)
    for item in variants {
        #expect(LaunchReadiness.refusal(state: item, installed: true, verifiedAt: now, now: now) != nil)
    }
}

@Test func kernelCounterIsRequired() {
    let sample = "@2 block return out quick to <schleuse_targets>\n  [ Evaluations: 18 Packets: 7 Bytes: 420 States: 0 ]\n"
    #expect(FirewallEvidence.blockPackets(in: sample) == 7)
    #expect(FirewallEvidence.blockPackets(in: "@2 block return out quick\n") == nil)
    #expect(FirewallEvidence.proved(before: 7, after: 8, blocked: 1, leaking: 0, untested: 0))
    #expect(!FirewallEvidence.proved(before: nil, after: 8, blocked: 1, leaking: 0, untested: 0))
    #expect(!FirewallEvidence.proved(before: 7, after: 7, blocked: 1, leaking: 0, untested: 0))
    #expect(!FirewallEvidence.proved(before: 7, after: 8, blocked: 0, leaking: 0, untested: 0))
    #expect(!FirewallEvidence.proved(before: 7, after: 8, blocked: 1, leaking: 1, untested: 0))
    #expect(!FirewallEvidence.proved(before: 7, after: 8, blocked: 1, leaking: 0, untested: 1))
}

@Test func offlineIsNotFirewallProof() {
    #expect(NetworkGuard.classifyConnectionError(ENETUNREACH) == .unavailable)
    #expect(NetworkGuard.classifyConnectionError(EHOSTUNREACH) == .unavailable)
    #expect(NetworkGuard.classifyConnectionError(ETIMEDOUT) == .unavailable)
    #expect(NetworkGuard.classifyConnectionError(EPERM) == .blocked)
}

@Test func profileProtectsPolzaWithoutSelectingOtherApps() {
    #expect(TargetDomains.defaultEnabledServices == ["Claude"])
    let hosts = TargetDomains.hosts(for: ["Claude"])
    #expect(hosts.contains("polza.ai"))
    #expect(hosts.contains("downloads.claude.ai"))
    #expect(!hosts.contains("chatgpt.com"))
    #expect(SchleuseSocketConfig.guardMarkerPath.hasPrefix("/Library/Application Support/Claude Schleuse/"))
    #expect(SchleuseSocketConfig.standardSocketPath != "/var/run/rubilnik.sock")
}

@Test func polzaDirectDoesNotRemoveClaudeProtection() throws {
    let protectedHosts = Set(TargetDomains.hosts(for: ["Claude"]))
    let directHosts = Set(TargetDomains.hosts(for: ["Claude"], polzaDirect: true))
    #expect(protectedHosts.subtracting(directHosts) == ["polza.ai"])
    #expect(directHosts.contains("api.anthropic.com"))
    #expect(directHosts.contains("claude.ai"))
    #expect(directHosts.contains("downloads.claude.ai"))
    let oldState = try JSONDecoder().decode(SchleuseState.self, from: Data("{}".utf8))
    #expect(oldState.polzaDirect == nil)
    var state = healthy()
    state.polzaDirect = true
    let roundTrip = try JSONDecoder().decode(SchleuseState.self, from: JSONEncoder().encode(state))
    #expect(roundTrip.polzaDirect == true)
    let command = IPCCommand.configure(services: nil, autoFreeze: nil, customVPNEndpoint: nil, polzaDirect: true)
    let encoded = try JSONEncoder().encode(command)
    let decoded = try JSONDecoder().decode(IPCCommand.self, from: encoded)
    if case .configure(_, _, _, let direct) = decoded { #expect(direct == true) }
    else { Issue.record("Wrong command decoded") }
}

@Test func persistentStatusAndLaunchProofAreSeparate() {
    let s = healthy()
    #expect(ProtectionStatus.resolve(installed: true, state: s) == .active)
    #expect(LaunchReadiness.preflightRefusal(state: s, installed: true) == nil)
    #expect(LaunchReadiness.refusal(state: s, installed: true, verifiedAt: Date().addingTimeInterval(-60)) != nil)
    #expect(ProtectionStatus.resolve(installed: true, state: s).isEnabled)
}

@Test func disconnectedVPNKeepsBlockingButCannotLaunch() {
    var s = healthy()
    s.isVPN = false
    s.isBreached = true
    #expect(ProtectionStatus.resolve(installed: true, state: s) == .vpnMissing)
    #expect(ProtectionStatus.resolve(installed: true, state: s).isEnabled)
    #expect(LaunchReadiness.preflightRefusal(state: s, installed: true) != nil)
    s.pfRuleCount = 0
    #expect(ProtectionStatus.resolve(installed: true, state: s) == .needsCheck)
    #expect(!ProtectionStatus.resolve(installed: true, state: s).isEnabled)
}

@Test func unavailableAndDisabledNeverShowAsActive() {
    #expect(ProtectionStatus.resolve(installed: false, state: nil) == .notInstalled)
    #expect(ProtectionStatus.resolve(installed: true, state: nil) == .unavailable)
    var s = healthy()
    s.isGuardActive = false
    #expect(ProtectionStatus.resolve(installed: true, state: s) == .off)
    s.isGuardActive = true
    s.isPaused = true
    #expect(ProtectionStatus.resolve(installed: true, state: s) == .paused)
    s.isPaused = false
    s.lastError = "rule load failed"
    #expect(ProtectionStatus.resolve(installed: true, state: s) == .needsCheck)
}

@Test func domainSettingsRejectAmbiguityAndClaudeBypass() {
    #expect(RoutingPreferences.normalize([" Polza.AI ", "polza.ai"]) == ["polza.ai"])
    for bad in ["https://polza.ai", "*.example.com", "example.com; block all", "1.1.1.1", "user@example.com", "", "com"] {
        #expect(RoutingPreferences.normalize([bad]) == nil)
    }
    #expect(RoutingPreferences.conflict(direct: ["api.anthropic.com"], vpn: []) != nil)
    #expect(RoutingPreferences.conflict(direct: ["downloads.claude.ai"], vpn: []) != nil)
    #expect(RoutingPreferences.conflict(direct: ["polza.ai"], vpn: ["api.polza.ai"]) != nil)
    #expect(RoutingPreferences.conflict(direct: ["polza.ai", "example.org"], vpn: ["api.example.com"]) == nil)
    let hosts = TargetDomains.routingHosts(services: ["Claude"], directDomains: ["polza.ai"], additionalVPNHosts: ["api.example.com"])
    #expect(!hosts.contains("polza.ai"))
    #expect(hosts.contains("api.anthropic.com"))
    #expect(hosts.contains("api.example.com"))
}

@Test func routingIPCAndAdditionalProfilesPreserveLaunchSafety() throws {
    let command = IPCCommand.routing(directDomains: ["polza.ai"], additionalVPNHosts: ["api.example.com"])
    #expect(!command.isReadOnly)
    let roundTrip = try JSONDecoder().decode(IPCCommand.self, from: JSONEncoder().encode(command))
    if case .routing(let direct, let vpn) = roundTrip {
        #expect(direct == ["polza.ai"])
        #expect(vpn == ["api.example.com"])
    } else { Issue.record("Wrong routing command") }
    var s = healthy()
    s.enabledServices.append("Cursor")
    #expect(LaunchReadiness.preflightRefusal(state: s, installed: true) == nil)
    s.enabledServices = ["Cursor"]
    #expect(LaunchReadiness.preflightRefusal(state: s, installed: true) != nil)
}

@Test func exitNeverDisablesProtectionWithRunningAppsOrUnknownState() throws {
    let policy = ExitBehavior.disableWhenIdle
    #expect(policy.decision(state: nil) == .unavailable)
    var state = healthy()
    #expect(policy.decision(state: state) == .disableIfIdle)
    state.protectedProcesses = [ProcessInfoItem(pid: 123, ppid: 1, name: "Claude", category: "Claude")]
    #expect(policy.decision(state: state) == .askToCloseApps)
    #expect(ExitBehavior.keepProtection.decision(state: state) == .keep)
    #expect(ExitBehavior.keepProtection.decision(state: nil) == .keep)
    state.isGuardActive = false
    #expect(policy.decision(state: state) == .keep)
    let command = IPCCommand.disableIfIdle
    #expect(!command.isReadOnly)
    let decoded = try JSONDecoder().decode(IPCCommand.self, from: JSONEncoder().encode(command))
    if case .disableIfIdle = decoded {} else { Issue.record("Wrong idle-disable command") }
}
