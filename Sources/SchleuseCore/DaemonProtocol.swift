import Foundation
import Darwin

public struct SchleuseState: Codable, Sendable {
    public var googleFilteringMode: GoogleFilteringMode? = nil
    public var googleDNSFallback: Bool? = nil
    /// The user wants the guard on (persisted across daemon restarts).
    public var browserProtection: BrowserProtectionSettings? = nil
    public var ipGuard: IPGuardState? = nil
    public var helperVersion: String? = nil
    /// nil means the helper predates pinned GUI management authorization.
    public var managementAuthorizationVersion: Int? = nil
    public var supportedServices: [String]? = nil
    public var isGuardActive: Bool
    public var isPaused: Bool
    public var pauseRemainingSeconds: Int
    public var currentInterface: String
    public var isVPN: Bool
    public var tunnelMode: TunnelMode
    /// The tunnel dropped while the guard was on and has not come back yet.
    public var isBreached: Bool
    public var frozenPIDs: [Int32]
    public var protectedProcesses: [ProcessInfoItem]
    public var preventedLeakCount: Int
    /// Rules actually present in the kernel anchor.
    public var pfRuleCount: Int
    public var pfAttachMode: PFAttachMode
    /// Result of the last end-to-end probe: nil = not run, true = direct traffic was refused.
    public var leakProbePassed: Bool?
    public var lastBreachTime: Date?
    public var enabledServices: [String]
    public var autoFreeze: Bool
    /// nil means the installed helper predates the explicit boot setting.
    public var enableAtBoot: Bool?
    /// nil identifies a helper predating the Polza routing setting.
    public var polzaDirect: Bool?
    public var directDomains: [String]?
    public var additionalVPNHosts: [String]?
    /// Host of the user-supplied VPN server (never the full link: links carry credentials).
    public var customVPNEndpoint: String?
    /// Addresses currently allow-listed as VPN servers (auto-detected host routes plus the user's server).
    public var vpnEndpointIPs: [String]
    public var lastError: String?

    public init(
        isGuardActive: Bool = false,
        isPaused: Bool = false,
        pauseRemainingSeconds: Int = 0,
        currentInterface: String = "unknown",
        isVPN: Bool = false,
        tunnelMode: TunnelMode = .none,
        isBreached: Bool = false,
        frozenPIDs: [Int32] = [],
        protectedProcesses: [ProcessInfoItem] = [],
        preventedLeakCount: Int = 0,
        pfRuleCount: Int = 0,
        pfAttachMode: PFAttachMode = .none,
        leakProbePassed: Bool? = nil,
        lastBreachTime: Date? = nil,
        enabledServices: [String] = TargetDomains.defaultEnabledServices,
        autoFreeze: Bool = true,
        enableAtBoot: Bool? = nil,
        polzaDirect: Bool? = nil,
        directDomains: [String]? = nil,
        additionalVPNHosts: [String]? = nil,
        customVPNEndpoint: String? = nil,
        vpnEndpointIPs: [String] = [],
        lastError: String? = nil
    ) {
        self.isGuardActive = isGuardActive
        self.isPaused = isPaused
        self.pauseRemainingSeconds = pauseRemainingSeconds
        self.currentInterface = currentInterface
        self.isVPN = isVPN
        self.tunnelMode = tunnelMode
        self.isBreached = isBreached
        self.frozenPIDs = frozenPIDs
        self.protectedProcesses = protectedProcesses
        self.preventedLeakCount = preventedLeakCount
        self.pfRuleCount = pfRuleCount
        self.pfAttachMode = pfAttachMode
        self.leakProbePassed = leakProbePassed
        self.lastBreachTime = lastBreachTime
        self.enabledServices = enabledServices
        self.autoFreeze = autoFreeze
        self.enableAtBoot = enableAtBoot
        self.polzaDirect = polzaDirect
        self.directDomains = directDomains
        self.additionalVPNHosts = additionalVPNHosts
        self.customVPNEndpoint = customVPNEndpoint
        self.vpnEndpointIPs = vpnEndpointIPs
        self.lastError = lastError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        googleFilteringMode = try c.decodeIfPresent(GoogleFilteringMode.self, forKey: .googleFilteringMode)
        googleDNSFallback = try c.decodeIfPresent(Bool.self, forKey: .googleDNSFallback)
        browserProtection = try c.decodeIfPresent(BrowserProtectionSettings.self, forKey: .browserProtection)
        ipGuard = try c.decodeIfPresent(IPGuardState.self, forKey: .ipGuard)
        helperVersion = try c.decodeIfPresent(String.self, forKey: .helperVersion)
        managementAuthorizationVersion = try c.decodeIfPresent(Int.self, forKey: .managementAuthorizationVersion)
        supportedServices = try c.decodeIfPresent([String].self, forKey: .supportedServices)
        isGuardActive = try c.decodeIfPresent(Bool.self, forKey: .isGuardActive) ?? false
        isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        pauseRemainingSeconds = try c.decodeIfPresent(Int.self, forKey: .pauseRemainingSeconds) ?? 0
        currentInterface = try c.decodeIfPresent(String.self, forKey: .currentInterface) ?? "unknown"
        isVPN = try c.decodeIfPresent(Bool.self, forKey: .isVPN) ?? false
        tunnelMode = try c.decodeIfPresent(TunnelMode.self, forKey: .tunnelMode) ?? .none
        isBreached = try c.decodeIfPresent(Bool.self, forKey: .isBreached) ?? false
        frozenPIDs = try c.decodeIfPresent([Int32].self, forKey: .frozenPIDs) ?? []
        protectedProcesses = try c.decodeIfPresent([ProcessInfoItem].self, forKey: .protectedProcesses) ?? []
        preventedLeakCount = try c.decodeIfPresent(Int.self, forKey: .preventedLeakCount) ?? 0
        pfRuleCount = try c.decodeIfPresent(Int.self, forKey: .pfRuleCount) ?? 0
        pfAttachMode = try c.decodeIfPresent(PFAttachMode.self, forKey: .pfAttachMode) ?? .none
        leakProbePassed = try c.decodeIfPresent(Bool.self, forKey: .leakProbePassed)
        lastBreachTime = try c.decodeIfPresent(Date.self, forKey: .lastBreachTime)
        enabledServices = try c.decodeIfPresent([String].self, forKey: .enabledServices) ?? TargetDomains.defaultEnabledServices
        autoFreeze = try c.decodeIfPresent(Bool.self, forKey: .autoFreeze) ?? true
        enableAtBoot = try c.decodeIfPresent(Bool.self, forKey: .enableAtBoot)
        polzaDirect = try c.decodeIfPresent(Bool.self, forKey: .polzaDirect)
        directDomains = try c.decodeIfPresent([String].self, forKey: .directDomains)
        additionalVPNHosts = try c.decodeIfPresent([String].self, forKey: .additionalVPNHosts)
        customVPNEndpoint = try c.decodeIfPresent(String.self, forKey: .customVPNEndpoint)
        vpnEndpointIPs = try c.decodeIfPresent([String].self, forKey: .vpnEndpointIPs) ?? []
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
    }

    /// The firewall is really filtering right now.
    public var isFirewallLive: Bool { isGuardActive && !isPaused && pfRuleCount > 0 && pfAttachMode != .none }
}

public enum IPCCommand: Codable, Sendable {
    case ping
    case status
    case enableGuard
    case disableGuard
    /// Quit-time check and disable are serialized in the helper; refuses while any protected app runs.
    case disableIfIdle
    case pause(seconds: Int)
    case unpause
    case freeze
    case resume
    case selfTest
    /// Zeroes the "VPN drops caught" counter.
    case resetStats
    /// nil leaves a setting unchanged.
    case configure(services: [String]?, autoFreeze: Bool?, customVPNEndpoint: String?, polzaDirect: Bool? = nil)
    case routing(directDomains: [String], additionalVPNHosts: [String])
    case setBootProtection(enabled: Bool)
    case configureIPGuard(settings: IPGuardSettings)
    case checkExternalIP
    case configureBrowserProtection(settings: BrowserProtectionSettings)
    case configureGoogleFiltering(mode: GoogleFilteringMode)
    case testIPGate

    /// Commands that only read state and may be sent by any local user.
    public var isReadOnly: Bool {
        switch self {
        case .ping, .status: return true
        default: return false
        }
    }
}

public struct IPCResponse: Codable, Sendable {
    public let success: Bool
    public let message: String
    public let state: SchleuseState?

    public init(success: Bool, message: String, state: SchleuseState? = nil) {
        self.success = success
        self.message = message
        self.state = state
    }
}

public struct SchleuseSocketConfig {
    /// Root-owned directory: unlike /tmp, nobody else can replace or remove the socket.
    public static let standardSocketPath = "/var/run/claude-schleuse.sock"
    public static let managedSocketPath = "/var/run/claude-schleuse.managed.sock"
    public static let managedRunningMarkerPath = "/var/run/claude-schleuse.managed.pid"
    public static let bundledLaunchdPlistPath = "/Library/LaunchDaemons/com.vainberg.claude-schleuse.network-guard.plist"
    public static let previousManagedPlistPath = "/Library/LaunchDaemons/com.vainberg.claude-schleuse.guard.plist"
    public static let frozenStatePath = "/var/run/claude-schleuse.frozen"
    /// Exists only while the daemon process is alive. Clients look at it instead of connecting,
    /// because a connection makes launchd start the daemon.
    public static var runningMarkerPath: String {
        ProcessInfo.processInfo.environment["SCHLEUSE_MANAGED"] == "1"
            ? managedRunningMarkerPath : "/var/run/claude-schleuse.pid"
    }
    /// Persistent opt-in marker. The root service restores enabled protection at boot.
    /// This is not a claim that rules exist before launchd has started the service.
    public static let guardMarkerPath = "/Library/Application Support/Claude Schleuse/guard.enabled"
    public static let launchdPlistPath = "/Library/LaunchDaemons/com.vainberg.claude-schleuse.plist"
    public static let supportDirectory = "/Library/Application Support/Claude Schleuse"
    public static var configPath: String { supportDirectory + "/config.json" }
    public static var activeSocketPath: String {
        if ProcessInfo.processInfo.environment["SCHLEUSE_MANAGED"] == "1"
            || FileManager.default.fileExists(atPath: managedSocketPath) { return managedSocketPath }
        return standardSocketPath
    }

    static func address(for path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { tuple in
            tuple.withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
                _ = path.withCString { strncpy(dst, $0, capacity - 1) }
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    /// Creates a unix stream socket and binds or connects it to `path`. Returns -1 on failure.
    public static func open(path: String = activeSocketPath, bindInstead: Bool = false) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { close(fd); return -1 }
        var addr = address(for: path)
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bindInstead ? Darwin.bind(fd, $0, len) : Darwin.connect(fd, $0, len) }
        }
        if rc != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    public static func setTimeouts(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }
}

/// Client side of the daemon protocol, shared by the CLI and the app.
public enum SchleuseClient {
    /// Sends one command and waits for the reply. Returns nil when the daemon is not reachable.
    /// Blocking: call it off the main thread.
    public static func send(_ command: IPCCommand, timeout: Int = 30, socketPath: String? = nil) -> IPCResponse? {
        // One retry covers the instant when an idle daemon is exiting just as we connect:
        // launchd starts a fresh one for the second attempt.
        if let response = sendOnce(command, timeout: timeout, path: socketPath ?? SchleuseSocketConfig.activeSocketPath) { return response }
        usleep(300_000)
        return sendOnce(command, timeout: timeout, path: socketPath ?? SchleuseSocketConfig.activeSocketPath)
    }

    /// Something is (or should be) running: a live daemon, or a guard left on by a daemon that died.
    /// Only then is it worth connecting just to read the status.
    public static var hasLiveState: Bool {
        isDaemonAwake || FileManager.default.fileExists(atPath: SchleuseSocketConfig.guardMarkerPath)
    }

    private static func sendOnce(_ command: IPCCommand, timeout: Int, path: String) -> IPCResponse? {
        let fd = SchleuseSocketConfig.open(path: path)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        SchleuseSocketConfig.setTimeouts(fd, seconds: timeout)

        guard let request = try? JSONEncoder().encode(command), SchleuseSocketConfig.writeAll(fd, request) else { return nil }
        shutdown(fd, SHUT_WR)

        // The reply can be larger than one read (long process lists), so read until the daemon closes.
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            reply.append(contentsOf: buffer[0..<n])
        }
        return try? JSONDecoder().decode(IPCResponse.self, from: reply)
    }

    /// The daemon is installed (launchd holds its socket), whether or not a process is running.
    public static var isDaemonInstalled: Bool {
        FileManager.default.fileExists(atPath: SchleuseSocketConfig.managedSocketPath)
            || (FileManager.default.fileExists(atPath: SchleuseSocketConfig.launchdPlistPath)
                && FileManager.default.fileExists(atPath: SchleuseSocketConfig.standardSocketPath))
    }

    /// A daemon process is alive right now. Checked without connecting, so it never wakes the daemon.
    public static var isDaemonAwake: Bool {
        let marker = SchleuseSocketConfig.activeSocketPath == SchleuseSocketConfig.managedSocketPath
            ? SchleuseSocketConfig.managedRunningMarkerPath : "/var/run/claude-schleuse.pid"
        guard let text = try? String(contentsOfFile: marker, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }
}
