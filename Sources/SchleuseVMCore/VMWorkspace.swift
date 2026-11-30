import Foundation
import Darwin

public enum VMNetworkMode: String, Codable, CaseIterable, Sendable {
    case disconnected, isolatedLAN, hostVPN
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        // Legacy unrestricted NAT is retired. It must never silently become
        // a supposedly VPN-protected network after an update.
        if value == "nat" { self = .disconnected; return }
        guard let mode = Self(rawValue: value) else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported VM network mode") }
        self = mode
    }
}
public struct VMPlan: Codable, Sendable, Equatable {
    public var cpuCount = 4
    public var memoryGiB = 6
    public var diskGiB = 80
    public var network = VMNetworkMode.disconnected
    public var guestLanguage = "en"
    public var lanSubnet = VMLANConfiguration.defaultSubnet
    /// Empty means choose the system tunnel used for the public route probe.
    public var vpnInterface = ""
    public var dnsServers = ["1.1.1.1", "9.9.9.9"]
    public var dnsOverTCP = true
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cpuCount = try c.decodeIfPresent(Int.self, forKey: .cpuCount) ?? 4
        memoryGiB = try c.decodeIfPresent(Int.self, forKey: .memoryGiB) ?? 6
        diskGiB = try c.decodeIfPresent(Int.self, forKey: .diskGiB) ?? 80
        network = try c.decodeIfPresent(VMNetworkMode.self, forKey: .network) ?? .disconnected
        guestLanguage = try c.decodeIfPresent(String.self, forKey: .guestLanguage) ?? "en"
        lanSubnet = try c.decodeIfPresent(String.self, forKey: .lanSubnet) ?? VMLANConfiguration.defaultSubnet
        vpnInterface = try c.decodeIfPresent(String.self, forKey: .vpnInterface) ?? ""
        dnsServers = try c.decodeIfPresent([String].self, forKey: .dnsServers) ?? ["1.1.1.1", "9.9.9.9"]
        dnsOverTCP = try c.decodeIfPresent(Bool.self, forKey: .dnsOverTCP) ?? true
    }
    public var memoryBytes: UInt64 { UInt64(max(memoryGiB, 0)) * 1_073_741_824 }
    public var diskBytes: UInt64 { UInt64(max(diskGiB, 0)) * 1_073_741_824 }
    public func validate(hostMemory: UInt64, hostCPUs: Int, minimumCPUs: Int = 2, minimumMemory: UInt64 = 4_294_967_296) throws {
        try validateNetwork()
        guard cpuCount >= minimumCPUs, cpuCount <= min(16, max(2, hostCPUs - 2)),
              memoryGiB >= 4, memoryGiB <= 64, memoryBytes >= minimumMemory,
              hostMemory >= memoryBytes + 4_294_967_296, diskGiB >= 64, diskGiB <= 512 else { throw VMStorageError.invalidResources }
    }
    public func validateNetwork() throws {
        if network != .disconnected { _ = try VMLANConfiguration(subnet: lanSubnet) }
        if network == .hostVPN {
            guard vpnInterface.isEmpty || VMVPNPin.allowsName(vpnInterface) else { throw VMHostVPNError.invalidTunnel }
            _ = try VMInternetPacketPolicy(configuration: VMLANConfiguration(subnet: lanSubnet), identifier: UUID(), dnsServers: dnsServers)
        }
    }
}
public struct VMManifest: Codable, Sendable {
    public enum Phase: String, Codable, Sendable { case prepared, installing, ready, failed }
    public var schema = 1
    public var identifier = UUID()
    public var createdAt = Date()
    public var plan: VMPlan
    public var phase = Phase.prepared
    public var macOSBuild: String
    public init(plan: VMPlan, macOSBuild: String) { self.plan = plan; self.macOSBuild = macOSBuild }
}
public enum VMStorageError: Error, LocalizedError {
    case invalidResources, invalidWorkspace, notEnoughSpace, busy, missingVolume, invalidNetwork
    public var errorDescription: String? {
        switch self {
        case .invalidResources: return "VM resources are invalid or leave too little memory for the host."
        case .invalidWorkspace: return "The virtual machine workspace is invalid or contains links."
        case .notEnoughSpace: return "There is not enough free space for the virtual disk and installation."
        case .busy: return "This virtual machine is already in use."
        case .missingVolume: return "The selected storage volume is not connected."
        case .invalidNetwork: return "Use a private IPv4 network ending in .0/24, for example 192.168.231.0/24."
        }
    }
}
public enum VMPreferences {
    public static let domain = "com.vainberg.claude-schleuse.vm"
    public static var defaults: UserDefaults {
        if Bundle.main.bundleIdentifier == domain { return .standard }
        return UserDefaults(suiteName: domain) ?? .standard
    }
    public static var directory: URL {
        if let path = defaults.string(forKey: "storageDirectory"), path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Virtual Machines/Claude Schleuse", isDirectory: true)
    }
}
public enum VMStorage {
    /// Lexical boundary check before any I/O; a similarly named sibling is not
    /// covered by the user's folder selection.
    public static func isWithin(_ file: URL, directory: URL) -> Bool {
        guard file.isFileURL, directory.isFileURL else { return false }
        let root = directory.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        return path == root || path.hasPrefix(root == "/" ? root : root + "/")
    }
    public static let manifestName = "Workspace.json"
    public static let diskName = "Disk.img"
    public static let hardwareName = "HardwareModel.dat"
    public static let machineName = "MachineIdentifier.dat"
    public static let auxiliaryName = "AuxiliaryStorage.bin"
    public static func availableBytes(at directory: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        return (attributes[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
    }
    public static func checkedDirectory(_ directory: URL) throws -> URL {
        guard directory.isFileURL, !directory.path.isEmpty, directory.path != "/" else { throw VMStorageError.invalidWorkspace }
        // Never create /Volumes/<missing disk> on the internal volume.
        let components = directory.standardizedFileURL.pathComponents
        if components.count > 2, components[1] == "Volumes" {
            var metadata = stat()
            guard stat(("/Volumes/" + components[2]), &metadata) == 0 else { throw VMStorageError.missingVolume }
        }
        var info = stat()
        if lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { throw VMStorageError.invalidWorkspace }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: nil) else { throw VMStorageError.invalidWorkspace }
        return directory.resolvingSymlinksInPath()
    }
    public static func create(in directory: URL, manifest: VMManifest) throws -> URL {
        try manifest.plan.validate(hostMemory: ProcessInfo.processInfo.physicalMemory, hostCPUs: ProcessInfo.processInfo.processorCount)
        let parent = try checkedDirectory(directory)
        guard try availableBytes(at: parent) > manifest.plan.diskBytes + 10_737_418_240 else { throw VMStorageError.notEnoughSpace }
        let machines = parent.appendingPathComponent("Machines", isDirectory: true)
        _ = try checkedDirectory(machines)
        let bundle = machines.appendingPathComponent(manifest.identifier.uuidString + ".schleusevm", isDirectory: true)
        // A unique new bundle; no existing files or disks are overwritten.
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try write(manifest, to: bundle)
        try createRawDisk(at: bundle.appendingPathComponent(diskName), bytes: manifest.plan.diskBytes)
        return bundle
    }
    static func createRawDisk(at url: URL, bytes: UInt64) throws {
        guard bytes > 0, bytes % 512 == 0, bytes <= UInt64(Int64.max) else { throw VMStorageError.invalidResources }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard ftruncate(fd, off_t(bytes)) == 0, fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    public static func requireFile(_ url: URL, maximumBytes: Int64? = nil) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              maximumBytes.map({ info.st_size <= $0 }) ?? true else { throw VMStorageError.invalidWorkspace }
    }
    public static func read(from bundle: URL) throws -> VMManifest {
        let url = bundle.appendingPathComponent(manifestName)
        try requireFile(url, maximumBytes: 65_536)
        let result = try JSONDecoder().decode(VMManifest.self, from: Data(contentsOf: url))
        guard result.schema == 1, result.plan.diskGiB >= 64, result.plan.diskGiB <= 512 else { throw VMStorageError.invalidWorkspace }
        return result
    }
    public static func write(_ manifest: VMManifest, to bundle: URL) throws {
        let url = bundle.appendingPathComponent(manifestName)
        if FileManager.default.fileExists(atPath: url.path) { try requireFile(url, maximumBytes: 65_536) }
        try JSONEncoder().encode(manifest).write(to: url, options: .atomic)
    }
    public static func validateFiles(in bundle: URL, manifest: VMManifest) throws {
        for name in [hardwareName, machineName, auxiliaryName, diskName] { try requireFile(bundle.appendingPathComponent(name)) }
        let values = try bundle.appendingPathComponent(diskName).resourceValues(forKeys: [.fileSizeKey])
        guard UInt64(values.fileSize ?? 0) == manifest.plan.diskBytes else { throw VMStorageError.invalidWorkspace }
    }
}
public enum VMRestoreSource {
    public static func allows(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return host == "apple.com" || host.hasSuffix(".apple.com") || host == "cdn-apple.com" || host.hasSuffix(".cdn-apple.com")
    }
}
/// Held until the VM releases its disk. A second process cannot open it for writing.
public final class VMWorkspaceLease {
    private let fd: Int32
    public init(bundle: URL) throws {
        let descriptor = open(bundle.appendingPathComponent(".machine.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw VMStorageError.invalidWorkspace }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw VMStorageError.busy }
        // Transfer ownership only after all throwing checks. A failed fully
        // initialized class is deinitialized; it must not close this fd twice.
        fd = descriptor
    }
    deinit { flock(fd, LOCK_UN); close(fd) }
}
