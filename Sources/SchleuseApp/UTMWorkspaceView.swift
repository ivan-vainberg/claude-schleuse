import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct UTMWorkspaceView: View {
    @ObservedObject var model: GuardModel
    @AppStorage("utmWorkspacePath") private var packagePath = ""

    private var package: URL? {
        packagePath.isEmpty ? nil : URL(fileURLWithPath: packagePath, isDirectory: true)
    }

    var body: some View {
        Form {
            Section("UTM") {
                Button(L("Открыть библиотеку UTM")) { open(nil) }
                LabeledContent(L("Виртуальная машина")) {
                    Text(package?.lastPathComponent ?? L("Не выбрана"))
                    Button(L("Выбрать…")) { selectPackage() }
                }
                if let package {
                    Text(package.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        Button(L("Открыть машину в UTM")) { open(package) }
                            .buttonStyle(.borderedProminent)
                        Button(L("Показать в Finder")) {
                            if isAvailable(package) {
                                NSWorkspace.shared.activateFileViewerSelecting([package])
                            }
                        }
                    }
                }
            }
            Section(L("Сеть виртуальной машины")) {
                if let package {
                    LabeledContent(L("Адаптер UTM"), value: networkConfiguration(at: package))
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        LabeledContent(L("Шлюз UTM"), value: relayStatus(at: context.date))
                    }
                }
                LabeledContent(L("Туннель в госте"), value: L("Проверяется внутри VM"))
                Text(L("Шлюз на Маке не подтверждает маршрут Safari, DNS и UDP внутри гостя."))
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup(L("Порядок новой установки")) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let setupKitURL {
                            Button(L("Показать комплект установки")) {
                                NSWorkspace.shared.activateFileViewerSelecting([setupKitURL.appendingPathComponent("README.md")])
                            }
                        }
                        Text(L("1. Создайте macOS в UTM с одним адаптером Host Only и выберите её пакет выше."))
                        Text(L("2. Подключите профиль Happ «Claude Schleuse VPN - UK · UTM» и установите шлюз на Маке."))
                        Text(L("3. В госте запустите Install Guest Network.command из временной общей папки."))
                        Text(L("4. Запустите Check Guest Network.command, проверьте IP в Safari и удалите общую папку."))
                        Text(L("Регион Google зависит от выходного IP VPN; переустановка macOS его не меняет."))
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .padding(.top, 6)
                }
            }
            Section(L("Защита основного Mac")) {
                LabeledContent(L("Состояние"), value: model.statusTitle)
                if let state = model.state, state.isVPN {
                    LabeledContent(L("Интерфейс VPN"), value: state.currentInterface)
                }
                Text(L("Маршрут гостевой macOS проверяется отдельно."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.utmWorkspaceError { Text(error).foregroundStyle(.red) }
        }.formStyle(.grouped)
    }

    private struct RelayStatus: Decodable {
        let package: String
        let time: TimeInterval
        let status: String
    }

    private var setupKitURL: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("UTMSetup"),
              FileManager.default.fileExists(atPath: url.appendingPathComponent("README.md").path) else { return nil }
        return url
    }

    private func networkConfiguration(at package: URL) -> String {
        let configURL = package.appendingPathComponent("config.plist")
        guard let data = try? Data(contentsOf: configURL),
              let config = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let network = config["Network"] as? [[String: Any]],
              let backend = config["Backend"] as? String else {
            return L("Конфигурация недоступна")
        }
        return backend == "Apple" && network.count == 1 && network[0]["Mode"] as? String == "Host"
            ? L("Apple · один Host Only")
            : L("Нужны Apple и один Host Only")
    }

    private func relayStatus(at date: Date) -> String {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude Schleuse/UTM Network/status.json")
        guard let data = try? Data(contentsOf: url), let report = try? JSONDecoder().decode(RelayStatus.self, from: data),
              report.package == packagePath else { return L("Не настроен для этой машины") }
        guard (0...15).contains(date.timeIntervalSince1970 - report.time) else { return L("Служба шлюза недоступна") }
        switch report.status {
        case "relay": return L("Принимает подключения Host Only")
        case "profile": return L("Закрыт. Выберите профиль Happ для UTM")
        case "guard": return L("Закрыт. Проверьте защиту основного Mac")
        case "forwarding": return L("Закрыт. На Mac включена маршрутизация")
        case "adapter", "bridge": return L("Ожидает сеть Host Only этой машины")
        default: return L("Служба шлюза недоступна")
        }
    }

    private func selectPackage() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "utm") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url, isAvailable(url) else { return }
        packagePath = url.path
        model.utmWorkspaceError = nil
    }

    private func isAvailable(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "utm",
              FileManager.default.isReadableFile(atPath: url.appendingPathComponent("config.plist").path) else {
            model.utmWorkspaceError = L("Машина недоступна. Подключите диск или выберите другой пакет UTM.")
            return false
        }
        return true
    }

    @MainActor private func open(_ url: URL?) {
        model.utmWorkspaceError = nil
        guard let utm = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.utmapp.UTM") else {
            model.utmWorkspaceError = L("Установите UTM в папку «Программы».")
            return
        }
        if let url, !isAvailable(url) { return }
        Task {
            do {
                let config = NSWorkspace.OpenConfiguration()
                if let url {
                    _ = try await NSWorkspace.shared.open([url], withApplicationAt: utm, configuration: config)
                } else {
                    _ = try await NSWorkspace.shared.openApplication(at: utm, configuration: config)
                }
            } catch { model.utmWorkspaceError = error.localizedDescription }
        }
    }
}
