import Foundation
import Darwin
import Testing
@testable import SchleuseCore

private let managementPin = String(repeating: "a", count: 40)
private var trustedGUI: ManagementCodeIdentity {
    .init(identifier: ManagementClientPolicy.identifier, cdHash: managementPin, hardenedRuntime: true, unsafeEntitlements: false,
          executablePath: ManagementClientPolicy.executablePath)
}
private var managementPolicy: ManagementClientPolicy { .init(cdHash: managementPin) }

@Test func olderHelpersNeverAdvertisePinnedManagementSupport() throws {
    var state = SchleuseState()
    #expect(state.managementAuthorizationVersion == nil)
    state.managementAuthorizationVersion = 1
    let restored = try JSONDecoder().decode(SchleuseState.self, from: JSONEncoder().encode(state))
    #expect(restored.managementAuthorizationVersion == 1)
}

@Test func automationQuitCannotUseTrustedGUIToDisableTheFirewall() {
    let activeIdle = SchleuseState(isGuardActive: true)
    #expect(ExitBehavior.disableWhenIdle.decision(state: activeIdle) == .disableIfIdle)
    #expect(ExitBehavior.disableWhenIdle.decision(state: activeIdle, externalQuitRequest: true) == .keep)
    #expect(ExitBehavior.disableWhenIdle.decision(state: nil, externalQuitRequest: true) == .keep)
}

@Test func consoleUIDAloneNeverAuthorizesManagement() {
    #expect(!ManagementAuthorization.allows(uid: 501, consoleUID: 501, policy: managementPolicy, identity: nil))
    #expect(!ManagementAuthorization.allows(uid: 501, consoleUID: 501, policy: nil, identity: trustedGUI))
    #expect(!ManagementAuthorization.allows(uid: nil, consoleUID: 501, policy: managementPolicy, identity: trustedGUI))
}

@Test func rootMaintenanceWorksWithoutDependingOnGUIOrPolicy() {
    #expect(ManagementAuthorization.allows(uid: 0, consoleUID: nil, policy: nil, identity: nil))
}

@Test func GUIRequiresExactPinActiveUserAndSafeRuntime() {
    #expect(ManagementAuthorization.allows(uid: 501, consoleUID: 501, policy: managementPolicy, identity: trustedGUI))
    #expect(!ManagementAuthorization.allows(uid: 502, consoleUID: 501, policy: managementPolicy, identity: trustedGUI))
    #expect(!ManagementAuthorization.allows(uid: 501, consoleUID: nil, policy: managementPolicy, identity: trustedGUI))
    #expect(!ManagementAuthorization.allows(uid: 501, consoleUID: 0, policy: managementPolicy, identity: trustedGUI))
    let copiedGUI = ManagementCodeIdentity(identifier: trustedGUI.identifier, cdHash: trustedGUI.cdHash,
        hardenedRuntime: true, unsafeEntitlements: false, executablePath: "/private/tmp/ClaudeSchleuse")
    #expect(copiedGUI.matches(managementPolicy))
    #expect(!ManagementAuthorization.allows(uid: 501, consoleUID: 501, policy: managementPolicy, identity: copiedGUI))
    for identity in [
        ManagementCodeIdentity(identifier: ManagementClientPolicy.identifier, cdHash: String(repeating: "b", count: 40), hardenedRuntime: true, unsafeEntitlements: false),
        ManagementCodeIdentity(identifier: "claude-schleuse", cdHash: managementPin, hardenedRuntime: true, unsafeEntitlements: false),
        ManagementCodeIdentity(identifier: ManagementClientPolicy.identifier, cdHash: managementPin, hardenedRuntime: false, unsafeEntitlements: false),
        ManagementCodeIdentity(identifier: ManagementClientPolicy.identifier, cdHash: managementPin, hardenedRuntime: true, unsafeEntitlements: true)
    ] { #expect(!identity.matches(managementPolicy)) }
}

@Test func managementPolicyRejectsMalformedAndFuturePins() throws {
    for hash in ["", "a", String(repeating: "A", count: 40), String(repeating: "g", count: 40), managementPin + "\n"] {
        #expect(!ManagementClientPolicy(cdHash: hash).isValid)
    }
    #expect(!ManagementClientPolicy(version: 2, cdHash: managementPin).isValid)
    #expect(!ManagementClientPolicy(identifier: "com.attacker.spoof", cdHash: managementPin).isValid)
    #expect(ManagementClientPolicy(cdHash: String(repeating: "b", count: 64)).isValid)
    #expect(try JSONDecoder().decode(ManagementClientPolicy.self, from: JSONEncoder().encode(managementPolicy)) == managementPolicy)
}

@Test func missingUserOwnedAndSymlinkPoliciesNeverEnableFallback() throws {
    let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("schleuse-policy-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let file = temp.appendingPathComponent("policy.json")
    #expect(ManagementClientPolicy.loadRootOwned(at: file.path) == nil)
    try JSONEncoder().encode(managementPolicy).write(to: file)
    #expect(ManagementClientPolicy.loadRootOwned(at: file.path) == nil)
    let link = temp.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(ManagementClientPolicy.loadRootOwned(at: link.path) == nil)
    #expect(ManagementClientPolicy.loadRootOwned(at: temp.appendingPathComponent("../policy.json").path) == nil)
}

@Test func arbitrarySocketCannotAcquireManagementIdentity() {
    #expect(ManagementCodeIdentity.socketPeer(-1) == nil)
    #expect(!ManagementAuthorization.allows(socket: -1, consoleUID: getuid()))
}

@Test func connectedUnhardenedTestProcessCannotImpersonateGUI() {
    var sockets = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { Issue.record("socketpair failed"); return }
    defer { close(sockets[0]); close(sockets[1]) }
    guard getuid() != 0 else { return } // Ordinary CI deliberately runs these tests without root.
    let identity = ManagementCodeIdentity.socketPeer(sockets[0])
    #expect(identity?.matches(managementPolicy) != true)
    #expect(!ManagementAuthorization.allows(socket: sockets[0], consoleUID: getuid()))
}

@Test func realSignedSocketPeerMatchesOnlyItsInstalledBuildPin() throws {
    let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("schleuse-peer-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("peer.c")
    let binary = folder.appendingPathComponent("peer")
    // The fixture connects only to the test namespace. It never sends a daemon
    // command and cannot act as a command-line management proxy.
    try """
    #include <sys/socket.h>
    #include <sys/un.h>
    #include <string.h>
    #include <unistd.h>
    int main(int argc, char **argv) {
        const char *prefix = "/private/tmp/schleuse-test-auth-";
        if (argc != 2 || strncmp(argv[1], prefix, strlen(prefix)) != 0) return 2;
        struct sockaddr_un a = {0}; a.sun_family = AF_UNIX;
        if (strlen(argv[1]) >= sizeof(a.sun_path)) return 3;
        strcpy(a.sun_path, argv[1]);
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0 || connect(fd, (struct sockaddr *)&a, sizeof(a)) != 0) return 4;
        char c = 'x'; write(fd, &c, 1); read(fd, &c, 1); close(fd); return 0;
    }
    """.write(to: source, atomically: true, encoding: .utf8)
    func execute(_ path: String, _ arguments: [String]) throws {
        let task = Process(); task.executableURL = URL(fileURLWithPath: path); task.arguments = arguments
        let errors = Pipe(); task.standardError = errors
        try task.run(); task.waitUntilExit()
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(task.terminationStatus == 0, "\(path): \(detail)")
    }
    try execute("/usr/bin/xcrun", ["clang", source.path, "-o", binary.path])
    try execute("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--identifier", ManagementClientPolicy.identifier, binary.path])
    guard let expected = ManagementCodeIdentity.application(at: binary) else { Issue.record("Cannot inspect signed fixture"); return }
    let pin = ManagementClientPolicy(cdHash: expected.cdHash)
    #expect(expected.matches(pin))

    let socketPath = "/private/tmp/schleuse-test-auth-" + UUID().uuidString + ".sock"
    let listener = SchleuseSocketConfig.open(path: socketPath, bindInstead: true)
    guard listener >= 0 else { Issue.record("Cannot bind test socket"); return }
    defer { close(listener); unlink(socketPath) }
    #expect(fcntl(listener, F_GETFD) & FD_CLOEXEC != 0)
    guard listen(listener, 1) == 0 else { Issue.record("Cannot listen"); return }
    let client = Process(); client.executableURL = binary; client.arguments = [socketPath]
    try client.run()
    defer { if client.isRunning { client.terminate(); client.waitUntilExit() } }
    var event = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
    guard poll(&event, 1, 10_000) > 0 else { Issue.record("Signed fixture did not connect"); return }
    let connection = accept(listener, nil, nil)
    guard connection >= 0 else { Issue.record("Cannot accept fixture"); return }
    defer { close(connection) }
    guard let identity = ManagementCodeIdentity.socketPeer(connection) else { Issue.record("Cannot verify live audit-token peer"); return }
    #expect(identity.matches(pin))
    #expect(identity.executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        == binary.resolvingSymlinksInPath().path)
    if getuid() != 0 {
        #expect(!ManagementAuthorization.allows(uid: getuid(), consoleUID: getuid(), policy: pin, identity: identity))
    }
    #expect(!identity.matches(.init(cdHash: String(repeating: "0", count: 40))))
    var release: UInt8 = 1
    _ = write(connection, &release, 1)
    client.waitUntilExit()
    #expect(client.terminationStatus == 0)
}
