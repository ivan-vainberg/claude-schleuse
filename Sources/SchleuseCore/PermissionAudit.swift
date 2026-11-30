import Foundation
import CSQLite
import Darwin

public struct PermissionAuditPreferences: Codable, Sendable {
    public var enabled: Bool
    public var applications: Set<String>
    public init(enabled: Bool = false, applications: Set<String> = []) {
        self.enabled = enabled; self.applications = applications
    }
}

/// Observations of stored TCC decisions, never proof of effective access.
public enum PermissionArea: String, CaseIterable, Sendable {
    case location, localNetwork, files, fullDisk, automation, screen, camera, microphone
    public var services: [String] {
        switch self {
        case .location, .localNetwork: return []
        case .files: return ["kTCCServiceSystemPolicyDesktopFolder", "kTCCServiceSystemPolicyDocumentsFolder",
                            "kTCCServiceSystemPolicyDownloadsFolder", "kTCCServiceSystemPolicyNetworkVolumes",
                            "kTCCServiceSystemPolicyRemovableVolumes"]
        case .fullDisk: return ["kTCCServiceSystemPolicyAllFiles"]
        case .automation: return ["kTCCServiceSystemPolicyAppBundles", "kTCCServiceAppleEvents", "kTCCServiceAccessibility"]
        case .screen: return ["kTCCServiceScreenCapture"]
        case .camera: return ["kTCCServiceCamera"]
        case .microphone: return ["kTCCServiceMicrophone"]
        }
    }
}

public enum PermissionObservation: Sendable, Equatable {
    case allowed, denied, limited, undetermined, mixed, noRecord, unavailable, unsupported
    /// Unknown and future values must never be interpreted as a denial.
    public static func storedValue(_ value: Int) -> Self {
        switch value { case 0: return .denied; case 2: return .allowed; case 3: return .limited; default: return .undetermined }
    }
}

public enum PermissionDatabase: String, CaseIterable, Sendable { case user, system }
public enum PermissionDatabaseStatus: Sendable, Equatable { case readable, missing, inaccessible, incompatible, incomplete }
public struct PermissionDatabaseResult: Sendable {
    public let database: PermissionDatabase
    public let status: PermissionDatabaseStatus
}
public struct PermissionAuditTarget: Sendable {
    public let id: String
    public let bundleIdentifier: String
    public let executablePath: String
    public init(id: String, bundleIdentifier: String, executablePath: String) {
        self.id = id; self.bundleIdentifier = bundleIdentifier; self.executablePath = executablePath
    }
}
public struct PermissionRecord: Sendable {
    public let service: String
    public let database: PermissionDatabase
    public let authorization: Int
    public let indirectTarget: String?
}
public struct PermissionAuditReport: Sendable {
    public let checkedAt: Date
    public let sources: [PermissionDatabaseResult]
    public let records: [String: [PermissionRecord]]
    public func observation(for area: PermissionArea, application: String) -> PermissionObservation {
        guard !area.services.isEmpty else { return .unsupported }
        let values = (records[application] ?? []).filter { area.services.contains($0.service) }
            .map { PermissionObservation.storedValue($0.authorization) }
        guard let first = values.first else {
            return sources.allSatisfy { $0.status == .readable } && sources.count == PermissionDatabase.allCases.count ? .noRecord : .unavailable
        }
        return values.allSatisfy { $0 == first } ? first : .mixed
    }
}

/// Only reads selected identities, without copying TCC databases, reading unrelated
/// app rows, changing permissions, or asking the root firewall helper to bypass TCC.
public enum PermissionAuditReader {
    public static func read(targets: [PermissionAuditTarget]) -> PermissionAuditReport {
        read(targets: targets, databases: [
            .user: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path,
            .system: "/Library/Application Support/com.apple.TCC/TCC.db"
        ])
    }

    // Internal path injection exists only for isolated fixtures, not IPC or UI.
    static func read(targets: [PermissionAuditTarget], databases: [PermissionDatabase: String]) -> PermissionAuditReport {
        var records: [String: [PermissionRecord]] = [:]
        var sources: [PermissionDatabaseResult] = []
        let services = PermissionArea.allCases.flatMap(\.services)
        for source in PermissionDatabase.allCases {
            guard let path = databases[source] else {
                sources.append(.init(database: source, status: .missing)); continue
            }
            let result = readDatabase(path: path, source: source, targets: targets, services: services)
            sources.append(.init(database: source, status: result.status))
            for (id, rows) in result.records { records[id, default: []] += rows }
        }
        return .init(checkedAt: Date(), sources: sources, records: records)
    }

    private static func readDatabase(path: String, source: PermissionDatabase, targets: [PermissionAuditTarget], services: [String])
        -> (status: PermissionDatabaseStatus, records: [String: [PermissionRecord]]) {
        var db: OpaquePointer?
        // No CREATE, URI overrides, immutable snapshots, or permission edits.
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_PRIVATECACHE, nil) == SQLITE_OK,
              let connection = db else {
            if let db { sqlite3_close(db) }
            // Permission errors and absent files are never a negative permission result.
            var info = stat()
            let missing = lstat(path, &info) != 0 && errno == ENOENT
            return (missing ? .missing : .inaccessible, [:])
        }
        defer { sqlite3_close(connection) }
        sqlite3_busy_timeout(connection, 150)
        sqlite3_exec(connection, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;", nil, nil, nil)
        let deadline = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        deadline.initialize(to: ProcessInfo.processInfo.systemUptime + 2)
        defer {
            sqlite3_progress_handler(connection, 0, nil, nil)
            deadline.deinitialize(count: 1); deadline.deallocate()
        }
        sqlite3_progress_handler(connection, 1000, { context in
            guard let context else { return 1 }
            return ProcessInfo.processInfo.systemUptime > context.assumingMemoryBound(to: Double.self).pointee ? 1 : 0
        }, deadline)
        // One short read transaction observes the live WAL consistently, without
        // making a stale immutable copy. Unexpected schema fails closed to No data.
        guard sqlite3_exec(connection, "BEGIN", nil, nil, nil) == SQLITE_OK else { return (.inaccessible, [:]) }
        defer { sqlite3_exec(connection, "ROLLBACK", nil, nil, nil) }
        let sql = "SELECT service,auth_value,indirect_object_identifier FROM access WHERE ((client_type=0 AND client=?) OR (client_type=1 AND client=?)) AND service IN ("
            + Array(repeating: "?", count: services.count).joined(separator: ",") + ") LIMIT 257"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return (.incompatible, [:]) }
        defer { sqlite3_finalize(statement) }
        var collected: [String: [PermissionRecord]] = [:]
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for target in targets {
            sqlite3_reset(statement); sqlite3_clear_bindings(statement)
            for (offset, value) in ([target.bundleIdentifier, target.executablePath] + services).enumerated() {
                guard value.withCString({ sqlite3_bind_text(statement, Int32(offset + 1), $0, -1, transient) }) == SQLITE_OK else {
                    return (.incomplete, [:])
                }
            }
            var count = 0
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { return (.incomplete, [:]) }
                count += 1
                guard count <= 256, sqlite3_column_type(statement, 1) == SQLITE_INTEGER,
                      let rawService = sqlite3_column_text(statement, 0) else { return (.incomplete, [:]) }
                let service = String(cString: rawService)
                let rawTarget = sqlite3_column_text(statement, 2).map { String(cString: $0) }
                let indirect = rawTarget == "UNUSED" ? nil : rawTarget
                collected[target.id, default: []].append(.init(service: service, database: source,
                    authorization: Int(sqlite3_column_int64(statement, 1)), indirectTarget: indirect))
            }
        }
        return (.readable, collected)
    }
}
