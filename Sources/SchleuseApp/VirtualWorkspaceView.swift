import AppKit
import SwiftUI
import SchleuseVMCore
@preconcurrency import Virtualization

#if arch(arm64)
struct VirtualWorkspaceView: View {
    @StateObject private var model = VMController.shared
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(VML("Виртуальная среда")).font(.headline)
                Spacer()
                if model.running {
                    Button(VML("Открыть окно среды")) { model.showConsole() }.buttonStyle(.borderedProminent)
                    Menu(VML("Ещё")) {
                        Button(VML(model.paused ? "Продолжить" : "Пауза")) { model.pauseOrResume() }.disabled(model.shutdownRequested)
                        Button(VML("Завершить macOS")) { model.requestShutdown() }.disabled(model.shutdownRequested)
                        Button(VML("Принудительно выключить")) { model.forceStop() }
                    }.fixedSize().disabled(model.busy)
                } else if model.manifest?.phase == .ready {
                    Button(VML("Запустить среду")) { model.start() }
                        .buttonStyle(.borderedProminent).disabled(model.busy || model.loadingStorage)
                    Menu(VML("Ещё")) {
                        Button(VML("Открыть другую среду…")) { model.openWorkspace() }
                        Button(VML("Новая среда")) { model.newWorkspace() }
                    }.fixedSize().disabled(model.busy || model.loadingStorage)
                } else {
                    Button(VML("Открыть среду…")) { model.openWorkspace() }.disabled(model.busy || model.loadingStorage || model.savingNetwork)
                    if model.workspace != nil { Button(VML("Новая среда")) { model.newWorkspace() }.disabled(model.busy || model.loadingStorage || model.savingNetwork) }
                }
            }.padding(14)
            Divider()
            if model.running, model.shutdownRequested {
                HStack {
                    if !model.shutdownTimedOut { ProgressView().controlSize(.small) }
                    Text(model.status).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.shutdownTimedOut {
                        Button(VML("Принудительно выключить")) { model.forceStop() }.disabled(model.busy)
                    }
                }.padding(14)
                Divider()
            }
            if model.busy || model.installationProgress != nil {
                    VMInstallationProgressView(
                        title: operationTitle, fraction: model.installationProgress?.fraction ?? model.progress,
                        detail: operationDetail, failure: model.installationFailure, notice: model.installationNotice,
                        complete: model.installationProgress?.stage == .complete,
                        cancel: model.downloading ? { model.cancelDownload() } : nil,
                        start: nil)
                        .padding(14)
                    Divider()
                }
                Form {
                    if !model.storageReady {
                        Section {
                            Text(VML("Откройте папку среды через окно выбора macOS."))
                            Button(VML("Открыть папку среды…")) { model.chooseDirectory() }
                                .buttonStyle(.borderedProminent).disabled(model.busy)
                            if model.loadingStorage { ProgressView().controlSize(.small) }
                        }
                    }
                    if !model.supported { Text(VML("Виртуализация недоступна на этом Mac.")).foregroundStyle(.red) }
                    Section(VML("Хранилище")) {
                        LabeledContent(VML("Папка для новых сред")) {
                            Text(model.directory).textSelection(.enabled).lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
                            Button(VML("Выбрать…")) { model.chooseDirectory() }.disabled(model.busy || model.loadingStorage || model.workspace != nil)
                        }
                        if let workspace = model.workspace { LabeledContent(VML("Текущая среда"), value: workspace.path).textSelection(.enabled).lineLimit(2).truncationMode(.middle) }
                    }
                    Section(VML("Параметры среды")) {
                        Stepper("CPU: \(model.plan.cpuCount)", value: $model.plan.cpuCount, in: 2...max(2, min(16, ProcessInfo.processInfo.processorCount - 2)))
                        Stepper(VML("Память") + ": \(model.plan.memoryGiB) GiB", value: $model.plan.memoryGiB, in: 4...max(4, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) - 4))
                        Stepper(VML("Виртуальный диск") + ": \(model.plan.diskGiB) GiB", value: $model.plan.diskGiB, in: 64...512, step: 16).disabled(model.workspace != nil)
                        LabeledContent(VML("Язык гостевой macOS"), value: "English")
                    }.disabled(model.running || model.busy || model.loadingStorage || !model.storageReady || model.savingNetwork)
                    Section(VML("Сеть среды")) {
                        Picker(VML("Подключение"), selection: $model.plan.network) {
                            Text(VML("Без сети")).tag(VMNetworkMode.disconnected)
                            Text(VML("Изолированная LAN")).tag(VMNetworkMode.isolatedLAN)
                        }
                        if model.plan.network == .isolatedLAN {
                            TextField(VML("Подсеть LAN"), text: $model.plan.lanSubnet).textFieldStyle(.roundedBorder)
                                .onSubmit { model.saveNetworkSettings() }
                            if let configuration = try? VMLANConfiguration(subnet: model.plan.lanSubnet) {
                                LabeledContent(VML("Адрес среды"), value: configuration.guestAddress)
                                LabeledContent(VML("Виртуальный шлюз"), value: configuration.gatewayAddress)
                            }
                            LabeledContent(VML("Состояние"), value: VML(model.running ? (model.paused ? "Среда приостановлена" : "Среда работает") : "Среда не запущена"))
                            LabeledContent(VML("Интернет"), value: VML("Отключён"))
                            LabeledContent(VML("Внешний DNS и IPv6"), value: VML("Отключены"))
                            LabeledContent(VML("Домашняя сеть и основной Mac"), value: VML("Доступ закрыт"))
                            Text(VML("Виртуальная сеть только между средой и встроенным шлюзом. Настройки Happ не меняются."))
                                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(VML("Сетевой адаптер гостя отключён."))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        HStack {
                            if model.networkSettingsChanged, model.manifest != nil { Text(VML("Есть несохранённые изменения")).foregroundStyle(.secondary) }
                            else if !model.networkMessage.isEmpty { Text(model.networkMessage).foregroundStyle(.secondary) }
                            Spacer()
                            Button(VML("Сохранить сеть")) { model.saveNetworkSettings() }.disabled(!model.networkSettingsChanged)
                        }
                        if let error = model.networkError { Text(error).foregroundStyle(.red) }
                    }.disabled(model.busy || model.running || model.loadingStorage || !model.storageReady || model.savingNetwork)
                    if model.manifest?.phase != .ready {
                        Section(VML("Установка macOS")) {
                            LabeledContent(VML("Образ"), value: model.imageVersion.isEmpty ? VML("Не выбран") : model.imageVersion)
                            if let bytes = model.incomingImageBytes {
                                Text(VML("Образ скачивается") + ": " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Button(VML("Выбрать IPSW…")) { model.selectImage() }
                                Button(VML("Скачать с Apple")) { model.fetchImage() }.disabled(model.incomingImageBytes != nil || model.checkingImage)
                                Spacer()
                                Button(VML("Создать и установить")) { model.createAndInstall() }
                                    .buttonStyle(.borderedProminent).disabled(model.imageURL == nil || !model.supported)
                            }.disabled(model.busy || model.loadingStorage || !model.storageReady)
                        }
                    }
                    if model.manifest?.phase == .failed {
                        Text(VML("Установка не завершена. Файлы сохранены; можно создать новую среду.")).foregroundStyle(.secondary)
                    }
                    if !model.busy, model.installationProgress == nil, !model.status.isEmpty { Text(model.status).foregroundStyle(.secondary) }
                    if let error = model.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    Text(VML("Общие папки, буфер обмена, камера, микрофон и физические диски не передаются в среду."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }.formStyle(.grouped)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var operationTitle: String {
        if model.installationFailure != nil { return VML("Установка не завершена") }
        guard let point = model.installationProgress else { return model.status }
        switch point.stage {
        case .preparing: return VML("Подготовка к установке")
        case .installing: return VML("Установка macOS")
        case .copying: return VML("Перенос среды на выбранный диск")
        case .flushing: return VML("Завершение записи на диск")
        case .verifying: return VML("Проверка записанных данных")
        case .finalizing: return VML("Завершение установки")
        case .complete: return VML("macOS установлена")
        }
    }
    private var operationDetail: String? {
        guard let point = model.installationProgress,
              let completed = point.completedBytes, let total = point.totalBytes, total > 0 else { return nil }
        let done = ByteCountFormatter.string(fromByteCount: Int64(completed), countStyle: .file)
        let all = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        return done + " / " + all
    }
}
#else
struct VirtualWorkspaceView: View {
    var body: some View {
        Text(L("Для гостевой macOS нужен Mac с Apple silicon.")).padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
