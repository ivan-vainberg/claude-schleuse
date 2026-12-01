import Foundation
import Darwin
import Security

/// A root-installed pin for this exact GUI build. Bundle names and a console UID
/// alone are not an authority to change the firewall.
public struct ManagementClientPolicy: Codable, Sendable, Equatable {
    public static let path = SchleuseSocketConfig.supportDirectory + "/management-client.json"
    public static let identifier = "com.vainberg.claude-schleuse.app"
    public static let executablePath = "/Applications/Claude Schleuse.app/Contents/MacOS/ClaudeSchleuse"
    public let version: Int
    public let identifier: String
    public let cdHash: String

    public init(version: Int = 1, identifier: String = Self.identifier, cdHash: String) {
        self.version = version; self.identifier = identifier; self.cdHash = cdHash
    }

    public var isValid: Bool {
        version == 1 && identifier == Self.identifier && [40, 64].contains(cdHash.utf8.count)
            && cdHash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Traverse from / with openat, retaining each directory descriptor while
    /// opening the next. No symlink or user-writable ancestor may supply the pin.
    public static func loadRootOwned(at path: String = Self.path) -> Self? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last, !parts.contains(".."), !parts.contains(".") else { return nil }
        var directory = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for part in parts.dropLast() {
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            var metadata = stat()
            guard fstat(next, &metadata) == 0, metadata.st_uid == 0,
                  metadata.st_mode & 0o022 == 0 else { close(next); return nil }
            close(directory); directory = next
        }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_uid == 0, metadata.st_mode & 0o022 == 0,
              metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size > 0, metadata.st_size <= 4096 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4097)
        var count = 0
        while count < bytes.count {
            let capacity = bytes.count - count
            let amount = bytes.withUnsafeMutableBytes { raw in
                read(fd, raw.baseAddress!.advanced(by: count), capacity)
            }
            if amount == 0 { break }
            if amount < 0 { if errno == EINTR { continue }; return nil }
            count += amount
        }
        guard count <= 4096,
              let policy = try? JSONDecoder().decode(Self.self, from: Data(bytes.prefix(count))), policy.isValid else { return nil }
        return policy
    }
}

public struct ManagementCodeIdentity: Sendable, Equatable {
    public let identifier: String
    public let cdHash: String
    public let hardenedRuntime: Bool
    public let unsafeEntitlements: Bool
    public let executablePath: String?

    public init(identifier: String, cdHash: String, hardenedRuntime: Bool, unsafeEntitlements: Bool, executablePath: String? = nil) {
        self.identifier = identifier; self.cdHash = cdHash
        self.hardenedRuntime = hardenedRuntime; self.unsafeEntitlements = unsafeEntitlements
        self.executablePath = executablePath
    }

    public func matches(_ policy: ManagementClientPolicy) -> Bool {
        policy.isValid && identifier == policy.identifier && cdHash == policy.cdHash
            && hardenedRuntime && !unsafeEntitlements
    }

    private static func extract(_ info: CFDictionary) -> Self? {
        let values = info as NSDictionary
        guard let identifier = values[kSecCodeInfoIdentifier] as? String,
              let hash = values[kSecCodeInfoUnique] as? Data,
              let flags = values[kSecCodeInfoFlags] as? NSNumber else { return nil }
        let entitlements = values[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]
        let unsafe = ["com.apple.security.get-task-allow", "com.apple.security.cs.allow-dyld-environment-variables",
                      "com.apple.security.cs.disable-library-validation", "com.apple.security.cs.allow-unsigned-executable-memory",
                      "com.apple.security.cs.allow-jit", "com.apple.security.cs.disable-executable-page-protection"]
            .contains { (entitlements[$0] as? Bool) == true }
        return Self(identifier: identifier, cdHash: hash.map { String(format: "%02x", $0) }.joined(),
                    hardenedRuntime: flags.uint32Value & SecCodeSignatureFlags.runtime.rawValue != 0, unsafeEntitlements: unsafe,
                    executablePath: (values[kSecCodeInfoMainExecutable] as? URL)?.standardizedFileURL.path)
    }

    /// For the installer only: inspect a verified application without launching it.
    public static func application(at url: URL) -> Self? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info else { return nil }
        return extract(info)
    }

    /// Bind code verification to the kernel-supplied audit token, not a reusable PID.
    public static func socketPeer(_ fd: Int32) -> Self? {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == socklen_t(MemoryLayout<audit_token_t>.size) else { return nil }
        let data = withUnsafeBytes(of: token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: data] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess else { return nil }
        var info: CFDictionary?
        // This API accepts dynamic SecCode objects but its Swift import still
        // requires SecStaticCode. Preserve the dynamic object for status checks.
        // Apple DTS: https://developer.apple.com/forums/thread/825834
        let signingCode = unsafeBitCast(code, to: SecStaticCode.self)
        guard SecCodeCopySigningInformation(signingCode, SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation), &info) == errSecSuccess,
              let info else { return nil }
        guard let status = (info as NSDictionary)[kSecCodeInfoStatus] as? NSNumber,
              status.uint32Value & SecCodeStatus.valid.rawValue != 0,
              status.uint32Value & SecCodeStatus.debugged.rawValue == 0 else { return nil }
        return extract(info)
    }
}

public enum ManagementAuthorization {
    public static func allows(uid: uid_t?, consoleUID: uid_t?, policy: ManagementClientPolicy?, identity: ManagementCodeIdentity?) -> Bool {
        guard let uid else { return false }
        if uid == 0 { return true } // Root maintenance already requires OS authorization.
        guard let consoleUID, consoleUID != 0, uid == consoleUID, let policy, let identity else { return false }
        return identity.executablePath == ManagementClientPolicy.executablePath && identity.matches(policy)
    }

    public static func allows(socket fd: Int32, consoleUID: uid_t?) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return false }
        if uid == 0 { return true }
        guard let consoleUID, uid == consoleUID, let policy = ManagementClientPolicy.loadRootOwned() else { return false }
        return allows(uid: uid, consoleUID: consoleUID, policy: policy, identity: ManagementCodeIdentity.socketPeer(fd))
    }
}
