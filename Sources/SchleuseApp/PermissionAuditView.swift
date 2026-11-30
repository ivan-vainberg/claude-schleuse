import AppKit
import SwiftUI
import SchleuseCore

@MainActor
extension GuardModel {
    func permissionAuditPreferencesChanged() {
        if let data = try? JSONEncoder().encode(permissionAudit) { UserDefaults.standard.set(data, forKey: "permissionAudit") }
        permissionAuditGeneration += 1
        permissionReport = nil
        refreshPermissionAudit(force: true)
    }
    func refreshPermissionAudit(force: Bool = false) {
        guard permissionAudit.enabled, !permissionAudit.applications.isEmpty, !auditingPermissions else { return }
        if !force, let lastPermissionAuditAttempt, Date().timeIntervalSince(lastPermissionAuditAttempt) < 30 { return }
        let generation = permissionAuditGeneration
        let targets = LaunchApplication.all.filter { permissionAudit.applications.contains($0.id) }.compactMap { app -> PermissionAuditTarget? in
            guard let path = app.path, let bundle = Bundle(path: path), let id = bundle.bundleIdentifier,
                  let executable = bundle.executableURL?.path else { return nil }
            return .init(id: app.id, bundleIdentifier: id, executablePath: executable)
        }
        lastPermissionAuditAttempt = Date(); auditingPermissions = true
        Task {
            let report = await Task.detached(priority: .utility) { PermissionAuditReader.read(targets: targets) }.value
            auditingPermissions = false
            guard generation == permissionAuditGeneration else { refreshPermissionAudit(force: true); return }
            permissionReport = report
        }
    }
    func copyNetworkSelectionForPermissionAudit() {
        permissionAudit.applications = Set(LaunchApplication.all.filter { (state?.enabledServices ?? []).contains($0.service) }.map(\.id))
    }
    func openPermissionSettings() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

struct PermissionAuditView: View {
    @ObservedObject var model: GuardModel
    private let names: [PermissionArea: String] = [
        .location: "Геолокация", .localNetwork: "Локальная сеть", .files: "Файлы и папки",
        .fullDisk: "Полный доступ к диску", .automation: "Управление приложениями и универсальный доступ",
        .screen: "Запись экрана", .camera: "Камера", .microphone: "Микрофон"
    ]
    private var applications: [LaunchApplication] { LaunchApplication.all.filter { model.permissionAudit.applications.contains($0.id) } }
    private var selected: LaunchApplication? { applications.first { $0.id == model.selectedPermissionApplication } ?? applications.first }
    var body: some View {
        Form {
            Section {
                Toggle(L("Автоматически проверять разрешения"), isOn: $model.permissionAudit.enabled)
                Text(L("Чтение сохранённых решений macOS каждые 30 секунд. Разрешения не изменяются."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup(L("Приложения для проверки")) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(LaunchApplication.all) { app in
                        Toggle(app.name, isOn: Binding(get: { model.permissionAudit.applications.contains(app.id) }, set: { checked in
                            if checked { model.permissionAudit.applications.insert(app.id) } else { model.permissionAudit.applications.remove(app.id) }
                        })).toggleStyle(.checkbox)
                    }
                }
                Button(L("Скопировать выбор сетевой защиты")) { model.copyNetworkSelectionForPermissionAudit() }.disabled(model.state == nil)
                Text(L("Отдельный список. Настройки сетевой защиты не меняются.")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if !applications.isEmpty {
                    Text(applications.map(\.name).joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }.disabled(!model.permissionAudit.enabled)
            if model.permissionAudit.enabled {
                if let selected {
                    Section(L("Сохранённые разрешения macOS")) {
                        Picker(L("Приложение"), selection: $model.selectedPermissionApplication) {
                            ForEach(applications) { Text($0.name).tag($0.id) }
                        }
                        if selected.path == nil {
                            Text(L("Приложение не установлено.")).foregroundStyle(.secondary)
                        } else {
                            ForEach(PermissionArea.allCases, id: \.self) { area in
                                LabeledContent(L(names[area]!), value: observation(area, application: selected.id))
                            }
                            if let report = model.permissionReport {
                                LabeledContent(L("Последняя проверка")) { Text(report.checkedAt, style: .time).foregroundStyle(.secondary) }
                                DisclosureGroup(L("Записи по папкам и приложениям")) {
                                    let rows = report.records[selected.id] ?? []
                                    if rows.isEmpty { Text(L("Доступных записей нет.")).foregroundStyle(.secondary) }
                                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                        VStack(alignment: .leading, spacing: 3) {
                                            LabeledContent(serviceName(row.service), value: label(.storedValue(row.authorization)))
                                            Text(sourceName(row.database) + (row.indirectTarget.map { " · " + String($0.prefix(120)) } ?? ""))
                                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        Button(model.auditingPermissions ? L("Проверяем…") : L("Проверить сейчас")) { model.refreshPermissionAudit(force: true) }
                            .disabled(model.auditingPermissions)
                    }
                    Section(L("Источники данных")) {
                        ForEach(PermissionDatabase.allCases, id: \.self) { source in
                            LabeledContent(sourceName(source), value: databaseStatus(source))
                        }
                        Text(L("Нет записи или доступа к источнику — не значит «запрещено». Для чтения может потребоваться доступ Claude Schleuse к диску в macOS."))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Button(L("Настройки macOS")) { model.openPermissionSettings() }
                    }
                    Text(L("Сохранённые решения не доказывают фактический доступ. Проверка не ограничивает файлы и не скрывает Wi-Fi."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Text(L("Выберите приложения для автоматической проверки.")).foregroundStyle(.secondary)
                }
            }
        }.formStyle(.grouped)
        .onAppear { adoptSelection(); model.refreshPermissionAudit() }
        .onChange(of: model.permissionAudit.applications) { _ in adoptSelection() }
    }
    private func adoptSelection() {
        if !model.permissionAudit.applications.contains(model.selectedPermissionApplication), let first = applications.first { model.selectedPermissionApplication = first.id }
    }
    private func observation(_ area: PermissionArea, application: String) -> String {
        if area.services.isEmpty { return L("Проверка пока не поддерживается") }
        guard let report = model.permissionReport else { return L(model.auditingPermissions ? "Проверяем…" : "Нет данных") }
        return label(report.observation(for: area, application: application))
    }
    private func label(_ value: PermissionObservation) -> String {
        switch value {
        case .allowed: return L("В записи: разрешено")
        case .denied: return L("В записи: запрещено")
        case .limited: return L("В записи: ограничено")
        case .undetermined: return L("Решение не определено")
        case .mixed: return L("Разные решения — см. записи")
        case .noRecord: return L("Запись не найдена")
        case .unavailable: return L("Нет данных")
        case .unsupported: return L("Проверка пока не поддерживается")
        }
    }
    private func sourceName(_ source: PermissionDatabase) -> String { L(source == .user ? "Разрешения пользователя" : "Системные разрешения") }
    private func databaseStatus(_ source: PermissionDatabase) -> String {
        guard let status = model.permissionReport?.sources.first(where: { $0.database == source })?.status else { return L("Нет данных") }
        switch status {
        case .readable: return L("Прочитано")
        case .missing: return L("Источник не найден")
        case .inaccessible: return L("Источник недоступен")
        case .incompatible: return L("Формат не поддерживается")
        case .incomplete: return L("Чтение не завершено")
        }
    }
    private func serviceName(_ service: String) -> String {
        let keys = ["kTCCServiceSystemPolicyDesktopFolder": "Рабочий стол", "kTCCServiceSystemPolicyDocumentsFolder": "Документы",
                    "kTCCServiceSystemPolicyDownloadsFolder": "Загрузки", "kTCCServiceSystemPolicyNetworkVolumes": "Сетевые диски",
                    "kTCCServiceSystemPolicyRemovableVolumes": "Съёмные диски", "kTCCServiceSystemPolicyAppBundles": "Управление приложениями",
                    "kTCCServiceAppleEvents": "Автоматизация", "kTCCServiceAccessibility": "Универсальный доступ"]
        return L(keys[service] ?? PermissionArea.allCases.first(where: { $0.services.contains(service) }).flatMap { names[$0] } ?? service)
    }
}
