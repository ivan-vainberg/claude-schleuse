import Foundation
import Darwin
import Testing
@testable import SchleuseVMCore

private func vmTestDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("schleuse-vm-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}
@Test func VMFolderSelectionDoesNotAuthorizeAdjacentPaths() {
    let folder = URL(fileURLWithPath: "/Volumes/test/ai")
    #expect(VMStorage.isWithin(folder, directory: folder))
    #expect(VMStorage.isWithin(folder.appendingPathComponent("Machines/guest.schleusevm"), directory: folder))
    #expect(!VMStorage.isWithin(URL(fileURLWithPath: "/Volumes/test/ai-private/secret"), directory: folder))
    #expect(!VMStorage.isWithin(URL(fileURLWithPath: "/Volumes/test/ai/../private/secret"), directory: folder))
    #expect(!VMStorage.isWithin(URL(string: "https://example.com/ai")!, directory: folder))
}
@Test func VMResourcesLeaveMemoryForHostAndStartOffline() throws {
    let plan = VMPlan()
    try plan.validate(hostMemory: 16 * 1_073_741_824, hostCPUs: 10)
    #expect(plan.network == .disconnected && plan.guestLanguage == "en")
    var invalid = plan; invalid.memoryGiB = Int.max
    #expect(throws: VMStorageError.self) { try invalid.validate(hostMemory: 16 * 1_073_741_824, hostCPUs: 10) }
    invalid = plan; invalid.memoryGiB = 16
    #expect(throws: VMStorageError.self) { try invalid.validate(hostMemory: 16 * 1_073_741_824, hostCPUs: 10) }
    invalid = plan; invalid.cpuCount = 20
    #expect(throws: VMStorageError.self) { try invalid.validate(hostMemory: 16 * 1_073_741_824, hostCPUs: 10) }
    #expect(throws: VMStorageError.self) { try plan.validate(hostMemory: 16 * 1_073_741_824, hostCPUs: 10, minimumMemory: 8 * 1_073_741_824) }
}
@Test func VMRawDiskCreationNeverOverwritesExistingFilesOrLinks() throws {
    let dir = try vmTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
    let target = dir.appendingPathComponent("finished.txt")
    let original = Data("keep this file".utf8); try original.write(to: target)
    #expect(throws: (any Error).self) { try VMStorage.createRawDisk(at: target, bytes: 4096) }
    let link = dir.appendingPathComponent("Disk.img")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    #expect(throws: (any Error).self) { try VMStorage.createRawDisk(at: link, bytes: 4096) }
    #expect(try Data(contentsOf: target) == original)
    #expect(throws: VMStorageError.self) { try VMStorage.createRawDisk(at: dir.appendingPathComponent("invalid.img"), bytes: 513) }
}
@Test func VMMetadataRejectsFutureVersionsAndOversizedFiles() throws {
    let dir = try vmTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
    var manifest = VMManifest(plan: .init(), macOSBuild: "test")
    try VMStorage.write(manifest, to: dir)
    #expect(try VMStorage.read(from: dir).plan == manifest.plan)
    manifest.schema = 2; try VMStorage.write(manifest, to: dir)
    #expect(throws: VMStorageError.self) { try VMStorage.read(from: dir) }
    try Data(repeating: 0, count: 65_537).write(to: dir.appendingPathComponent(VMStorage.manifestName))
    #expect(throws: VMStorageError.self) { try VMStorage.read(from: dir) }
}
@Test func VMOnlyAttachesItsExactRegularDiskImage() throws {
    let dir = try vmTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
    var plan = VMPlan(); plan.diskGiB = 64
    let manifest = VMManifest(plan: plan, macOSBuild: "test")
    for name in [VMStorage.hardwareName, VMStorage.machineName, VMStorage.auxiliaryName] {
        try Data([1]).write(to: dir.appendingPathComponent(name))
    }
    let disk = dir.appendingPathComponent(VMStorage.diskName)
    // The test volume is APFS: logical size only, no 64 GiB allocation.
    try VMStorage.createRawDisk(at: disk, bytes: plan.diskBytes)
    try VMStorage.validateFiles(in: dir, manifest: manifest)
    let handle = try FileHandle(forWritingTo: disk); try handle.truncate(atOffset: 4096); try handle.close()
    #expect(throws: VMStorageError.self) { try VMStorage.validateFiles(in: dir, manifest: manifest) }
    let other = dir.appendingPathComponent("hardlink")
    try FileManager.default.linkItem(at: disk, to: other)
    #expect(throws: VMStorageError.self) { try VMStorage.requireFile(disk) }
}
@Test func VMWorkspaceLeasePreventsTwoWritersAndCanBeReacquired() throws {
    let dir = try vmTestDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
    var first: VMWorkspaceLease? = try VMWorkspaceLease(bundle: dir)
    #expect(first != nil)
    #expect(throws: VMStorageError.self) { try VMWorkspaceLease(bundle: dir) }
    first = nil
    let second = try VMWorkspaceLease(bundle: dir)
    withExtendedLifetime(second) { }
}
@Test func VMMissingExternalVolumeIsNeverCreatedOnInternalDisk() {
    let path = URL(fileURLWithPath: "/Volumes/schleuse-unmounted-" + UUID().uuidString + "/ai")
    #expect(throws: VMStorageError.self) { try VMStorage.checkedDirectory(path) }
    #expect(!FileManager.default.fileExists(atPath: path.deletingLastPathComponent().path))
}
@Test func VMRestoreDownloadsStayOnAppleHTTPSWithoutCredentials() {
    #expect(VMRestoreSource.allows(URL(string: "https://updates.cdn-apple.com/restore.ipsw")!))
    for text in ["http://updates.cdn-apple.com/a", "https://apple.com.evil.example/a", "https://user:secret@apple.com/a", "file:///tmp/a", "https://apple.com:22/a"] {
        #expect(!VMRestoreSource.allows(URL(string: text)!))
    }
}
