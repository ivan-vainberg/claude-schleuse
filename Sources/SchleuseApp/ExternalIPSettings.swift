import ServiceManagement
import AppKit
import Foundation
import SwiftUI
import SchleuseCore

extension Notification.Name {
    static let schleuseLanguageChanged = Notification.Name("schleuseLanguageChanged")
    static let schleuseShowAbout = Notification.Name("schleuseShowAbout")
}

@MainActor
struct LaunchApplication: Identifiable {
    let id: String
    let service: String
    let name: String
    let paths: [String]
    var path: String? {
        var candidates = paths + paths.map { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").appendingPathComponent(URL(fileURLWithPath: $0).lastPathComponent).path }
        if id == "Codex", let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") { candidates.insert(resolved.path, at: 0) }
        return candidates.first { candidate in
            guard FileManager.default.fileExists(atPath: candidate) else { return false }
            let bundleID = Bundle(url: URL(fileURLWithPath: candidate))?.bundleIdentifier
            if id == "ChatGPT" { return bundleID != "com.openai.codex" }
            if id == "Codex" { return bundleID == "com.openai.codex" || URL(fileURLWithPath: candidate).lastPathComponent == "Codex.app" }
            return true
        }
    }
    static let all: [Self] = [
        .init(id: "Claude", service: "Claude", name: "Claude", paths: ["/Applications/Claude.app"]),
        .init(id: "Cursor", service: "Cursor", name: "Cursor", paths: ["/Applications/Cursor.app"]),
        .init(id: "ChatGPT", service: "ChatGPT", name: "ChatGPT", paths: ["/Applications/ChatGPT.app"]),
        .init(id: "Codex", service: "Codex", name: "Codex", paths: ["/Applications/Codex.app"]),
        .init(id: "Antigravity", service: "Antigravity", name: "Antigravity", paths: ["/Applications/Antigravity.app", "/Applications/Antigravity IDE.app"]),
        .init(id: "Gemini", service: "Gemini", name: "Gemini", paths: ["/Applications/Gemini.app"]),
        .init(id: "Copilot", service: "Copilot", name: "GitHub Copilot", paths: ["/Applications/GitHub Copilot.app", "/Applications/GitHub Copilot for Xcode.app"]),
        .init(id: "Perplexity", service: "Other", name: "Perplexity", paths: ["/Applications/Perplexity.app"])
    ]
}

@MainActor
extension GuardModel {
    var launchApplications: [LaunchApplication] { LaunchApplication.all.filter { $0.path != nil } }
    var launchTarget: LaunchApplication { LaunchApplication.all.first { $0.id == selectedApplication } ?? LaunchApplication.all.first { $0.id == "Claude" }! }
    var browserProtectionEnabled: Bool { state?.browserProtection?.enabled == true }
    func setBrowserProtection(_ enabled: Bool) {
        guard enabled || state?.enabledServices.isEmpty == false else { error = L("Выберите хотя бы одно приложение."); return }
        var settings = state?.browserProtection ?? BrowserProtectionSettings()
        settings.enabled = enabled
        command(.configureBrowserProtection(settings: settings))
    }
    func setBrowserService(_ key: String, enabled: Bool) {
        var settings = state?.browserProtection ?? BrowserProtectionSettings()
        if enabled { settings.services = Array(Set(settings.services + [key])).sorted() }
        else { settings.services.removeAll { $0 == key } }
        guard settings.isValid else { error = L("Выберите хотя бы один ИИ-сервис для браузеров."); return }
        command(.configureBrowserProtection(settings: settings))
    }
    var ipCheckEnabled: Bool {
        get { state?.ipGuard?.settings.enabled == true }
        set { configureIPGuard(enabled: newValue) }
    }
    var ipChecking: Bool { state?.ipGuard?.checking == true }
    var ipReport: ExternalIPReport? { state?.ipGuard?.report }
    var ipRulesEdited: Bool { ipRules.trimmingCharacters(in: .whitespacesAndNewlines) != savedIPRules.trimmingCharacters(in: .whitespacesAndNewlines) }
    var ipStatus: String {
        switch state?.ipGuard?.status ?? .off {
        case .off: return L("Сверка выключена")
        case .pending: return L("Ожидаем подтверждение IP")
        case .matched: return L("IP соответствует")
        case .mismatch: return L("IP не соответствует")
        case .disagreement: return L("Сервисы вернули разные IP")
        case .unavailable: return L("Недостаточно ответов сервисов")
        case .invalidRules: return L("Введите корректный IP или диапазон CIDR")
        case .changed: return L("Сеть изменилась — проверяем IP")
        case .expired: return L("Проверка IP устарела")
        }
    }
    var ipRefusal: String? {
        guard ipCheckEnabled else { return nil }
        guard !ipRulesEdited else { return L("Сначала сохраните разрешённые адреса") }
        guard state?.ipGuard?.status == .matched, state?.ipGuard?.trafficBlocked == false else { return ipStatus }
        return nil
    }
    var launchRefusal: String? {
        if let reason = managementRefusal { return reason }
        if let reason = LaunchReadiness.preflightRefusal(state: state, installed: installed, service: launchTarget.service) { return L(reason) }
        return ipRefusal ?? accessLaunchRefusal
    }
    func adoptIPState(_ state: SchleuseState?) {
        guard let ip = state?.ipGuard else { return }
        if !loadedIPSettings || !ipRulesEdited { ipRules = ip.settings.allowedIPs }
        savedIPRules = ip.settings.allowedIPs
        ipInterval = ip.settings.intervalSeconds
        loadedIPSettings = true
    }
    func configureIPGuard(enabled: Bool? = nil, interval: Int? = nil) {
        let settings = IPGuardSettings(enabled: enabled ?? ipCheckEnabled,
            allowedIPs: ipRules.trimmingCharacters(in: .whitespacesAndNewlines), intervalSeconds: interval ?? ipInterval)
        guard settings.isValid else { ipSettingsError = L("Введите корректный IP или диапазон CIDR"); return }
        ipSettingsError = nil
        command(.configureIPGuard(settings: settings))
    }
    func saveIPRules() { configureIPGuard() }
    var canPinIP: Bool {
        guard let report = ipReport, Date().timeIntervalSince(report.checkedAt) <= 120 else { return false }
        return ExternalIPReport.evaluate(report.observations, rules: "0.0.0.0/0 ::/0", context: report.context).verdict == .matched
    }
    func pinCurrentIP() {
        guard canPinIP, let report = ipReport, !report.addresses.isEmpty else { return }
        ipRules = report.addresses.joined(separator: ", ")
        configureIPGuard()
    }
    func checkExternalIP(force: Bool = false) async {
        guard !busy else { return }
        command(.checkExternalIP)
    }
    func verifyIPBeforeLaunch() async -> Bool {
        guard ipCheckEnabled else { return true }
        let requestedAt = Date()
        _ = await Task.detached { SchleuseClient.send(.checkExternalIP, timeout: 3) }.value
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            let reply = await Task.detached { SchleuseClient.send(.status, timeout: 2) }.value
            state = reply?.state
            guard let ip = state?.ipGuard else { return false }
            if !ip.checking, let report = ip.report, report.checkedAt >= requestedAt {
                return ip.status == .matched && !ip.trafficBlocked
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }
    func setNotifications(_ enabled: Bool) {
        notificationError = nil
        if !enabled { notificationsEnabled = false; return }
        Task {
            notificationsEnabled = await notificationManager.requestAuthorization()
            if !notificationsEnabled { notificationError = L("Разрешите уведомления Claude Schleuse в настройках macOS.") }
        }
    }

    func restartManagedHelper() {
        guard !busy else { return }
        guard Bundle.main.bundlePath == "/Applications/Claude Schleuse.app" else {
            registrationError = L("Переместите приложение в папку Applications и откройте его оттуда."); return
        }
        busy = true; registrationError = nil
        let wantedLogin = launchAtLogin
        Task {
            let categories = Set(state?.enabledServices ?? UserDefaults.standard.stringArray(forKey: "lastEnabledServices") ?? TargetDomains.defaultEnabledServices)
            let running = await Task.detached { ProcessManager.shared.scanProtectedProcesses(categories: categories) }.value
            guard running.isEmpty else {
                registrationError = L("Сначала полностью закройте защищаемые приложения. Защита сохранена.")
                busy = false; return
            }
            do {
                // Remove only the earlier SMAppService registration during migration.
                // Ordinary installs and subsequent updates use one administrator request.
                if !FileManager.default.fileExists(atPath: SchleuseSocketConfig.bundledLaunchdPlistPath) {
                    let old = SMAppService.daemon(plistName: SchleuseSocketConfig.managedPlistName)
                    if old.status != .notRegistered { try? await old.unregister() }
                }
                state = nil; verifiedAt = nil
                guard let script = Bundle.main.url(forResource: "install-bundled-helper", withExtension: "sh") else {
                    throw NSError(domain: "SchleuseInstall", code: 1, userInfo: [NSLocalizedDescriptionKey: L("Компонент обновления отсутствует.")])
                }
                let command = "/bin/bash " + Self.quote(script.path) + " " + Self.quote(Bundle.main.bundlePath)
                let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let source = "do shell script \"" + escaped + "\" with administrator privileges"
                let failure = await Task.detached { () -> String? in
                    var error: NSDictionary?
                    NSAppleScript(source: source)?.executeAndReturnError(&error)
                    return error.map { String(describing: $0[NSAppleScript.errorMessage] ?? L("Обновление отменено")) }
                }.value
                if let failure { throw NSError(domain: "SchleuseInstall", code: 2, userInfo: [NSLocalizedDescriptionKey: failure]) }
                if wantedLogin {
                    let old = SMAppService.agent(plistName: LoginStartup.label)
                    if !LoginStartup.isEnabled, old.status != .notRegistered { try? await old.unregister() }
                    try await Task.detached { try LoginStartup.setEnabled(true) }.value
                }
                refreshLoginItem()
                installed = true; backgroundApprovalRequired = false
                busy = false; startupInProgress = true
                enable()
                return
            } catch { registrationError = error.localizedDescription }
            busy = false
            refresh()
        }
    }

    func localizedRoutingIssue(_ issue: String) -> String {
        guard language == .en else { return issue }
        let host = issue.split(separator: " ").first.map(String.init) ?? ""
        return issue.contains("обоих списках") ? "\(host) is in both lists. Keep it in one list." : "\(host) is required for protection and cannot bypass the VPN."
    }

    func serviceMessage(_ response: IPCResponse?) -> String {
        guard let response else { return L("Служба защиты не отвечает.") }
        if language == .ru { return response.message }
        if response.message == "Изменять защиту можно только из установленного Claude Schleuse или с правами администратора."
            || response.message == "Обновите службу защиты для этой версии приложения." {
            return L(response.message)
        }
        // Protocol prose can come from older helpers. Do not expose it as untranslated interface copy.
        return response.success ? L("Операция выполнена") : L("Служба не выполнила операцию. Повторите проверку защиты.")
    }
}

struct ExternalIPSettingsView: View {
    @ObservedObject var model: GuardModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(L("Блокировать трафик при смене IP"), isOn: Binding(
                get: { model.ipCheckEnabled }, set: { model.configureIPGuard(enabled: $0) }
            )).disabled(model.busy || model.state?.ipGuard == nil)
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Разрешённые IP или диапазоны CIDR")).font(.system(size: 12, weight: .semibold))
                TextField("203.0.113.10, 203.0.113.0/24", text: $model.ipRules, axis: .vertical)
                    .labelsHidden().lineLimit(2...4).textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .accessibilityLabel(L("Разрешённые IP или диапазоны CIDR"))
                    .onSubmit { model.saveIPRules() }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button(L("Сохранить")) { model.saveIPRules() }.disabled(model.busy || model.ipChecking || model.state?.ipGuard == nil)
                Button(L("Проверить IP")) { Task { await model.checkExternalIP(force: true) } }
                    .disabled(model.busy || model.ipChecking || model.state?.ipGuard == nil)
                Button(L("Закрепить текущий IP")) { model.pinCurrentIP() }
                    .disabled(model.busy || !model.canPinIP)
                Spacer()
                if model.ipChecking { ProgressView().controlSize(.small) }
            }
            Picker(L("Интервал сверки"), selection: Binding(get: { model.ipInterval }, set: { model.configureIPGuard(interval: $0) })) {
                Text(L("15 секунд")).tag(15)
                Text(L("30 секунд")).tag(30)
                Text(L("1 минута")).tag(60)
                Text(L("2 минуты")).tag(120)
            }.disabled(model.busy || model.state?.ipGuard == nil)
            Text(model.state?.ipGuard?.trafficBlocked == true ? L("Трафик заблокирован") + ": " + model.ipStatus : model.ipStatus)
                .foregroundStyle(model.ipCheckEnabled ? (model.ipRefusal == nil ? Color.green : Color.orange) : Color.secondary)
                .accessibilityLabel(model.ipStatus)
            if let error = model.ipSettingsError { Text(error).foregroundStyle(.red) }
            if let report = model.ipReport {
                LabeledContent(L("Текущий IP"), value: report.addresses.isEmpty ? L("Нет данных") : report.addresses.joined(separator: ", ")).textSelection(.enabled)
                LabeledContent(L("Интерфейс"), value: report.context.interface)
                LabeledContent(L("Последняя проверка")) { Text(report.checkedAt, style: .time) }
                if model.ipCheckEnabled {
                    LabeledContent("IPv6", value: model.state?.ipGuard?.ipv6Blocked == true ? L("Заблокирован") : L("Подтверждён"))
                }
            }
            DisclosureGroup(L("Источники"), isExpanded: $model.showIPSources) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ExternalIPChecker.providers, id: \.self) { source in
                        let results = model.ipReport?.observations.filter { $0.source == source } ?? []
                        LabeledContent(source, value: results.isEmpty ? L("Резерв") : results.map { $0.address ?? L("Нет ответа") }.joined(separator: ", "))
                    }
                    Text(L("HTTPS-запросы к 5 сервисам. Ключи и пакеты не нужны."))
                        .fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: 11))
            }
            Text(L("При несовпадении, смене сети или потере подтверждения служба блокирует трафик к защищаемым сервисам, включая открытые приложения."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

        }
    }
}
