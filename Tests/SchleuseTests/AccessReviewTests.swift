import Foundation
import Testing
@testable import SchleuseCore

@Test func accessReviewIsOptionalAndIndependentOfNetworkServices() {
    var settings = AccessReviewSettings()
    #expect(!settings.enabled && settings.applications.isEmpty)
    #expect(!settings.needsReview(application: "Claude", revision: nil))
    settings.enabled = true
    settings.applications = ["Cursor"]
    #expect(!settings.needsReview(application: "Claude", revision: "1"))
    #expect(settings.needsReview(application: "Cursor", revision: "1"))
    #expect(!BrowserProtectionSettings().enabled)
    #expect(TargetDomains.defaultEnabledServices == ["Claude"])
}

@Test func incompleteAndStaleUserReviewsNeverReleaseTheOptionalLaunchGate() throws {
    var settings = AccessReviewSettings(enabled: true, applications: ["Claude"])
    settings.record(application: "Claude", revision: "1", areas: [.location])
    #expect(settings.needsReview(application: "Claude", revision: "1"))
    settings.record(application: "Claude", revision: "1", areas: Set(AccessReviewArea.allCases))
    #expect(!settings.needsReview(application: "Claude", revision: "1"))
    #expect(settings.needsReview(application: "Claude", revision: "2"))
    #expect(settings.needsReview(application: "Claude", revision: nil))
    let restored = try JSONDecoder().decode(AccessReviewSettings.self, from: JSONEncoder().encode(settings))
    #expect(restored == settings)
    settings.enabled = false
    #expect(!settings.needsReview(application: "Claude", revision: "2"))
    #expect(settings.records["Claude"] != nil)
}
