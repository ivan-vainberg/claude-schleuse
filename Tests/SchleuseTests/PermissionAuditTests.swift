import Foundation
import Testing
import CSQLite
@testable import SchleuseCore

private struct AuditFixture {
    let directory: URL
    let user: String
    let system: String
    let target = PermissionAuditTarget(id: "Target", bundleIdentifier: "test.target", executablePath: "/Applications/Target.app/Contents/MacOS/Target")
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("schleuse-permissions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        user = directory.appendingPathComponent("user.db").path
        system = directory.appendingPathComponent("system.db").path
        for path in [user, system] {
            try execute(path, "CREATE TABLE access(client TEXT,client_type INTEGER,service TEXT,auth_value INTEGER,indirect_object_identifier TEXT)")
        }
    }
    var paths: [PermissionDatabase: String] { [.user: user, .system: system] }
    func remove() { try? FileManager.default.removeItem(at: directory) }
    func read(_ targets: [PermissionAuditTarget]? = nil) -> PermissionAuditReport { PermissionAuditReader.read(targets: targets ?? [target], databases: paths) }
    func insert(_ path: String, _ values: String) throws { try execute(path, "INSERT INTO access VALUES (" + values + ")") }
    func execute(_ path: String, _ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK, let db else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
}

@Test func permissionAuditReadsOnlySelectedExactClientsAndServices() throws {
    let fixture = try AuditFixture(); defer { fixture.remove() }
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceCamera',2,'UNUSED'")
    try fixture.insert(fixture.user, "'test.target.other',0,'kTCCServiceMicrophone',2,'UNUSED'")
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceContactsFull',2,'UNUSED'")
    try fixture.insert(fixture.system, "'/Applications/Target.app/Contents/MacOS/Target',1,'kTCCServiceAccessibility',0,'UNUSED'")
    let report = fixture.read()
    #expect(report.records["Target"]?.count == 2)
    #expect(report.observation(for: .camera, application: "Target") == .allowed)
    #expect(report.observation(for: .automation, application: "Target") == .denied)
    #expect(report.observation(for: .microphone, application: "Target") == .noRecord)
    let injection = PermissionAuditTarget(id: "Injected", bundleIdentifier: "test.target' OR 1=1 --", executablePath: "/no/such/app")
    #expect(fixture.read([injection]).records.isEmpty)
}

@Test func absentUnreadableOrUnexpectedDatabasesNeverMeanPermissionDenied() throws {
    let fixture = try AuditFixture(); defer { fixture.remove() }
    let missing = fixture.directory.appendingPathComponent("absent.db").path
    var report = PermissionAuditReader.read(targets: [fixture.target], databases: [.user: missing, .system: fixture.system])
    #expect(report.observation(for: .camera, application: "Target") == .unavailable)
    #expect(!FileManager.default.fileExists(atPath: missing))
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.user)
    report = fixture.read()
    #expect(report.sources.first { $0.database == .user }?.status == .inaccessible)
    #expect(report.observation(for: .camera, application: "Target") == .unavailable)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.user)
    try fixture.execute(fixture.user, "DROP TABLE access; CREATE TABLE access(service TEXT)")
    report = fixture.read()
    #expect(report.sources.first { $0.database == .user }?.status == .incompatible)
    #expect(report.observation(for: .fullDisk, application: "Target") == .unavailable)
    #expect(report.observation(for: .location, application: "Target") == .unsupported)
    #expect(report.observation(for: .localNetwork, application: "Target") == .unsupported)
}

@Test func mixedFolderAndAutomationDecisionsKeepTheirIndividualTargets() throws {
    let fixture = try AuditFixture(); defer { fixture.remove() }
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceSystemPolicyDocumentsFolder',2,'UNUSED'")
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceSystemPolicyDownloadsFolder',0,'UNUSED'")
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceAppleEvents',2,'test.receiver.one'")
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceAppleEvents',0,'test.receiver.two'")
    let report = fixture.read()
    #expect(report.observation(for: .files, application: "Target") == .mixed)
    #expect(report.observation(for: .automation, application: "Target") == .mixed)
    #expect(Set(report.records["Target"]!.compactMap(\.indirectTarget)) == ["test.receiver.one", "test.receiver.two"])
}

@Test func futureAuthorizationValuesAndUnknownStatesAreNotDenials() throws {
    let fixture = try AuditFixture(); defer { fixture.remove() }
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceCamera',777,'UNUSED'")
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceMicrophone',1,'UNUSED'")
    try fixture.insert(fixture.user, "'test.target',0,'kTCCServiceScreenCapture',3,'UNUSED'")
    let report = fixture.read()
    #expect(report.observation(for: .camera, application: "Target") == .undetermined)
    #expect(report.observation(for: .microphone, application: "Target") == .undetermined)
    #expect(report.observation(for: .screen, application: "Target") == .limited)
}

@Test func permissionAuditSeesCurrentWALAndNeverWritesTheDatabase() throws {
    let fixture = try AuditFixture(); defer { fixture.remove() }
    var writer: OpaquePointer?
    #expect(sqlite3_open(fixture.user, &writer) == SQLITE_OK)
    guard let writer else { return }
    defer { sqlite3_close(writer) }
    #expect(sqlite3_exec(writer, "PRAGMA journal_mode=WAL; INSERT INTO access VALUES ('test.target',0,'kTCCServiceCamera',2,'UNUSED');", nil, nil, nil) == SQLITE_OK)
    let before = try Data(contentsOf: URL(fileURLWithPath: fixture.user))
    #expect(fixture.read().observation(for: .camera, application: "Target") == .allowed)
    #expect(try Data(contentsOf: URL(fileURLWithPath: fixture.user)) == before)
    #expect(fixture.read([]).records.isEmpty)
}

@Test func oversizedResultsAreIncompleteInsteadOfFalseSafe() throws {
    let fixture = try AuditFixture(); defer { fixture.remove() }
    try fixture.execute(fixture.user, "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<257) INSERT INTO access SELECT 'test.target',0,'kTCCServiceAppleEvents',0,'receiver.' || x FROM n")
    let report = fixture.read()
    #expect(report.sources.first { $0.database == .user }?.status == .incomplete)
    #expect(report.observation(for: .automation, application: "Target") == .unavailable)
}
