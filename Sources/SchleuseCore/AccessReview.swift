import Foundation

/// User-reviewed macOS permissions, not an OS authorization result or a sandbox.
/// This gate affects only launch through Schleuse. It never changes PF profiles.
public enum AccessReviewArea: String, Codable, CaseIterable, Sendable {
    case location, localNetwork, files, fullDisk, automation, screen, camera, microphone
}

public struct AccessReviewRecord: Codable, Sendable, Equatable {
    public let applicationRevision: String
    public let reviewedAt: Date
    public let areas: Set<AccessReviewArea>
    public init(applicationRevision: String, reviewedAt: Date = Date(), areas: Set<AccessReviewArea>) {
        self.applicationRevision = applicationRevision; self.reviewedAt = reviewedAt; self.areas = areas
    }
}

public struct AccessReviewSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var applications: Set<String>
    public var records: [String: AccessReviewRecord]
    public init(enabled: Bool = false, applications: Set<String> = [], records: [String: AccessReviewRecord] = [:]) {
        self.enabled = enabled; self.applications = applications; self.records = records
    }
    public func needsReview(application: String, revision: String?) -> Bool {
        guard enabled, applications.contains(application) else { return false }
        guard let revision, !revision.isEmpty, let record = records[application],
              record.applicationRevision == revision else { return true }
        return record.areas != Set(AccessReviewArea.allCases)
    }
    public mutating func record(application: String, revision: String, areas: Set<AccessReviewArea>, now: Date = Date()) {
        guard !revision.isEmpty else { records[application] = nil; return }
        records[application] = .init(applicationRevision: revision, reviewedAt: now, areas: areas)
    }
}
