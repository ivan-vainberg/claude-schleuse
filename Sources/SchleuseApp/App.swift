import AppKit
import SwiftUI
import SchleuseCore
import ServiceManagement

@MainActor
final class GuardModel: ObservableObject {
    static let shared = GuardModel()
    @Published var page: AppPage = .overview
    @Published var utmWorkspaceError: String?
    @Published private(set) var utmGatewayBlocked = false
    @Published var changingHostForwarding = false
    @Published var protectionFocus: String?
    @Published var installed = false
    @Published var state: SchleuseState? {
        didSet {
            if let services = state?.enabledServices { UserDefaults.standard.set(services, forKey: "lastEnabledServices") }
            if let domains = state?.directDomains { UserDefaults.standard.set(domains, forKey: "cachedDirectDomains") }
            if let domains = state?.additionalVPNHosts { UserDefaults.standard.set(domains, forKey: "cachedVPNHosts") }
            adoptIPState(state)
            notificationManager.observe(state, enabled: notificationsEnabled)
        }
    }
    @Published var busy = false
    @Published var message = ""
    @Published var error: String?
    @Published var verifiedAt: Date?
    @Published var endpoint = ""
    @Published var showDetails = false
    @Published var showDiagnostics = false
    @Published var newDirect = ""
    @Published var newVPN = ""
    @Published var lastCheckAt: Date?
    @Published var startupInProgress = false
    private var startupBegan = Date()
    var waitingForService: Bool {
        startupInProgress && state == nil && Date().timeIntervalSince(startupBegan) < 30
    }
    func beginServiceStartup() {
        startupBegan = Date()
        startupInProgress = true
    }
    @Published var permissionAudit: PermissionAuditPreferences = {
        guard let data = UserDefaults.standard.data(forKey: "permissionAudit"),
              let value = try? JSONDecoder().decode(PermissionAuditPreferences.self, from: data) else { return .init() }
        return value
    }() { didSet { permissionAuditPreferencesChanged() } }
    @Published var permissionReport: PermissionAuditReport?
    @Published var auditingPermissions = false
    @Published var selectedPermissionApplication = "Claude"
    var permissionAuditGeneration = 0
    var lastPermissionAuditAttempt: Date?
    @Published var launchAtLogin = false
    @Published var loginNeedsApproval = false
    @Published var changingLoginItem = false
    @Published var loginError: String?
    @Published var registrationError: String?
    @Published var backgroundApprovalRequired = false
    @Published var exitBehavior = ExitBehavior(rawValue: UserDefaults.standard.string(forKey: "exitBehavior") ?? "") ?? .disableWhenIdle {
        didSet { UserDefaults.standard.set(exitBehavior.rawValue, forKey: "exitBehavior") }
    }
    @Published var startMinimized = UserDefaults.standard.object(forKey: "startMinimized") as? Bool ?? true {
        didSet { UserDefaults.standard.set(startMinimized, forKey: "startMinimized") }
    }
    @Published var language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "ru") ?? .ru {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "appLanguage")
            NotificationCenter.default.post(name: .schleuseLanguageChanged, object: nil)
        }
    }
    @Published var selectedApplication = UserDefaults.standard.string(forKey: "selectedApplication") ?? "Claude" {
        didSet { UserDefaults.standard.set(selectedApplication, forKey: "selectedApplication") }
    }
    @Published var ipRules = ""
    @Published var savedIPRules = ""
    @Published var ipInterval = 30
    @Published var showIPDetails = false
    @Published var showIPSources = false
    @Published var ipSettingsError: String?
    @Published var notificationsEnabled = UserDefaults.standard.bool(forKey: "notificationsEnabled") {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "notificationsEnabled") }
    }
    @Published var notificationTestResult: String?
    @Published var notificationError: String?
    let notificationManager = ProtectionNotifications()
    var loadedIPSettings = false
    private var timer: Timer?
    private var refreshing = false
    private var loadedEndpoint = false
    private var startupAttempted = false
    private let preview = CommandLine.arguments.contains("--preview") || Bundle.main.bundleIdentifier?.hasSuffix(".preview") == true
    var isPreview: Bool { preview }
    var previousServiceInstalled: Bool {
        FileManager.default.fileExists(atPath: SchleuseSocketConfig.previousManagedPlistPath)
    }
    var managementUpgradeRequired: Bool { installed && state != nil && state?.managementAuthorizationVersion != 1 }
    var managementRefusal: String? {
        managementUpgradeRequired ? L("Обновите службу защиты для этой версии приложения.") : nil
    }

    var refusal: String? { LaunchReadiness.refusal(state: state, installed: installed, verifiedAt: verifiedAt) }
    var ready: Bool { refusal == nil }
    var protection: ProtectionStatus { .resolve(installed: installed, state: state) }
    var protectionColor: NSColor {
        if startupInProgress && (state != nil || waitingForService) { return .systemBlue }
        if startupInProgress { return .systemRed }
        if state?.ipGuard?.trafficBlocked == true { return .systemRed }
        if state?.googleDNSFallback == true, state?.isGuardActive == true, state?.isPaused != true { return .systemOrange }
        if protection == .active, ipCheckEnabled, ipRefusal != nil { return .systemOrange }
        switch protection {
        case .active: return .systemGreen
        case .off, .notInstalled: return .systemGray
        case .needsCheck, .unavailable: return .systemRed
        case .paused, .vpnMissing: return .systemOrange
        }
    }
    var statusTitle: String {
        if startupInProgress && state == nil { return waitingForService ? L("Ожидаем службу защиты") : L("Служба защиты не отвечает.") }
        if startupInProgress { return L("Включаем защиту") }
        if state?.ipGuard?.trafficBlocked == true { return L("Трафик заблокирован") }
        if protection == .active, ipCheckEnabled, ipRefusal != nil { return L("Внешний IP не подтверждён") }
        return protection == .unavailable ? L("Состояние защиты неизвестно") : L(protection.title)
    }
    var canLaunch: Bool { launchRefusal == nil && launchTarget.path != nil }
    var claudeRunning: Bool { state?.protectedProcesses.contains { $0.category == "Claude" } == true }
    var directDomains: [String] { state?.directDomains ?? (state?.polzaDirect == true ? ["polza.ai"] : UserDefaults.standard.stringArray(forKey: "cachedDirectDomains") ?? []) }
    var vpnHosts: [String] { state?.additionalVPNHosts ?? UserDefaults.standard.stringArray(forKey: "cachedVPNHosts") ?? [] }

    init() {
        refreshLoginItem()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func start() {
        guard !startupAttempted else { return }
        startupAttempted = true
        if !preview, Bundle.main.bundlePath == "/Applications/Claude Schleuse.app",
           !UserDefaults.standard.bool(forKey: LoginStartup.migrationKey) {
            setLaunchAtLogin(UserDefaults.standard.object(forKey: LoginStartup.preferenceKey) as? Bool ?? true)
        }
        installed = !preview && SchleuseClient.isDaemonInstalled
        startupInProgress = installed || (!preview && FileManager.default.fileExists(atPath: SchleuseSocketConfig.bundledLaunchdPlistPath))
        if installed { enable() } else { refresh() }
    }

    func refreshLoginItem() {
        guard !preview else { return }
        let plist = URL(fileURLWithPath: SchleuseSocketConfig.bundledLaunchdPlistPath)
        backgroundApprovalRequired = SMAppService.statusForLegacyPlist(at: plist) == .requiresApproval
        let status = SMAppService.mainApp.status
        loginNeedsApproval = status == .requiresApproval
        launchAtLogin = status == .enabled || loginNeedsApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !preview, !changingLoginItem else { return }
        changingLoginItem = true; loginError = nil
        Task {
            do {
                try await Task.detached { try LoginStartup.setEnabled(enabled) }.value
            } catch { loginError = L("Не удалось изменить автозагрузку: ") + error.localizedDescription }
            refreshLoginItem(); changingLoginItem = false
        }
    }

    func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    func refresh() {
        if !preview {
            let blocked = UTMRelayReport.read()?.blockedByForwarding == true
            if utmGatewayBlocked != blocked {
                utmGatewayBlocked = blocked
                if blocked && notificationsEnabled { notificationManager.sendUTMGatewayWarning() }
            }
        }
        refreshPermissionAudit()
        refreshLoginItem()
        guard !busy, !refreshing else { return }
        guard !preview else { installed = false; return }
        installed = SchleuseClient.isDaemonInstalled
        guard installed else { state = nil; verifiedAt = nil; return }
        refreshing = true
        Task {
            let reply = await Task.detached { SchleuseClient.send(.status, timeout: 2) }.value
            self.state = reply?.state
            if ProtectionStatus.resolve(installed: installed, state: reply?.state) == .active { self.error = nil }
            if !loadedEndpoint, let state = reply?.state { endpoint = state.customVPNEndpoint ?? ""; loadedEndpoint = true }
            if reply == nil || reply?.state?.isFirewallLive != true || reply?.state?.isVPN != true {
                self.verifiedAt = nil
            }
            refreshing = false
            if startupInProgress, !busy, reply?.success == true { enable() }
        }
    }

    func command(_ command: IPCCommand, verify: Bool = false) {
        guard !busy, !preview else { return }
        if !command.isReadOnly, let reason = managementRefusal { error = reason; return }
        busy = true; error = nil; verifiedAt = nil
        Task {
            let reply = await Task.detached { SchleuseClient.send(command) }.value
            state = reply?.state
            message = serviceMessage(reply)
            if reply?.success != true { error = message }
            if verify, reply?.success == true, reply?.state?.leakProbePassed == true {
                verifiedAt = Date()
                lastCheckAt = verifiedAt
            }
            busy = false
            refresh()
            if verify { Task { await checkExternalIP(force: true) } }
        }
    }

    func enable() {
        guard installed, !busy, !preview else { startupInProgress = false; return }
        let requestedAtStartup = startupInProgress
        busy = true; error = nil; verifiedAt = nil
        Task {
            let result = await Task.detached { () -> IPCResponse? in
                var configured = SchleuseClient.send(.status, timeout: 3)
                guard configured?.success == true else { return configured }
                guard configured?.state?.managementAuthorizationVersion == 1 else {
                    return IPCResponse(success: false, message: "Обновите службу защиты для этой версии приложения.", state: configured?.state)
                }
                // The app owns startup. Migrate the old independent helper boot option off.
                if configured?.state?.enableAtBoot == true {
                    configured = SchleuseClient.send(.setBootProtection(enabled: false))
                    guard configured?.success == true else { return configured }
                }
                if configured?.state?.isFirewallLive == true { return SchleuseClient.send(.selfTest) }
                guard let enabled = SchleuseClient.send(.enableGuard) else { return nil }
                guard enabled.success else { return enabled }
                return SchleuseClient.send(.selfTest)
            }.value
            state = result?.state
            message = serviceMessage(result)
            if result?.success == true, result?.state?.isFirewallLive == true,
               result?.state?.leakProbePassed == true { verifiedAt = Date(); lastCheckAt = verifiedAt }
            else { error = message }
            busy = false
            // A login-time socket can appear before the helper accepts its first request.
            // A subsequent successful status poll retries only that pending startup.
            startupInProgress = requestedAtStartup && result == nil
            if !startupInProgress { refresh() }
        }
    }

    func launchSelectedApplication() {
        guard !busy, !preview else { return }
        if let reason = managementRefusal { error = reason; return }
        busy = true; error = nil; verifiedAt = nil
        let target = launchTarget
        Task {
            if ipCheckEnabled {
                guard await verifyIPBeforeLaunch() else {
                    error = L("Трафик заблокирован до подтверждения внешнего IP."); busy = false; return
                }
            }
            let reply = await Task.detached { SchleuseClient.send(.selfTest) }.value
            let now = Date()
            state = reply?.state
            if reply?.success == true { verifiedAt = now; lastCheckAt = now }
            if let reason = LaunchReadiness.refusal(state: state, installed: installed,
                                                    verifiedAt: verifiedAt, now: now, service: target.service) {
                error = reason; busy = false; return
            }
            guard let path = target.path else { error = L("Приложение не установлено."); busy = false; return }
            let app = URL(fileURLWithPath: path)
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, failure in
                Task { @MainActor in
                    self.busy = false
                    if let failure { self.error = failure.localizedDescription }
                    else { self.message = L("Приложение открыто") }
                }
            }
        }
    }

    func install() { restartManagedHelper() }
    func continueApprovedInstallation() {}
    func unifyBackgroundRegistration() { restartManagedHelper() }

    func saveEndpoint() {
        let value = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.isEmpty || TargetDomains.parseEndpointHost(from: value) != nil else {
            error = L("Введите имя сервера или IP."); return
        }
        command(.configure(services: nil, autoFreeze: nil, customVPNEndpoint: value))
    }

    func setService(_ key: String, enabled: Bool) {
        var keys = Set(state?.enabledServices ?? ["Claude"])
        if enabled { keys.insert(key) } else { keys.remove(key) }
        guard !keys.isEmpty || browserProtectionEnabled else { error = L("Выберите хотя бы одно приложение."); return }
        command(.configure(services: keys.sorted(), autoFreeze: nil, customVPNEndpoint: nil))
    }

    func saveDomains(direct: [String], vpn: [String]) {
        guard let direct = RoutingPreferences.normalize(direct), let vpn = RoutingPreferences.normalize(vpn) else {
            error = L("Введите домен без ссылки: example.com"); return
        }
        if let issue = RoutingPreferences.conflict(direct: direct, vpn: vpn) { error = localizedRoutingIssue(issue); return }
        command(.routing(directDomains: direct, additionalVPNHosts: vpn))
    }

    func addDomain(direct: Bool) {
        let value = direct ? newDirect : newVPN
        guard let normalized = RoutingPreferences.normalize([value]) else { error = L("Введите домен без ссылки: example.com"); return }
        let newDirectList = direct ? directDomains + normalized : directDomains
        let newVPNList = direct ? vpnHosts : vpnHosts + normalized
        guard RoutingPreferences.conflict(direct: newDirectList, vpn: newVPNList) == nil else {
            error = RoutingPreferences.conflict(direct: newDirectList, vpn: newVPNList).map(localizedRoutingIssue); return
        }
        saveDomains(direct: newDirectList, vpn: newVPNList)
        if direct { newDirect = "" } else { newVPN = "" }
    }

    func disable() {
        let alert = NSAlert()
        alert.messageText = L("Отключить сетевую защиту?")
        alert.informativeText = L("Прямые соединения снова станут доступны. Сначала закройте защищаемые приложения.")
        alert.addButton(withTitle: L("Отмена"))
        alert.addButton(withTitle: L("Отключить"))
        if alert.runModal() == .alertSecondButtonReturn { command(.disableGuard) }
    }

    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

enum AppPage: String, CaseIterable {
    case overview, protection, permissions, workspace, application
    var title: String {
        switch self {
        case .overview: return L("Обзор")
        case .protection: return L("Защита")
        case .permissions: return L("Разрешения")
        case .workspace: return "UTM"
        case .application: return L("Приложение")
        }
    }
}

struct GuardView: View {
    @StateObject private var model = GuardModel.shared
    private var statusColor: Color {
        Color(nsColor: model.protectionColor)
    }
    private var subtitle: String {
        if model.startupInProgress && model.state == nil {
            return model.waitingForService ? L("Защита включится, когда служба ответит.") : L("Автозапуск защиты задерживается. Проверьте фоновые объекты в настройках macOS.")
        }
        if model.startupInProgress { return L("Проверяем блокировку прямого выхода.") }
        if model.ipCheckEnabled, model.ipRefusal != nil { return model.ipStatus }
        if model.state?.googleDNSFallback == true, model.state?.isGuardActive == true, model.state?.isPaused != true { return L("DNS Google не подтверждён. Временно включены строгие диапазоны.") }
        switch model.protection {
        case .active: return L("Прямой выход заблокирован.")
        case .vpnMissing: return L("Подключите VPN. Прямой выход заблокирован.")
        case .off: return L("Включите защиту перед запуском приложения.")
        case .notInstalled: return L("Подключите сетевую защиту.")
        case .unavailable: return L("Повторите проверку состояния защиты.")
        case .paused: return L("Возобновите защиту перед работой.")
        case .needsCheck: return L("Проверьте блокировку прямого выхода.")
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            Picker(L("Раздел"), selection: $model.page) {
                ForEach(AppPage.allCases, id: \.self) { page in Text(page.title).tag(page) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            if model.utmGatewayBlocked {
                let card = RoundedRectangle(cornerRadius: 6, style: .continuous)
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2).foregroundStyle(.orange).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("Интернет через шлюз UTM заблокирован")).font(.headline)
                        Text(L("На Mac включена переадресация IP. Чтобы восстановить связь ВМ, выключите её на вкладке UTM."))
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if model.page != .workspace {
                        Button(L("Открыть UTM в настройках")) { model.page = .workspace }
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.16), in: card)
                .overlay { card.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5) }
                .padding(.horizontal, 20)
                .padding(.top, 12)
            }
            Group {
                switch model.page {
                case .overview: overview
                case .protection: protectionSettings
                case .permissions: PermissionAuditView(model: model)
                case .workspace: UTMWorkspaceView(model: model)
                case .application: applicationSettings
                }
            }
            Divider()
            HStack {
                Spacer()
                Link(L("Вайнберг"), destination: DeveloperInfo.website)
                Spacer()
            }.font(.system(size: 11)).padding(.vertical, 10).background(.bar)
        }
        .environment(\.locale, Locale(identifier: model.language.rawValue))
        .frame(minWidth: 620, idealWidth: 660, minHeight: 590, idealHeight: 680)
    }

    private var overview: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    SVGIcon(name: model.protection == .active && (!model.ipCheckEnabled || model.ipRefusal == nil) ? "shield" : model.protection == .off ? "shield-off" : "warning", color: statusColor, size: 42)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.statusTitle).font(.system(size: 23, weight: .semibold))
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if model.installed, model.state != nil {
                        Toggle(L("Сетевая защита"), isOn: Binding(
                            get: { model.state?.isGuardActive == true && model.state?.isPaused != true },
                            set: { if $0 { model.enable() } else { model.disable() } }
                        )).labelsHidden().toggleStyle(.switch).disabled(model.busy).accessibilityLabel(L("Сетевая защита"))
                    }
                }.padding(.vertical, 8)
                if model.installed {
                    HStack(alignment: .center, spacing: 10) {
                        Picker(L("Приложение для запуска"), selection: $model.selectedApplication) {
                            ForEach(model.launchApplications) { app in Text(app.name).tag(app.id) }
                        }.labelsHidden().fixedSize().accessibilityLabel(L("Приложение для запуска"))
                        Button(L("Открыть")) { model.launchSelectedApplication() }
                            .buttonStyle(.borderedProminent).disabled(!model.canLaunch || model.busy || model.ipChecking)
                            .help(model.launchRefusal ?? L("Перед открытием защита проверяется автоматически"))
                        Button(L("Проверить защиту")) { model.command(.selfTest, verify: true) }
                            .disabled(model.state?.isGuardActive != true || model.busy)
                        Spacer(minLength: 0)
                        if model.busy { ProgressView().controlSize(.small) }
                    }.controlSize(.large).disabled(model.busy)
                } else if !model.startupInProgress && !model.previousServiceInstalled && !model.backgroundApprovalRequired {
                    Button(L("Подключить защиту")) { model.install() }.buttonStyle(.borderedProminent).disabled(model.busy)
                }
                if let reason = model.launchRefusal, !model.busy, model.installed {
                    Text(reason).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.registrationError ?? model.error {
                    Text(L(error)).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if model.previousServiceInstalled || model.managementUpgradeRequired || (model.installed && model.state?.helperVersion != nil && model.state?.helperVersion != "1.5") {
                    Button(L("Обновить защиту")) { model.restartManagedHelper() }.disabled(model.busy)
                }
                if model.backgroundApprovalRequired {
                    Text(L("Разрешите фоновый запуск службы Claude Schleuse.")).foregroundStyle(.orange)
                    Button(L("Разрешить в настройках macOS")) { model.openLoginSettings() }
                }
                if (model.installed || model.startupInProgress) && model.state == nil && !model.waitingForService && !model.backgroundApprovalRequired && !model.previousServiceInstalled {
                    Button(L("Повторить подключение")) { model.beginServiceStartup(); model.refresh() }.disabled(model.busy)
                    Button(L("Переустановить службу с правами администратора…")) { model.restartManagedHelper() }.disabled(model.busy)
                }
            }
            Section(L("Подключение")) {
                LabeledContent("VPN", value: model.state == nil ? L("Нет данных") : model.state?.isVPN == true ? L("Подключён") : L("Не подключён"))
                LabeledContent(L("Прямой выход IPv4"), value: model.state?.isFirewallLive == true && model.state?.leakProbePassed == true ? L("Заблокирован") : L("Не подтверждён"))
                HStack {
                    LabeledContent(L("Шлюзы без VPN"), value: model.directDomains.isEmpty ? (model.state == nil ? L("Служба недоступна") : L("Нет")) : model.directDomains.joined(separator: ", "))
                    Button(L("Изменить")) { model.protectionFocus = "gateway-settings"; model.page = .protection }.buttonStyle(.link)
                }
                HStack {
                    LabeledContent(L("Внешний IP")) {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(model.ipReport?.addresses.isEmpty == false ? model.ipReport!.addresses.joined(separator: ", ") : model.state == nil ? L("Служба недоступна") : L("Нет данных"))
                                .textSelection(.enabled)
                            if model.ipChecking {
                                Text(L("Проверяем внешний IP…")).font(.system(size: 11)).foregroundStyle(.secondary)
                            } else if let report = model.ipReport {
                                HStack(spacing: 4) {
                                    Text(report.checkedAt, style: .time)
                                    if report.verdict != .matched { Text(L("Не подтверждён")) }
                                }.font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button(L("Обновить")) { Task { await model.checkExternalIP(force: true) } }
                        .buttonStyle(.link).disabled(model.busy || model.ipChecking || model.state?.ipGuard == nil)
                }
                if model.ipCheckEnabled {
                    HStack {
                        LabeledContent(L("Сверка IP"), value: model.ipStatus)
                        Button(L("Настроить")) { model.showIPDetails = true; model.protectionFocus = "ip-settings"; model.page = .protection }.buttonStyle(.link)
                    }
                }
                if let date = model.lastCheckAt { LabeledContent(L("Последняя проверка")) { Text(date, style: .time) } }
            }
        }.formStyle(.grouped)
    }

    private var protectionSettings: some View {
        ScrollViewReader { proxy in
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(TargetDomains.services, id: \.key) { service in
                        Toggle(service.key == "Other" ? L("Другие сервисы") : service.key, isOn: Binding(
                            get: { model.state?.enabledServices.contains(service.key) == true },
                            set: { model.setService(service.key, enabled: $0) }
                        )).toggleStyle(.checkbox)
                            .disabled(model.busy || model.state?.directDomains == nil || (service.key == "Antigravity" && model.state?.supportedServices?.contains("Antigravity") != true))
                    }
                }
                Toggle(L("Браузеры"), isOn: Binding(get: { model.browserProtectionEnabled }, set: { model.setBrowserProtection($0) }))
                    .toggleStyle(.checkbox).disabled(model.busy || model.state?.browserProtection == nil)
                if model.browserProtectionEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("ИИ-сервисы в браузерах")).font(.system(size: 12, weight: .semibold))
                        ForEach(TargetDomains.services, id: \.key) { service in
                            Toggle(service.key == "Other" ? L("Другие сервисы") : service.key, isOn: Binding(
                                get: { model.state?.browserProtection?.services.contains(service.key) == true },
                                set: { model.setBrowserService(service.key, enabled: $0) }
                            )).toggleStyle(.checkbox).disabled(model.busy)
                        }
                        Text(L("Профиль добавляет ИИ-адреса в общий фильтр. Остальные вкладки браузера не приостанавливаются."))
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(.leading, 18)
                }
                Toggle(L("Приостанавливать приложения при обрыве VPN"), isOn: Binding(
                    get: { model.state?.autoFreeze == true },
                    set: { model.command(.configure(services: nil, autoFreeze: $0, customVPNEndpoint: nil)) }
                )).disabled(model.busy || model.state == nil)
            } header: {
                Text(L("Защищаемые приложения")).id("protection-top")
            }
            Section(L("Фильтрация Google")) {
                Picker(L("Режим"), selection: Binding(
                    get: { model.state?.googleFilteringMode ?? .strict },
                    set: { model.setGoogleFiltering($0) }
                )) {
                    ForEach(GoogleFilteringMode.allCases, id: \.self) { mode in Text(L(mode.title)).tag(mode) }
                }.disabled(model.busy || model.state?.googleFilteringMode == nil)
                if model.state?.googleFilteringMode == .resolvedAddresses {
                    Text(L("Блокируются известные IP выбранных ИИ-сервисов. Новые адреса до обновления DNS могут быть не защищены; общие IP могут затронуть поиск."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if model.state?.googleDNSFallback == true {
                        Text(L("DNS Google не подтверждён. Временно включены строгие диапазоны.")).foregroundStyle(.orange)
                    }
                } else {
                    Text(L("Общие диапазоны Google защищают Gemini и Antigravity, но могут блокировать поиск и другие сайты Google без VPN."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.id("google-filtering")
            Section(L("Шлюзы и адреса без VPN")) {
                if model.state == nil { Text(L("Служба недоступна. Показаны последние сохранённые адреса.")).font(.system(size: 11)).foregroundStyle(.secondary) }
                domainRows(model.directDomains, direct: true)
                HStack {
                    TextField(L("Домен шлюза или сервиса"), text: $model.newDirect).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Добавить адрес без VPN")).onSubmit { model.addDomain(direct: true) }
                    addButton(direct: true)
                }.disabled(model.busy || model.state?.directDomains == nil)
            }.id("gateway-settings")
            Section(L("Дополнительные адреса через VPN")) {
                domainRows(model.vpnHosts, direct: false)
                HStack {
                    TextField("api.example.com", text: $model.newVPN).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Добавить адрес через VPN")).onSubmit { model.addDomain(direct: false) }
                    addButton(direct: false)
                }.disabled(model.busy || model.state?.directDomains == nil)
            }
            Section {
                DisclosureGroup(L("Сверка внешнего IP"), isExpanded: $model.showIPDetails) {
                    ExternalIPSettingsView(model: model).padding(.top, 8)
                }
            }.id("ip-settings")
            Section {
                DisclosureGroup(L("Технические сведения"), isExpanded: $model.showDiagnostics) {
                    LabeledContent(L("Интерфейс"), value: model.state?.currentInterface ?? L("Нет данных"))
                    LabeledContent(L("Правила"), value: String(model.state?.pfRuleCount ?? 0))
                    LabeledContent(L("Приостановлено процессов"), value: String(model.state?.frozenPIDs.count ?? 0))
                    Text(L("Исключения не отменяют защиту общих адресов. Маршруты задаются в VPN-клиенте.")).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.formStyle(.grouped)
            .onAppear {
                let focus = model.protectionFocus ?? "protection-top"
                model.protectionFocus = nil
                DispatchQueue.main.async { proxy.scrollTo(focus, anchor: .top) }
            }
        }
    }

    private var applicationSettings: some View {
        Form {
            Section(L("Интерфейс")) {
                Picker(L("Язык"), selection: $model.language) {
                    ForEach(AppLanguage.allCases, id: \.rawValue) { language in Text(language.title).tag(language) }
                }
            }
            Section(L("Запуск")) {
                Toggle(L("Запускать приложение при входе в macOS"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .disabled(model.changingLoginItem || model.busy)
                Toggle(L("Запускать свёрнутым в строке меню"), isOn: $model.startMinimized)
                if model.loginNeedsApproval { Button(L("Разрешить автозагрузку в настройках macOS")) { model.openLoginSettings() } }
                if let error = model.loginError { Text(error).foregroundStyle(.red) }
            }
            Section(L("Уведомления")) {
                Toggle(L("Уведомления о блокировке и восстановлении"), isOn: Binding(get: { model.notificationsEnabled }, set: { model.setNotifications($0) }))
                if model.notificationsEnabled {
                    Button(L("Тестовое уведомление")) {
                        model.notificationTestResult = nil
                        Task {
                            let delivered = await model.notificationManager.sendTest()
                            model.notificationTestResult = delivered ? L("Доставка в Центр уведомлений подтверждена.") : L("Доставка не подтверждена. Проверьте разрешение уведомлений в macOS.")
                        }
                    }
                }
                if let result = model.notificationTestResult { Text(result).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if let error = model.notificationError { Text(error).foregroundStyle(.red) }
            }
            Section(L("При выходе")) {
                Picker(L("При выходе из приложения"), selection: $model.exitBehavior) {
                    ForEach(ExitBehavior.allCases, id: \.rawValue) { behavior in Text(L(behavior.title)).tag(behavior) }
                }
                Text(L("Закрытие окна оставляет Claude Schleuse в строке меню. Полный выход — Cmd+Q.")).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section { Button(L("О приложении")) { NotificationCenter.default.post(name: .schleuseShowAbout, object: nil) } }
        }.formStyle(.grouped)
    }

    @ViewBuilder
    private func domainRows(_ domains: [String], direct: Bool) -> some View {
        ForEach(domains, id: \.self) { domain in
            HStack {
                Text(domain).textSelection(.enabled)
                Spacer()
                Button {
                    model.saveDomains(direct: direct ? model.directDomains.filter { $0 != domain } : model.directDomains,
                        vpn: direct ? model.vpnHosts : model.vpnHosts.filter { $0 != domain })
                } label: { SVGIcon(name: "minus", color: .secondary, size: 16) }
                    .buttonStyle(.borderless).accessibilityLabel(L("Удалить ") + domain).help(L("Удалить адрес"))
                    .disabled(model.busy || model.state?.directDomains == nil)
            }
        }
    }
    private func addButton(direct: Bool) -> some View {
        Button { model.addDomain(direct: direct) } label: { SVGIcon(name: "plus", size: 16) }
            .accessibilityLabel(direct ? L("Добавить адрес без VPN") : L("Добавить адрес через VPN"))
            .help(L("Добавить адрес")).disabled((direct ? model.newDirect : model.newVPN).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

@main
struct ClaudeSchleuseApp: App {
    init() {
        if CommandLine.arguments.contains("--background-status") {
            switch SMAppService.statusForLegacyPlist(at: URL(fileURLWithPath: SchleuseSocketConfig.bundledLaunchdPlistPath)) {
            case .enabled: print("enabled")
            case .requiresApproval: print("requires-approval")
            case .notFound: print("not-found")
            default: print("not-registered")
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--unregister-login") {
            do { try LoginStartup.setEnabled(false); exit(0) }
            catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
        }
    }

    @NSApplicationDelegateAdaptor(GuardAppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup(L("Claude Schleuse")) { GuardView().onAppear { appDelegate.prepareInitialPresentation() } }
            .defaultSize(width: 620, height: 660)
            .commands {
                CommandGroup(replacing: .appInfo) {
                    Button(L("О приложении")) { appDelegate.showAbout() }
                }
            }
    }
}
