import AppKit
import SwiftUI
import SchleuseCore

@MainActor
extension GuardModel {
    func saveAccessReview() {
        guard let data = try? JSONEncoder().encode(accessReview) else { return }
        UserDefaults.standard.set(data, forKey: "accessReview")
    }
    func setAccessReviewEnabled(_ enabled: Bool) { accessReview.enabled = enabled }
    func setAccessApplication(_ id: String, enabled: Bool) {
        if enabled { accessReview.applications.insert(id) } else { accessReview.applications.remove(id) }
    }
    func copyNetworkApplicationsForAccessReview() {
        let services = Set(state?.enabledServices ?? [])
        accessReview.applications = Set(LaunchApplication.all.filter { services.contains($0.service) }.map(\.id))
    }
    func applicationRevision(_ application: LaunchApplication) -> String? {
        guard let path = application.path, let bundle = Bundle(path: path),
              let executable = bundle.executableURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: executable.path),
              let date = attributes[.modificationDate] as? Date else { return nil }
        // A reminder invalidation key, not cryptographic proof of privacy settings.
        return [path, bundle.bundleIdentifier ?? "", bundle.infoDictionary?["CFBundleVersion"] as? String ?? "",
                String(date.timeIntervalSince1970), String(describing: attributes[.size] ?? "")].joined(separator: "|")
    }
    var accessLaunchRefusal: String? {
        accessReview.needsReview(application: launchTarget.id, revision: applicationRevision(launchTarget))
            ? L("Проверьте разрешения выбранного приложения в разделе «Доступ».") : nil
    }
    func acknowledgeAccess(_ area: AccessReviewArea, application: LaunchApplication, checked: Bool) {
        guard let revision = applicationRevision(application) else { return }
        var areas = accessReview.records[application.id].flatMap { $0.applicationRevision == revision ? $0.areas : nil } ?? []
        if checked { areas.insert(area) } else { areas.remove(area) }
        accessReview.record(application: application.id, revision: revision, areas: areas)
    }
    func openPrivacySettings() {
        // Open the system app, not an undocumented TCC database or a private API.
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

struct AccessReviewSettingsView: View {
    @ObservedObject var model: GuardModel
    private var selected: String { model.selectedAccessApplication }
    private let titles: [AccessReviewArea: String] = [
        .location: "Геолокация", .localNetwork: "Локальная сеть",
        .files: "Файлы и папки", .fullDisk: "Полный доступ к диску",
        .automation: "Управление приложениями и универсальный доступ", .screen: "Запись экрана",
        .camera: "Камера", .microphone: "Микрофон"
    ]
    private var application: LaunchApplication { LaunchApplication.all.first { $0.id == selected } ?? LaunchApplication.all[0] }
    var body: some View {
        Form {
            Section {
                Toggle(L("Проверять разрешения перед запуском"), isOn: Binding(
                    get: { model.accessReview.enabled }, set: { model.setAccessReviewEnabled($0) }))
                Text(L("Только запуск через Claude Schleuse. Разрешения меняются в macOS.")).font(.system(size: 11)).foregroundStyle(.secondary)
                if model.accessReview.enabled, model.accessReview.applications.isEmpty {
                    Text(L("Выберите приложения для проверки.")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Section(L("Приложения для проверки доступа")) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(LaunchApplication.all) { app in
                        Toggle(app.name, isOn: Binding(get: { model.accessReview.applications.contains(app.id) },
                            set: { model.setAccessApplication(app.id, enabled: $0) })).toggleStyle(.checkbox)
                    }
                }
                Button(L("Скопировать список сетевой защиты")) { model.copyNetworkApplicationsForAccessReview() }
                    .disabled(model.state == nil)
                Text(L("Этот список независим от сетевой защиты.")).font(.system(size: 11)).foregroundStyle(.secondary)
            }.disabled(!model.accessReview.enabled)
            if model.accessReview.enabled, !model.accessReview.applications.isEmpty {
                Section(L("Проверка разрешений в macOS")) {
                    Picker(L("Приложение"), selection: $model.selectedAccessApplication) {
                        ForEach(LaunchApplication.all.filter { model.accessReview.applications.contains($0.id) }) { app in
                            Text(app.name).tag(app.id)
                        }
                    }
                    if application.path == nil {
                        Text(L("Приложение не установлено.")).foregroundStyle(.secondary)
                    } else {
                        Text(L("Отметьте разрешения, которые вы проверили в настройках macOS.")).font(.system(size: 12))
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(AccessReviewArea.allCases, id: \.self) { area in
                                Toggle(L(titles[area]!), isOn: Binding(get: {
                                    guard let revision = model.applicationRevision(application),
                                          let record = model.accessReview.records[application.id], record.applicationRevision == revision else { return false }
                                    return record.areas.contains(area)
                                }, set: { model.acknowledgeAccess(area, application: application, checked: $0) })).toggleStyle(.checkbox)
                            }
                        }
                        LabeledContent(L("Статус"), value: model.accessReview.needsReview(application: application.id,
                            revision: model.applicationRevision(application)) ? L("Нужна проверка пользователя") : L("Проверено пользователем"))
                        Button(L("Сбросить отметки")) { model.accessReview.records[application.id] = nil }
                    }
                    Button(L("Открыть настройки macOS")) { model.openPrivacySettings() }
                    Text(L("Отметки пользователя не подтверждают системный запрет. После обновления приложения нужна повторная проверка.")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Section(L("Ограничения режима")) {
                LabeledContent(L("Доступ только к выбранной папке"), value: L("Не обеспечивается в этом режиме"))
                LabeledContent(L("Сокрытие Wi-Fi окружения"), value: L("Не подтверждено"))
                Text(L("Выбор рабочей папки сам по себе не ограничивает приложение и его команды.")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
        .onAppear { adoptSelection() }
        .onChange(of: model.accessReview.applications) { _ in adoptSelection() }
    }
    private func adoptSelection() {
        if !model.accessReview.applications.contains(selected),
           let first = LaunchApplication.all.first(where: { model.accessReview.applications.contains($0.id) }) { model.selectedAccessApplication = first.id }
    }
}
