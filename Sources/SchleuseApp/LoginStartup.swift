import Foundation
import ServiceManagement
import Darwin

enum LoginStartup {
    static let preferenceKey = "launchAtLoginPreference"
    static let migrationKey = "usesMainAppLoginItem"
    private static let oldLabel = "com.vainberg.claude-schleuse.login"

    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled && service.status != .requiresApproval { try service.register() }
        } else if service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
        if !UserDefaults.standard.bool(forKey: migrationKey) {
            try removeLegacyAgent()
            UserDefaults.standard.set(true, forKey: migrationKey)
        }
        UserDefaults.standard.set(enabled, forKey: preferenceKey)
    }

    private static func removeLegacyAgent() throws {
        let oldService = SMAppService.agent(plistName: oldLabel + ".plist")
        if oldService.status == .enabled || oldService.status == .requiresApproval {
            try oldService.unregister()
        }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/" + oldLabel + ".plist")
        if FileManager.default.fileExists(atPath: file.path) {
            let job = "gui/\(getuid())/" + oldLabel
            if try launchctl(["print", job]) == 0 {
                let status = try launchctl(["bootout", job])
                if status != 0, try launchctl(["print", job]) == 0 {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(status))
                }
            }
            try FileManager.default.removeItem(at: file)
        }
    }

    private static func launchctl(_ arguments: [String]) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    }
}
