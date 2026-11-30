import Foundation
import Testing
@testable import SchleuseCore

@Test func rebootDoesNotReuseAnEnabledSessionWithoutBootOptIn() {
    let marker = Data("boot-before-restart".utf8)
    #expect(!GuardStartupPolicy.shouldRestore(enableAtBoot: false, marker: marker,
        currentBootID: "boot-after-restart", legacyRulesPresent: false))
    #expect(GuardStartupPolicy.shouldRestore(enableAtBoot: true, marker: marker,
        currentBootID: "boot-after-restart", legacyRulesPresent: false))
    #expect(GuardStartupPolicy.shouldRestore(enableAtBoot: true, marker: nil,
        currentBootID: "boot-after-restart", legacyRulesPresent: false))
}

@Test func helperCrashKeepsProtectionOnlyWithinTheSameBoot() {
    let marker = Data("same-boot".utf8)
    #expect(GuardStartupPolicy.shouldRestore(enableAtBoot: false, marker: marker,
        currentBootID: "same-boot", legacyRulesPresent: false))
    #expect(!GuardStartupPolicy.shouldRestore(enableAtBoot: false, marker: nil,
        currentBootID: "same-boot", legacyRulesPresent: true))
    #expect(!GuardStartupPolicy.shouldRestore(enableAtBoot: false, marker: marker,
        currentBootID: nil, legacyRulesPresent: false))
}

@Test func legacyOptInNeedsLiveRulesDuringUpgrade() {
    #expect(!GuardStartupPolicy.shouldRestore(enableAtBoot: false, marker: Data(),
        currentBootID: "fresh-boot", legacyRulesPresent: false))
    #expect(GuardStartupPolicy.shouldRestore(enableAtBoot: false, marker: Data(),
        currentBootID: "current-boot", legacyRulesPresent: true))
    #expect(!GuardStartupPolicy.shouldRestore(enableAtBoot: false, marker: Data([0xff]),
        currentBootID: "current-boot", legacyRulesPresent: true))
}

@Test func bootSettingIsAnExplicitMutatingProtocolOption() throws {
    let old = try JSONDecoder().decode(SchleuseState.self, from: Data("{}".utf8))
    #expect(old.enableAtBoot == nil)
    var state = SchleuseState(); state.enableAtBoot = false
    let roundTrip = try JSONDecoder().decode(SchleuseState.self, from: JSONEncoder().encode(state))
    #expect(roundTrip.enableAtBoot == false)
    let command = IPCCommand.setBootProtection(enabled: true)
    #expect(!command.isReadOnly)
    let restored = try JSONDecoder().decode(IPCCommand.self, from: JSONEncoder().encode(command))
    if case .setBootProtection(let enabled) = restored { #expect(enabled) }
    else { Issue.record("Wrong boot-setting command") }
}
