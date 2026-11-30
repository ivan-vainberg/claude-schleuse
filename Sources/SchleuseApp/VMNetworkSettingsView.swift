import SwiftUI
import SchleuseVMCore

#if arch(arm64)
struct VMNetworkSettingsView: View {
    @ObservedObject var model: VMController
    private var locked: Bool { model.busy || model.running || model.loadingStorage || !model.storageReady || model.savingNetwork }
    private var dnsEdited: Bool { model.dnsInput != model.plan.dnsServers.joined(separator: ", ") }
    var body: some View {
        Section(VML("Сеть среды")) {
            Picker(VML("Подключение"), selection: $model.plan.network) {
                Text(VML("Без сети")).tag(VMNetworkMode.disconnected)
                Text(VML("Изолированная LAN")).tag(VMNetworkMode.isolatedLAN)
                if #available(macOS 26, *) { Text(VML("VPN основного Mac")).tag(VMNetworkMode.hostVPN) }
            }.disabled(locked)
            if model.plan.network == .hostVPN {
                LabeledContent(VML("Интернет")) {
                    Text(VML(model.running ? model.internetBlocked ? "Заблокирован" : "Туннель подключён" : "Подключится при запуске"))
                        .foregroundStyle(model.internetBlocked ? Color.red : Color.secondary)
                }
                if model.running {
                    LabeledContent(VML("Туннель")) {
                        Text(model.activeVPNTunnel).monospaced()
                        Button(VML("Переподключить")) { model.reconnectWorkspaceVPN() }
                            .disabled(model.busy || model.reconnectingVPN)
                        if model.reconnectingVPN { ProgressView().controlSize(.small) }
                    }
                    if model.paused {
                        HStack {
                            Text(VML("Среда приостановлена")).foregroundStyle(.secondary)
                            Spacer()
                            Button(VML("Продолжить")) { model.pauseOrResume() }
                                .disabled(model.busy || model.internetBlocked || model.reconnectingVPN || model.shutdownRequested)
                        }
                    }
                }
                Text(VML("При потере туннеля Интернет блокируется. Для возобновления нажмите «Переподключить»."))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(VML("В VPN-клиенте нужен режим всего трафика без прямых исключений. Он действует и на основной Mac."))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup(VML("Настройка Happ")) {
                    Text(VML("Для JSON-конфигураций Happ обычные профили не применяются. Нужна отдельная JSON-конфигурация без прямых выходов."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(VML("Добавьте отдельный профиль Claude Schleuse VPN. Текущий профиль сохранится; выберите новый в Happ и переподключите VPN. После работы можно вернуть прежний."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(VML("Добавить профиль в Happ")) { model.addHappProfile() }
                }
            } else if model.plan.network == .isolatedLAN {
                LabeledContent(VML("Интернет"), value: VML("Отключён"))
                Text(VML("Виртуальная сеть только между средой и встроенным шлюзом. Настройки Happ не меняются."))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(VML("Сетевой адаптер гостя отключён.")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if model.plan.network != .disconnected {
                LabeledContent(VML("Домашняя сеть и основной Mac"), value: VML("Доступ закрыт"))
                LabeledContent("IPv6", value: VML("Отключён"))
                DisclosureGroup(VML("Параметры сети")) {
                    TextField(VML("Подсеть LAN"), text: $model.plan.lanSubnet).textFieldStyle(.roundedBorder).disabled(locked)
                    if let configuration = try? VMLANConfiguration(subnet: model.plan.lanSubnet) {
                        LabeledContent(VML("Адрес среды"), value: configuration.guestAddress)
                        LabeledContent(VML("Виртуальный шлюз"), value: configuration.gatewayAddress)
                    }
                    if model.plan.network == .hostVPN {
                        HStack {
                            Picker(VML("Туннель VPN"), selection: $model.plan.vpnInterface) {
                                Text(VML("Автоматически")).tag("")
                                ForEach(model.vpnCandidates, id: \.self) { Text($0).tag($0) }
                                if !model.plan.vpnInterface.isEmpty, !model.vpnCandidates.contains(model.plan.vpnInterface) {
                                    Text(model.plan.vpnInterface).tag(model.plan.vpnInterface)
                                }
                            }.disabled(locked)
                            Button(VML("Обновить")) { model.refreshVPNTunnels() }
                        }
                        TextField("DNS", text: $model.dnsInput).textFieldStyle(.roundedBorder).disabled(locked)
                        Toggle(VML("DNS по TCP"), isOn: $model.plan.dnsOverTCP).disabled(locked)
                        Text(VML("Публичные IPv4-адреса через запятую. TCP подходит для VPN без поддержки UDP."))
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !model.running {
                HStack {
                    if model.networkSettingsChanged || dnsEdited, model.manifest != nil {
                        Text(VML("Есть несохранённые изменения")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(VML("Сохранить сеть")) {
                        if model.plan.network == .hostVPN {
                            model.plan.dnsServers = model.dnsInput.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        model.saveNetworkSettings()
                        model.dnsInput = model.plan.dnsServers.joined(separator: ", ")
                    }.disabled(locked || !(model.networkSettingsChanged || dnsEdited))
                }
            }
            if !model.networkMessage.isEmpty { Text(model.networkMessage).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let error = model.networkError { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .onAppear { model.refreshVPNTunnels() }
    }
}
#endif
