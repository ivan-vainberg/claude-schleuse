import Foundation
import Darwin

/// A user-owned LaunchAgent starts the bundled login helper. Toggling it never needs root.
enum LoginStartup {
    static let preferenceKey = "launchAtLoginPreference"
    static let label = "com.vainberg.claude-schleuse.login"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/" + label + ".plist")
    }
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }
    static func setEnabled(_ enabled: Bool) throws {
        let domain = "gui/\(getuid())"
        _ = try? run(["bootout", domain + "/" + label])
        if !enabled {
            if isEnabled { try FileManager.default.removeItem(at: plistURL) }
            return
        }
        let template = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/" + label + ".plist")
        let data = try Data(contentsOf: template)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let previouslyInstalled = isEnabled
        try data.write(to: plistURL, options: .atomic)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistURL.path)
            try run(["bootstrap", domain, plistURL.path])
        } catch {
            if !previouslyInstalled { try FileManager.default.removeItem(at: plistURL) }
            throw error
        }
    }
    @discardableResult
    private static func run(_ arguments: [String]) throws -> Int32 {
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/bin/launchctl"); task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        let error = Pipe(); task.standardError = error
        try task.run()
        let data = error.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw NSError(domain: "SchleuseLogin", code: Int(task.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
        }
        return task.terminationStatus
    }
}
