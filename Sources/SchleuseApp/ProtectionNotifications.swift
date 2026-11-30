import Foundation
@preconcurrency import UserNotifications
import SchleuseCore

private final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}

@MainActor
final class ProtectionNotifications {
    private let presenter = NotificationPresenter()
    init() { UNUserNotificationCenter.current().delegate = presenter }
    private var lastIPBlock: Bool?
    private var ipWarningSent = false
    private var lastVPNBreach: Bool?

    func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
    }

    func observe(_ state: SchleuseState?, enabled: Bool) {
        guard let state else { return }
        defer { lastIPBlock = state.ipGuard?.trafficBlocked; lastVPNBreach = state.isBreached }
        guard enabled else { ipWarningSent = false; return }
        if let ip = state.ipGuard, ip.settings.enabled, ip.trafficBlocked,
           !ipWarningSent, ip.status != .pending {
            ipWarningSent = true
            deliver(id: "schleuse.ip", title: L("Внешний IP не подтверждён"),
                    body: L("Трафик к защищаемым сервисам заблокирован. Проверьте адрес в Claude Schleuse."))
        } else if lastIPBlock == true, state.ipGuard?.status == .matched, state.ipGuard?.trafficBlocked == false {
            deliver(id: "schleuse.ip", title: L("Внешний IP подтверждён"),
                    body: L("Соединения к защищаемым сервисам восстановлены."))
        }
        if state.ipGuard?.trafficBlocked != true { ipWarningSent = false }
        if state.isBreached, lastVPNBreach != true {
            deliver(id: "schleuse.vpn", title: L("Соединение VPN потеряно"), body: L("Прямой трафик к защищаемым сервисам заблокирован."))
        }
    }

    func sendTest() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = L("Уведомления Claude Schleuse включены")
        content.body = L("Здесь появятся предупреждения о блокировке и восстановлении соединений.")
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: "schleuse.test", content: content, trigger: nil))
            for _ in 0..<5 {
                if await center.deliveredNotifications().contains(where: { $0.request.identifier == "schleuse.test" }) { return true }
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch { return false }
        return false
    }

    func workspaceBlocked(enabled: Bool) {
        guard enabled else { return }
        deliver(id: "schleuse.workspace.vpn", title: VML("Интернет среды заблокирован"),
                body: VML("VPN изменился. Переподключите среду в Claude Schleuse."))
    }

    private func deliver(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
