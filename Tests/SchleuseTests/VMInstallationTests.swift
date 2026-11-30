import Foundation
import Testing
@testable import SchleuseVMCore

private func installationFixture() throws -> (URL, URL, VMManifest) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("schleuse-install-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let source = root.appendingPathComponent("source.schleusevm")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    var plan = VMPlan(); plan.diskGiB = 64
    var manifest = VMManifest(plan: plan, macOSBuild: "test"); manifest.phase = .ready
    try VMStorage.write(manifest, to: source)
    for name in [VMStorage.hardwareName, VMStorage.machineName, VMStorage.auxiliaryName] {
        try Data(repeating: 7, count: 512).write(to: source.appendingPathComponent(name))
    }
    let disk = source.appendingPathComponent(VMStorage.diskName)
    try VMStorage.createRawDisk(at: disk, bytes: manifest.plan.diskBytes)
    let handle = try FileHandle(forWritingTo: disk)
    let offsets: [UInt64] = [0, 32 * 1_073_741_824, manifest.plan.diskBytes - 4096]
    for offset in offsets {
        try handle.seek(toOffset: offset); try handle.write(contentsOf: Data(repeating: UInt8(offset == 0 ? 19 : 23), count: 4096))
    }
    try handle.synchronize(); try handle.close()
    return (root, source, manifest)
}
private final class InstallationProgressCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [VMInstallationProgress] = []
    func append(_ point: VMInstallationProgress) { lock.lock(); defer { lock.unlock() }; values.append(point) }
    var points: [VMInstallationProgress] { lock.lock(); defer { lock.unlock() }; return values }
}
@Test func VMInstallationProgressRejectsLateStagesAndInvalidFractions() {
    let verifying = VMInstallationProgress(.verifying, fraction: 0.5)
    #expect(!VMInstallationProgress(.installing, fraction: 1).follows(verifying))
    #expect(!VMInstallationProgress(.verifying, fraction: 0.1).follows(verifying))
    #expect(VMInstallationProgress(.complete, fraction: 1).follows(verifying))
    #expect(VMInstallationProgress(.installing, fraction: .nan).fraction == nil)
    #expect(VMInstallationProgress(.installing, fraction: -.infinity).fraction == nil)
    #expect(VMInstallationProgress(.installing, fraction: 2).fraction == 1)
}
@Test func VMInstalledSparseDiskCopiesAndVerifiesDataAndGaps() throws {
    let (root, source, manifest) = try installationFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("guest.schleusevm"), capture = InstallationProgressCapture()
    try VMInstalledWorkspaceCopy.copy(from: source, to: destination) { capture.append($0) }
    try VMStorage.validateFiles(in: destination, manifest: manifest)
    let handle = try FileHandle(forReadingFrom: destination.appendingPathComponent(VMStorage.diskName))
    defer { try? handle.close() }
    for (offset, byte) in [(UInt64(0), UInt8(19)), (UInt64(32 * 1_073_741_824), UInt8(23)), (manifest.plan.diskBytes - 4096, UInt8(23))] {
        try handle.seek(toOffset: offset); #expect(try handle.read(upToCount: 4096) == Data(repeating: byte, count: 4096))
    }
    try handle.seek(toOffset: 1_073_741_824)
    #expect(try handle.read(upToCount: 4096) == Data(repeating: 0, count: 4096))
    let points = capture.points
    #expect(points.contains { $0.stage == .copying && $0.completedBytes == 0 })
    #expect(points.contains { $0.stage == .flushing && $0.fraction == nil })
    #expect(points.contains { $0.stage == .verifying && $0.fraction == 1 })
    #expect(points.last?.stage == .finalizing)
    #expect(try VMStorage.read(from: source).phase == .ready)
}
@Test func VMInstalledCopyKeepsPreviousIncompleteWorkspaceAndRejectsReadyOne() throws {
    let (root, source, manifest) = try installationFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("guest.schleusevm")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    var old = manifest; old.phase = .failed; try VMStorage.write(old, to: destination)
    try Data("preserve previous files".utf8).write(to: destination.appendingPathComponent("finished.txt"))
    try VMInstalledWorkspaceCopy.copy(from: source, to: destination) { _ in }
    let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".previous-incomplete-") }
    #expect(backups.count == 1)
    #expect(try String(contentsOf: backups[0].appendingPathComponent("finished.txt"), encoding: .utf8) == "preserve previous files")
    #expect(throws: VMStorageError.self) { try VMInstalledWorkspaceCopy.copy(from: source, to: destination) { _ in } }
    #expect(try VMStorage.read(from: destination).phase == .ready)
}
@Test func VMInstalledCopyCannotReadDiskInUseOrReinstallReadyWorkspace() throws {
    let (root, source, manifest) = try installationFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let lease = try VMWorkspaceLease(bundle: source)
    #expect(throws: VMStorageError.self) { try VMInstalledWorkspaceCopy.copy(from: source, to: root.appendingPathComponent("target")) { _ in } }
    #expect(throws: VMStorageError.self) { try VMInstallationStorage.prepare(directory: root, existing: source, manifest: manifest) }
    withExtendedLifetime(lease) {}
}
@Test func VMInstalledCopyRejectsCorruptedDestinationBeforeCommit() throws {
    let (root, source, _) = try installationFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("guest.schleusevm")
    #expect(throws: VMInstallationError.self) {
        try VMInstalledWorkspaceCopy.copy(from: source, to: destination) { point in
            guard point.stage == .flushing,
                  let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil),
                  let copying = items.first(where: { $0.lastPathComponent.hasPrefix(".install-copy-") }),
                  let handle = try? FileHandle(forWritingTo: copying.appendingPathComponent(VMStorage.diskName)) else { return }
            try? handle.write(contentsOf: Data([255])); try? handle.close()
        }
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    #expect(try VMStorage.read(from: source).phase == .ready)
}
@Test func HappVMProfileHasNoDirectBypassesAndUsesEncryptedDNS() throws {
    let profile = try #require(JSONSerialization.jsonObject(with: HappRoutingProfile.data()) as? [String: Any])
    #expect(profile["GlobalProxy"] as? String == "true")
    #expect(profile["DirectSites"] as? [String] == [])
    #expect(profile["DirectIp"] as? [String] == [])
    #expect(profile["RemoteDNSType"] as? String == "DoH")
    #expect(profile["DomesticDNSType"] as? String == "DoH")
    #expect(profile["RemoteDNSDomain"] as? String == profile["DomesticDNSDomain"] as? String)
}
@Test func HappVMProfileImportDoesNotAutoActivateOrContainServerCredentials() throws {
    let url = try HappRoutingProfile.addURL()
    let prefix = "happ://routing/add/"
    #expect(url.absoluteString.hasPrefix(prefix))
    let data = try #require(Data(base64Encoded: String(url.absoluteString.dropFirst(prefix.count))))
    #expect(data == (try HappRoutingProfile.data()))
    let profile = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(profile["outbounds"] == nil && profile["password"] == nil && profile["uuid"] == nil)
}
