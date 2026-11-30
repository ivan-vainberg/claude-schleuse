import AppKit
import SwiftUI
import SchleuseVMCore
@preconcurrency import Virtualization

@main
struct SchleuseVMApp: App {
    @NSApplicationDelegateAdaptor(VMAppDelegate.self) var delegate
    var body: some Scene {
        WindowGroup("Claude Schleuse") {
            #if arch(arm64)
            VMRootView(model: VMController.shared)
            #else
            Text(VML("Для гостевой macOS нужен Mac с Apple silicon.")).padding(30)
            #endif
        }
    }
}
@MainActor
final class VMAppDelegate: NSObject, NSApplicationDelegate {
    private var reopenedWindow: NSWindow?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if arch(arm64)
        let model = VMController.shared
        if model.running || model.busy {
            let alert = NSAlert(); alert.messageText = VML("Виртуальная среда ещё работает")
            alert.informativeText = VML("Сначала завершите гостевую macOS или дождитесь окончания операции.")
            alert.addButton(withTitle: VML("ОК")); alert.runModal()
            return .terminateCancel
        }
        #endif
        return .terminateNow
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        if let window = sender.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil); sender.activate(ignoringOtherApps: true); return true
        }
        #if arch(arm64)
        do {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Claude Schleuse"; window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: VMRootView(model: VMController.shared))
            reopenedWindow = window; window.center(); window.makeKeyAndOrderFront(nil)
        }
        #endif
        sender.activate(ignoringOtherApps: true); return true
    }
}
#if arch(arm64)
struct VMRootView: View {
    @ObservedObject var model: VMController
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(VML("Виртуальная среда")).font(.headline)
                Spacer()
                if model.running {
                    Text(VML(model.plan.network == .disconnected ? "Без сети" : "Интернет · NAT")).foregroundStyle(.secondary)
                    Button(VML(model.paused ? "Продолжить" : "Пауза")) { model.pauseOrResume() }.disabled(model.busy)
                    Button(VML("Завершить macOS")) { model.requestShutdown() }.disabled(model.busy || model.paused)
                    Menu(VML("Ещё")) { Button(VML("Принудительно выключить")) { model.forceStop() } }.disabled(model.busy)
                } else {
                    Button(VML("Открыть среду…")) { model.openWorkspace() }.disabled(model.busy)
                    if model.workspace != nil { Button(VML("Новая среда")) { model.newWorkspace() }.disabled(model.busy) }
                }
            }.padding(14)
            Divider()
            if model.running, let machine = model.virtualMachine {
                GuestDisplay(machine: machine).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    if !model.supported { Text(VML("Виртуализация недоступна на этом Mac.")).foregroundStyle(.red) }
                    Section(VML("Хранилище")) {
                        LabeledContent(VML("Папка для новых сред")) {
                            Text(model.directory).textSelection(.enabled).foregroundStyle(.secondary)
                            Button(VML("Выбрать…")) { model.chooseDirectory() }.disabled(model.busy || model.workspace != nil)
                        }
                        if let workspace = model.workspace { LabeledContent(VML("Текущая среда"), value: workspace.path).textSelection(.enabled) }
                    }
                    Section(VML("Параметры среды")) {
                        Stepper("CPU: \(model.plan.cpuCount)", value: $model.plan.cpuCount, in: 2...max(2, min(16, ProcessInfo.processInfo.processorCount - 2)))
                        Stepper(VML("Память") + ": \(model.plan.memoryGiB) GiB", value: $model.plan.memoryGiB, in: 4...max(4, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) - 4))
                        Stepper(VML("Виртуальный диск") + ": \(model.plan.diskGiB) GiB", value: $model.plan.diskGiB, in: 64...512, step: 16).disabled(model.workspace != nil)
                        LabeledContent(VML("Язык гостевой macOS"), value: "English")
                        Picker(VML("Сеть гостя"), selection: $model.plan.network) {
                            Text(VML("Без сети")).tag(VMNetworkMode.disconnected)
                            Text(VML("Интернет · NAT")).tag(VMNetworkMode.nat)
                        }
                        if model.plan.network == .nat {
                            Text(VML("NAT даёт доступ в Интернет и локальную сеть. VPN и защиту ИИ-сервисов настройте внутри гостевой macOS."))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }.disabled(model.busy)
                    if model.manifest?.phase != .ready {
                        Section(VML("Установка macOS")) {
                            LabeledContent(VML("Образ"), value: model.imageVersion.isEmpty ? VML("Не выбран") : model.imageVersion)
                            if let bytes = model.incomingImageBytes {
                                Text(VML("Образ скачивается") + ": " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Button(VML("Выбрать IPSW…")) { model.selectImage() }
                                Button(VML("Скачать с Apple")) { model.fetchImage() }.disabled(model.incomingImageBytes != nil)
                                Spacer()
                                Button(VML("Создать и установить")) { model.createAndInstall() }
                                    .buttonStyle(.borderedProminent).disabled(model.imageURL == nil || !model.supported)
                            }.disabled(model.busy)
                        }
                    } else if model.manifest?.phase == .ready {
                        Button(VML("Запустить среду")) { model.start() }.buttonStyle(.borderedProminent).disabled(model.busy)
                    }
                    if model.manifest?.phase == .failed {
                        Text(VML("Установка не завершена. Файлы сохранены; можно создать новую среду.")).foregroundStyle(.secondary)
                    }
                    if model.busy {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.status)
                            if let progress = model.progress { ProgressView(value: progress).progressViewStyle(.linear) }
                            else { ProgressView().controlSize(.small) }
                            if model.downloading { Button(VML("Отменить скачивание")) { model.cancelDownload() } }
                        }
                    } else if !model.status.isEmpty { Text(model.status).foregroundStyle(.secondary) }
                    if let error = model.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    Text(VML("Общие папки, буфер обмена, камера, микрофон и физические диски не передаются в среду."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }.formStyle(.grouped)
            }
            Divider()
            Link(VML("Вайнберг"), destination: URL(string: "https://xn--80acbgjw2a0a.xn--p1ai")!)
                .font(.system(size: 11)).padding(10)
        }.frame(minWidth: 920, minHeight: 680)
    }
}
struct GuestDisplay: NSViewRepresentable {
    let machine: VZVirtualMachine
    func makeNSView(context: Context) -> VZVirtualMachineView {
        let view = VZVirtualMachineView(); view.virtualMachine = machine; view.capturesSystemKeys = false
        if #available(macOS 14, *) { view.automaticallyReconfiguresDisplay = true }
        return view
    }
    func updateNSView(_ view: VZVirtualMachineView, context: Context) { view.virtualMachine = machine }
}
#endif
