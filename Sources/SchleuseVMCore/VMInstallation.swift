import Foundation
import Darwin
import CryptoKit

public struct VMInstallationProgress: Sendable, Equatable {
    public enum Stage: Int, Sendable, CaseIterable {
        case preparing, installing, copying, flushing, verifying, finalizing, complete
    }
    public let stage: Stage
    public let fraction: Double?
    public let completedBytes: UInt64?
    public let totalBytes: UInt64?
    public init(_ stage: Stage, fraction: Double? = nil, completedBytes: UInt64? = nil, totalBytes: UInt64? = nil) {
        self.stage = stage
        self.fraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }
    /// Late KVO/copy callbacks must not replace a later stage or move a bar back.
    public func follows(_ previous: Self?) -> Bool {
        guard let previous else { return true }
        if stage != previous.stage { return stage.rawValue > previous.stage.rawValue }
        guard let old = previous.fraction, let new = fraction else { return true }
        return new >= old
    }
}

public enum VMInstallationError: Error, LocalizedError {
    case imageTool(String), copyVerification, unsupportedExtents
    public var errorDescription: String? {
        switch self {
        case .imageTool(let detail): return "Could not prepare or detach the temporary APFS image. \(detail)"
        case .copyVerification: return "The copied virtual disk did not pass verification. The source has been kept."
        case .unsupportedExtents: return "The source disk does not support safe allocated-extent copying."
        }
    }
}

/// Only allocated source ranges need copying. Newly created destination gaps
/// read as zero after ftruncate, including on ExFAT. Every copied range is then
/// read back and hashed before the old failed/prepared package is moved aside.
public enum VMInstalledWorkspaceCopy {
    public static func copy(from source: URL, to destination: URL,
                            progress: @Sendable (VMInstallationProgress) -> Void) throws {
        let sourceLease = try VMWorkspaceLease(bundle: source)
        let hadDestination = FileManager.default.fileExists(atPath: destination.path)
        let destinationLease = try hadDestination ? VMWorkspaceLease(bundle: destination) : nil
        defer { withExtendedLifetime((sourceLease, destinationLease)) {} }
        let manifest = try VMStorage.read(from: source)
        guard manifest.phase == .ready else { throw VMStorageError.invalidWorkspace }
        try VMStorage.validateFiles(in: source, manifest: manifest)
        let parent = try VMStorage.checkedDirectory(destination.deletingLastPathComponent())
        guard destination.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL,
              source.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath() else { throw VMStorageError.invalidWorkspace }
        if hadDestination {
            let old = try VMStorage.read(from: destination)
            guard old.identifier == manifest.identifier, old.phase != .ready else { throw VMStorageError.invalidWorkspace }
        }
        let temporary = parent.appendingPathComponent(".install-copy-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        // A failed copy is disposable; the installed source and old package stay intact.
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: temporary) } }
        for name in [VMStorage.manifestName, VMStorage.hardwareName, VMStorage.machineName, VMStorage.auxiliaryName] {
            let input = source.appendingPathComponent(name), output = temporary.appendingPathComponent(name)
            try VMStorage.requireFile(input, maximumBytes: name == VMStorage.auxiliaryName ? 268_435_456 : 16_777_216)
            try FileManager.default.copyItem(at: input, to: output)
            guard try Data(contentsOf: input) == Data(contentsOf: output) else { throw VMInstallationError.copyVerification }
        }
        try copyDisk(source.appendingPathComponent(VMStorage.diskName), to: temporary.appendingPathComponent(VMStorage.diskName), progress: progress)
        try VMStorage.validateFiles(in: temporary, manifest: manifest)
        progress(.init(.finalizing))
        let backup = parent.appendingPathComponent(".previous-incomplete-" + UUID().uuidString, isDirectory: true)
        let existed = FileManager.default.fileExists(atPath: destination.path)
        guard existed == hadDestination else { throw VMStorageError.busy }
        if existed { try FileManager.default.moveItem(at: destination, to: backup) }
        do { try FileManager.default.moveItem(at: temporary, to: destination); committed = true }
        catch {
            if existed { try? FileManager.default.moveItem(at: backup, to: destination) }
            throw error
        }
    }

    private struct Extent { let start: Int64; let end: Int64; var digest: SHA256.Digest? }
    private static func copyDisk(_ source: URL, to destination: URL,
                                 progress: @Sendable (VMInstallationProgress) -> Void) throws {
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard input >= 0 else { throw posix() }; defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw VMStorageError.invalidWorkspace }
        var extents: [Extent] = [], offset: Int64 = 0
        while offset < info.st_size {
            let start = lseek(input, offset, SEEK_DATA)
            if start < 0, errno == ENXIO { break }
            guard start >= offset else { throw VMInstallationError.unsupportedExtents }
            let end = lseek(input, start, SEEK_HOLE)
            guard end > start, end <= info.st_size, extents.count < 262_144 else { throw VMInstallationError.unsupportedExtents }
            extents.append(.init(start: start, end: end)); offset = end
        }
        let total = extents.reduce(UInt64(0)) { $0 + UInt64($1.end - $1.start) }
        let output = open(destination.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw posix() }; defer { close(output) }
        guard ftruncate(output, info.st_size) == 0 else { throw posix() }
        var buffer = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
        var completed: UInt64 = 0, lastReport = -Double.infinity
        func report(_ stage: VMInstallationProgress.Stage, force: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            if force || now - lastReport >= 0.25 {
                lastReport = now
                progress(.init(stage, fraction: total > 0 ? Double(completed) / Double(total) : 1,
                               completedBytes: completed, totalBytes: total))
            }
        }
        report(.copying, force: true)
        for index in extents.indices {
            let extent = extents[index]; var position = extent.start; var digest = SHA256()
            while position < extent.end {
                let count = min(buffer.count, Int(extent.end - position))
                try readExactly(input, offset: position, buffer: &buffer, count: count)
                digest.update(data: Data(buffer.prefix(count)))
                try buffer.withUnsafeBytes { bytes in
                    var written = 0
                    while written < count {
                        let n = pwrite(output, bytes.baseAddress!.advanced(by: written), count - written, position + Int64(written))
                        if n < 0, errno == EINTR { continue }
                        guard n > 0 else { throw posix() }; written += n
                    }
                }
                position += Int64(count); completed += UInt64(count); report(.copying)
            }
            extents[index].digest = digest.finalize()
        }
        progress(.init(.flushing))
        guard fsync(output) == 0 else { throw posix() }
        completed = 0; report(.verifying, force: true)
        var previousEnd: Int64 = 0
        for extent in extents {
            try verifyZeroGap(output, from: previousEnd, to: extent.start, buffer: &buffer)
            var position = extent.start; var digest = SHA256()
            while position < extent.end {
                let count = min(buffer.count, Int(extent.end - position))
                try readExactly(output, offset: position, buffer: &buffer, count: count)
                digest.update(data: Data(buffer.prefix(count)))
                position += Int64(count); completed += UInt64(count); report(.verifying)
            }
            guard digest.finalize() == extent.digest else { throw VMInstallationError.copyVerification }
            previousEnd = extent.end
        }
        try verifyZeroGap(output, from: previousEnd, to: info.st_size, buffer: &buffer)
        var finalInfo = stat()
        guard fstat(output, &finalInfo) == 0, finalInfo.st_size == info.st_size else { throw VMInstallationError.copyVerification }
        report(.verifying, force: true)
    }
    private static func readExactly(_ fd: Int32, offset: Int64, buffer: inout [UInt8], count: Int) throws {
        try buffer.withUnsafeMutableBytes { bytes in
            var done = 0
            while done < count {
                let n = pread(fd, bytes.baseAddress!.advanced(by: done), count - done, offset + Int64(done))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw VMInstallationError.copyVerification }; done += n
            }
        }
    }
    private static func verifyZeroGap(_ fd: Int32, from: Int64, to: Int64, buffer: inout [UInt8]) throws {
        guard to > from else { return }
        for offset in Set([from, max(from, to - 4096)]) {
            let count = Int(min(4096, to - offset))
            try readExactly(fd, offset: offset, buffer: &buffer, count: count)
            guard buffer.prefix(count).allSatisfy({ $0 == 0 }) else { throw VMInstallationError.copyVerification }
        }
    }
    private static func posix() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

/// A private APFS filesystem in a file, only for installation on filesystems
/// such as ExFAT that cannot service the restore tool's hole-punch requests.
/// No physical device, partitioning command, bridge or guest network is used.
public struct VMInstallationStorage: Sendable {
    public let bundle: URL
    public let destination: URL
    public let needsCopy: Bool
    private let temporaryDirectory: URL?
    private let mount: URL?
    public static func prepare(directory: URL, existing: URL?, manifest: VMManifest) throws -> Self {
        guard manifest.phase != .ready else { throw VMStorageError.invalidWorkspace }
        if let existing {
            let old = try VMStorage.read(from: existing)
            guard old.phase != .ready, old.identifier == manifest.identifier else { throw VMStorageError.invalidWorkspace }
        }
        let root = try VMStorage.checkedDirectory(directory)
        var fs = statfs()
        guard statfs(root.path, &fs) == 0 else { throw VMStorageError.missingVolume }
        let type = withUnsafePointer(to: &fs.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
        }
        if type == "apfs" {
            let bundle = try existing ?? VMStorage.create(in: root, manifest: manifest)
            return .init(bundle: bundle, destination: bundle, needsCopy: false, temporaryDirectory: nil, mount: nil)
        }
        // Source APFS disk plus destination raw disk may coexist until verification.
        guard try VMStorage.availableBytes(at: root) > manifest.plan.diskBytes * 2 + 21_474_836_480 else { throw VMStorageError.notEnoughSpace }
        let jobs = try VMStorage.checkedDirectory(root.appendingPathComponent(".Installations", isDirectory: true))
        let job = jobs.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: false)
        let image = job.appendingPathComponent("Install.sparseimage")
        let mount = job.appendingPathComponent("Volume", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try tool(["create", "-quiet", "-size", "\(manifest.plan.diskGiB + 20)g", "-fs", "APFS", "-type", "SPARSE", "-volname", "ClaudeSchleuseInstall", image.path])
        try tool(["attach", "-quiet", image.path, "-mountpoint", mount.path, "-nobrowse"])
        do {
            let bundle = try VMStorage.create(in: mount, manifest: manifest)
            let machines = try VMStorage.checkedDirectory(root.appendingPathComponent("Machines", isDirectory: true))
            let destination = existing ?? machines.appendingPathComponent(manifest.identifier.uuidString + ".schleusevm", isDirectory: true)
            return .init(bundle: bundle, destination: destination, needsCopy: true, temporaryDirectory: job, mount: mount)
        } catch { try? tool(["detach", "-quiet", mount.path]); throw error }
    }
    /// Failed installations keep their image for diagnosis/recovery. Cleanup
    /// errors never delete an attached image or turn a committed VM into failure.
    public func close(removeTemporaryFiles: Bool) throws {
        guard let mount, let temporaryDirectory else { return }
        try Self.tool(["detach", "-quiet", mount.path])
        if removeTemporaryFiles { try FileManager.default.removeItem(at: temporaryDirectory) }
    }
    private static func tool(_ arguments: [String]) throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw VMInstallationError.imageTool(String(decoding: data.suffix(2048), as: UTF8.self))
        }
    }
}
