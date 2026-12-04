import AppKit
import Darwin
import Foundation
import SwiftUI

private struct HostForwarding {
    let ipv4 = read("net.inet.ip.forwarding")
    let ipv6 = read("net.inet6.ip6.forwarding")

    private static func read(_ name: String) -> Bool? {
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value != 0
    }

    func matches(_ enabled: Bool) -> Bool { ipv4 == enabled && ipv6 == enabled }

    static func apply(_ enabled: Bool) throws {
        let value = enabled ? "1" : "0"
        // Restore the original IPv4 setting if the IPv6 write fails.
        let command = """
        set -e
        old=$(/usr/sbin/sysctl -n net.inet.ip.forwarding)
        /usr/sbin/sysctl -w net.inet.ip.forwarding=\(value)
        /usr/sbin/sysctl -w net.inet6.ip6.forwarding=\(value) || { /usr/sbin/sysctl -w net.inet.ip.forwarding=$old; exit 1; }
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", """
        try
            do shell script "\(command)" with administrator privileges
        on error number -128
            return "cancelled"
        end try
        """]
        let result = Pipe()
        task.standardOutput = result
        task.standardError = FileHandle.nullDevice
        try task.run()
        let output = result.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "cancelled" { return }
        guard task.terminationStatus == 0, HostForwarding().matches(enabled) else {
            throw NSError(domain: "HostForwarding", code: 1)
        }
    }
}

struct HostForwardingControls: View {
    @ObservedObject var model: GuardModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 3)) { _ in
            let current = HostForwarding()
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(L("Переадресация IP на Mac")) {
                    Text("IPv4 \(label(current.ipv4)) · IPv6 \(label(current.ipv6))")
                }
                if current.ipv4 == true || current.ipv6 == true {
                    Label(L("Переадресация включена. Выключите её для работы шлюза UTM."), systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                HStack {
                    action(true, current: current)
                    action(false, current: current)
                    if model.changingHostForwarding { ProgressView().controlSize(.small) }
                }
                .disabled(current.ipv4 == nil || current.ipv6 == nil || model.changingHostForwarding)
            }
        }
    }

    private func label(_ value: Bool?) -> String {
        guard let value else { return L("Неизвестно") }
        return L(value ? "Вкл." : "Выкл.")
    }

    private func action(_ enabled: Bool, current: HostForwarding) -> some View {
        Button(L(enabled ? "Включить" : "Выключить")) {
            let alert = NSAlert()
            alert.messageText = L(enabled ? "Включить переадресацию на Mac?" : "Выключить переадресацию на Mac?")
            alert.informativeText = L(enabled
                ? "Mac сможет пересылать пакеты IPv4 и IPv6. Защитный шлюз UTM закроется, и эта ВМ потеряет доступ в интернет через него."
                : "Шлюз UTM проверит VPN и защиту Mac перед подключением. Раздача интернета и другие ВМ с NAT могут потерять связь. Для работы этой ВМ оставьте переадресацию выключенной.")
            alert.addButton(withTitle: L("Отмена")).keyEquivalent = "\r"
            alert.addButton(withTitle: L(enabled ? "Включить" : "Выключить"))
            if alert.runModal() == .alertSecondButtonReturn { apply(enabled) }
        }
        .disabled(current.matches(enabled))
    }

    @MainActor private func apply(_ enabled: Bool) {
        guard !model.changingHostForwarding else { return }
        model.changingHostForwarding = true
        model.utmWorkspaceError = nil
        Task {
            defer { model.changingHostForwarding = false }
            do { try await Task.detached { try HostForwarding.apply(enabled) }.value }
            catch { model.utmWorkspaceError = L("Не удалось изменить переадресацию. Проверьте состояние IPv4 и IPv6.") }
        }
    }
}
