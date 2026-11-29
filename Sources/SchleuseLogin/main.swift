import AppKit
import Foundation

// Launch Services reuses an existing app instance instead of creating duplicate menu icons.
let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
guard app.pathExtension == "app", Bundle(url: app)?.bundleIdentifier == "com.vainberg.claude-schleuse.app" else { exit(2) }
let configuration = NSWorkspace.OpenConfiguration()
configuration.activates = false
NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, failure in
    if let failure { fputs(failure.localizedDescription + "\n", stderr); exit(1) }
    exit(0)
}
RunLoop.main.run()
