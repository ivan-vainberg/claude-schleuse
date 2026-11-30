import Foundation
import SchleuseCore
import Darwin

let argument = CommandLine.arguments.dropFirst().first ?? "status"
if argument == "management-identity" {
    guard CommandLine.arguments.count == 3,
          let identity = ManagementCodeIdentity.application(at: URL(fileURLWithPath: CommandLine.arguments[2])) else {
        fputs("Cannot inspect the signed management application.\n", stderr); exit(2)
    }
    let policy = ManagementClientPolicy(identifier: identity.identifier, cdHash: identity.cdHash)
    guard identity.matches(policy) else {
        fputs("Management application needs a hardened signature without unsafe entitlements.\n", stderr); exit(2)
    }
    let data = try JSONEncoder().encode(policy)
    print(String(decoding: data, as: UTF8.self)); exit(0)
}
if argument == "rules-preview" {
    print(PFController.shared.generateRules(targetIPs: TargetDomains.staticCIDRs(for: ["Claude"])))
    exit(0)
}
if argument == "status" && !SchleuseClient.isDaemonInstalled {
    print("{\"installed\":false,\"protected\":false}")
    exit(0)
}
let command: IPCCommand
switch argument {
case "ping": command = .ping
case "test-ip-gate": command = .testIPGate
case "status": command = .status
case "enable": command = .enableGuard
case "disable": command = .disableGuard
case "test": command = .selfTest
case "boot-on": command = .setBootProtection(enabled: true)
case "boot-off": command = .setBootProtection(enabled: false)
case "resume": command = .resume
case "freeze": command = .freeze
case "polza-direct": command = .configure(services: nil, autoFreeze: nil, customVPNEndpoint: nil, polzaDirect: true)
case "polza-vpn": command = .configure(services: nil, autoFreeze: nil, customVPNEndpoint: nil, polzaDirect: false)
case "configure-claude": command = .configure(services: ["Claude"], autoFreeze: true, customVPNEndpoint: nil)
default:
    fputs("Commands: status, enable, disable, test, boot-on, boot-off, resume, freeze, configure-claude, polza-direct, polza-vpn, rules-preview\n", stderr)
    exit(2)
}
if !command.isReadOnly, geteuid() != 0 {
    fputs("Изменять защиту можно только из установленного Claude Schleuse или с правами администратора.\n", stderr)
    exit(3)
}
guard let response = SchleuseClient.send(command, timeout: argument == "ping" ? 2 : 30) else {
    fputs("Служба защиты не отвечает.\n", stderr)
    exit(1)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
if let data = try? encoder.encode(response), let text = String(data: data, encoding: .utf8) { print(text) }
exit(response.success ? 0 : 1)
