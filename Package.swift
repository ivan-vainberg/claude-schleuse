// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClaudeSchleuse",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ClaudeSchleuse", targets: ["SchleuseApp"]),
        .executable(name: "claude-schleuse-daemon", targets: ["SchleuseDaemon"]),
        .executable(name: "claude-schleuse", targets: ["SchleuseCLI"]),
        .executable(name: "claude-schleuse-login", targets: ["SchleuseLogin"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "SchleuseCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "SchleuseDaemon", dependencies: ["SchleuseCore"]),
        .executableTarget(name: "SchleuseCLI", dependencies: ["SchleuseCore"]),
        .executableTarget(name: "SchleuseApp", dependencies: ["SchleuseCore"]),
        .executableTarget(name: "SchleuseLogin"),
        .testTarget(name: "SchleuseTests", dependencies: ["SchleuseCore", "CSQLite"])
    ]
)
