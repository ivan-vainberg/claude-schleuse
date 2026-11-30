import Foundation
import Darwin

/// Boot opt-in is separate from restoring a helper crash within the same boot.
public enum GuardStartupPolicy {
    public static var bootID: String? {
        var length = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &length, nil, 0) == 0, length > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &length, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public static func shouldRestore(enableAtBoot: Bool, marker: Data?, currentBootID: String?, legacyRulesPresent: Bool) -> Bool {
        if enableAtBoot { return true }
        guard let marker else { return false }
        // Upgrade an older helper only while its actual kernel rules are still present.
        if marker.isEmpty { return legacyRulesPresent }
        guard let currentBootID, !currentBootID.isEmpty,
              let stored = String(data: marker, encoding: .utf8) else { return false }
        return stored == currentBootID
    }
}
