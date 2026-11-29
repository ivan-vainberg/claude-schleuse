import Foundation
import Testing
@testable import SchleuseCore

@Test func unavailableManagedSocketNeverFallsBackToLegacyProtection() {
    let missing = "/private/tmp/schleuse-" + UUID().uuidString + ".sock"
    // A migration proof must come from the new component, even while the old one is healthy.
    let reply = SchleuseClient.send(.status, timeout: 1, socketPath: missing)
    #expect(reply == nil)
    #expect(SchleuseSocketConfig.managedSocketPath != SchleuseSocketConfig.standardSocketPath)
    #expect(SchleuseSocketConfig.managedRunningMarkerPath != "/var/run/claude-schleuse.pid")
}
