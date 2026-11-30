import AppKit
import SwiftUI
import SchleuseVMCore

struct VirtualWorkspaceView: View {
    @ObservedObject var model: GuardModel
    var body: some View {
        Form {
            Section(L("Виртуальная среда")) {
                Text(L("Отдельная macOS для ИИ-приложений и проектов."))
                LabeledContent(L("Папка среды"), value: VMPreferences.directory.path).textSelection(.enabled)
                LabeledContent(L("Язык гостевой macOS"), value: "English")
                Button(L("Открыть виртуальную среду")) {
                    let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Applications/Claude Schleuse.app")
                    model.workspaceError = nil
                    guard FileManager.default.fileExists(atPath: url.path) else { model.workspaceError = L("Компонент виртуальной среды отсутствует."); return }
                    NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, failure in
                        if let failure { Task { @MainActor in model.workspaceError = failure.localizedDescription } }
                    }
                }.buttonStyle(.borderedProminent)
                Text(L("Гостевые приложения, VPN и рабочие файлы находятся внутри этой системы."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section(L("Изоляция")) {
                LabeledContent(L("Общие папки"), value: L("Не подключены"))
                LabeledContent(L("Общий буфер обмена"), value: L("Не подключён"))
                LabeledContent(L("Камера и микрофон"), value: L("Не передаются"))
                Text(L("Сеть новой среды выключена. NAT можно включить отдельно в её настройках."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error = model.workspaceError { Text(error).foregroundStyle(.red) }
        }.formStyle(.grouped)
    }
}
