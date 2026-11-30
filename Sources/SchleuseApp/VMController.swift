import AppKit
import Foundation
@preconcurrency import Virtualization
import SchleuseVMCore
import SchleuseCore

#if arch(arm64)
@MainActor
final class VMController: NSObject, ObservableObject, @preconcurrency VZVirtualMachineDelegate {
    static let shared = VMController()
    @Published var directory = VMPreferences.directory.path
    @Published var plan = VMPlan() {
        didSet { if plan.dnsServers != oldValue.dnsServers { dnsInput = plan.dnsServers.joined(separator: ", ") } }
    }
    @Published var dnsInput = "1.1.1.1, 9.9.9.9"
    @Published var imageURL: URL?
    @Published var imageVersion = ""
    @Published var workspace: URL?
    @Published var manifest: VMManifest?
    @Published var virtualMachine: VZVirtualMachine?
    @Published var busy = false
    @Published var running = false
    @Published var paused = false
    @Published var shutdownRequested = false
    @Published var shutdownTimedOut = false
    private var shutdownWait: Task<Void, Never>?
    @Published var progress: Double?
    @Published var installationProgress: VMInstallationProgress?
    @Published var installationFailure: String?
    @Published var installationNotice: String?
    private var installationID = UUID()
    @Published var status = ""
    @Published var error: String?
    @Published var incomingImageBytes: UInt64?
    @Published var storageReady = false
    @Published var loadingStorage = false
    private var storageGeneration = 0
    @Published private(set) var checkingImage = false
    private var storageAccessURL: URL?
    private var storageAccessStarted = false
    let supported = VZVirtualMachine.isSupported
    private var image: VZMacOSRestoreImage?
    private var installer: VZMacOSInstaller?
    private var observation: NSKeyValueObservation?
    private var lease: VMWorkspaceLease?
    private var isolatedLAN: VMIsolatedLAN?
    private var hostVPN: VMHostVPN?
    private var networkSessionID = UUID()
    @Published var internetBlocked = false
    @Published var activeVPNTunnel = ""
    @Published var reconnectingVPN = false
    @Published var vpnCandidates: [String] = []
    private var console: VMConsoleWindow?
    @Published var savingNetwork = false
    @Published var networkMessage = ""
    @Published var networkError: String?
    var networkSettingsChanged: Bool {
        guard let manifest else { return true }
        return plan.network != manifest.plan.network || plan.lanSubnet != manifest.plan.lanSubnet ||
            plan.vpnInterface != manifest.plan.vpnInterface || plan.dnsServers != manifest.plan.dnsServers ||
            plan.dnsOverTCP != manifest.plan.dnsOverTCP
    }
    private var download: VMImageDownload?
    private var latestImage: VZMacOSRestoreImage?
    private var imageTimer: Timer?

    override init() {
        super.init()
        if VMPreferences.defaults.bool(forKey: "installationInProgress") {
            installationProgress = .init(.preparing)
            installationFailure = VML("Предыдущая установка была прервана. Файлы сохранены.")
        }
        // Never touch a removable volume during view creation. A pending macOS
        // privacy decision can block open(2) indefinitely.
        if let bookmark = VMPreferences.defaults.data(forKey: "storageBookmark") {
            Task { await restoreStorage(bookmark) }
        }
        imageTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIncomingImage() }
        }
    }
    private func restoreStorage(_ bookmark: Data) async {
        storageGeneration += 1
        let generation = storageGeneration
        loadingStorage = true
        defer { if generation == storageGeneration { loadingStorage = false } }
        do {
            let url = try await Task.detached(priority: .utility) {
                var stale = false
                return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
            }.value
            guard generation == storageGeneration, url.standardizedFileURL.path == URL(fileURLWithPath: directory).standardizedFileURL.path else { return }
            await useStorage(url, generation: generation)
        } catch { if generation == storageGeneration { self.error = VML("Выберите папку среды, чтобы восстановить доступ.") } }
    }
    private func useStorage(_ url: URL, generation: Int) async {
        if storageAccessStarted { storageAccessURL?.stopAccessingSecurityScopedResource() }
        storageAccessURL = url
        storageAccessStarted = url.startAccessingSecurityScopedResource()
        directory = url.path
        VMPreferences.defaults.set(directory, forKey: "storageDirectory")
        let pending = VMPreferences.defaults.bool(forKey: "installationInProgress")
            ? VMPreferences.defaults.string(forKey: "pendingInstallationWorkspace") : nil
        let saved = pending ?? VMPreferences.defaults.string(forKey: "lastWorkspace")
        do {
            let loaded: VMManifest? = try await Task.detached(priority: .utility) {
                guard let saved, VMStorage.isWithin(URL(fileURLWithPath: saved), directory: url) else { return nil }
                guard FileManager.default.fileExists(atPath: URL(fileURLWithPath: saved).appendingPathComponent(VMStorage.manifestName).path) else { return nil }
                return try VMStorage.read(from: URL(fileURLWithPath: saved))
            }.value
            guard generation == storageGeneration else { return }
            if let loaded, let saved {
                workspace = URL(fileURLWithPath: saved); manifest = loaded; plan = loaded.plan
                if loaded.phase == .ready {
                    installationProgress = .init(.complete, fraction: 1); installationFailure = nil
                    VMPreferences.defaults.set(saved, forKey: "lastWorkspace")
                    VMPreferences.defaults.set(false, forKey: "installationInProgress")
                    VMPreferences.defaults.removeObject(forKey: "pendingInstallationWorkspace")
                } else if loaded.phase == .installing {
                    installationProgress = .init(.installing)
                    installationFailure = VML("Предыдущая установка была прервана. Файлы сохранены.")
                }
            }
            storageReady = true
            checkIncomingImage()
        } catch {
            guard generation == storageGeneration else { return }
            storageReady = false
            self.error = VML("Не удалось открыть папку среды. Выберите её ещё раз.")
        }
    }
    private func checkIncomingImage() {
        guard storageReady, manifest?.phase != .ready, !busy, !checkingImage, imageURL == nil,
              let saved = VMPreferences.defaults.string(forKey: "restoreImage"),
              VMStorage.isWithin(URL(fileURLWithPath: saved), directory: URL(fileURLWithPath: directory)) else { return }
        checkingImage = true
        let generation = storageGeneration
        Task {
            let result = await Task.detached(priority: .utility) { Self.pollImage(at: saved) }.value
            checkingImage = false
            guard generation == storageGeneration, !busy, imageURL == nil else { return }
            incomingImageBytes = result.bytes
            if result.ready { await loadImage(URL(fileURLWithPath: saved)) }
        }
    }
    nonisolated private static func pollImage(at saved: String) -> (ready: Bool, bytes: UInt64?) {
        if FileManager.default.fileExists(atPath: saved) { return (true, nil) }
        var bytes = (try? FileManager.default.attributesOfItem(atPath: saved + ".download")[.size] as? NSNumber)?.uint64Value
        let progressFile = URL(fileURLWithPath: saved + ".progress.json")
        if (try? VMStorage.requireFile(progressFile, maximumBytes: 4096)) != nil,
           let data = try? Data(contentsOf: progressFile),
           let state = try? JSONDecoder().decode(ExternalImageProgress.self, from: data), state.total > 0,
           state.total <= 137_438_953_472, state.received <= state.total {
            bytes = max(bytes ?? 0, state.received)
        }
        return (false, bytes)
    }
    func chooseDirectory() {
        guard !busy, !running, !savingNetwork else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = VML("Выберите папку для виртуальной среды.")
        panel.prompt = VML("Открыть папку")
        panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        storageGeneration += 1
        let generation = storageGeneration
        loadingStorage = true; error = nil; storageReady = false
        Task {
            defer { if generation == storageGeneration { loadingStorage = false } }
            // Ordinary bookmarks preserve the user's file-picker selection. No
            // broad disk permission or private TCC manipulation is requested.
            let bookmark = try? await Task.detached(priority: .utility) {
                try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            }.value
            guard generation == storageGeneration else { return }
            if let bookmark { VMPreferences.defaults.set(bookmark, forKey: "storageBookmark") }
            else { VMPreferences.defaults.removeObject(forKey: "storageBookmark") }
            workspace = nil; manifest = nil
            await useStorage(url, generation: generation)
        }
    }
    func selectImage() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { Task { await loadImage(url) } }
    }
    func loadImage(_ url: URL) async {
        guard !busy else { return }; busy = true; error = nil
        status = VML("Проверяем образ macOS…")
        defer { busy = false }
        do {
            try await Task.detached(priority: .utility) { try VMStorage.requireFile(url) }.value
            let loaded = try await VZMacOSRestoreImage.image(from: url)
            guard loaded.mostFeaturefulSupportedConfiguration != nil else { throw VMStorageError.invalidResources }
            image = loaded; imageURL = url
            VMPreferences.defaults.set(url.path, forKey: "restoreImage")
            let v = loaded.operatingSystemVersion
            imageVersion = "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(loaded.buildVersion))"
            status = VML("Образ готов")
        } catch { self.error = error.localizedDescription }
    }
    func fetchImage() {
        guard storageReady, !loadingStorage, !checkingImage, !busy, incomingImageBytes == nil else { return }; busy = true; error = nil; status = VML("Получаем образ Apple…")
        Task {
            do {
                let latest = try await VZMacOSRestoreImage.latestSupported
                latestImage = latest
                let base = try VMStorage.checkedDirectory(URL(fileURLWithPath: directory))
                let folder = try VMStorage.checkedDirectory(base.appendingPathComponent("Installers", isDirectory: true))
                let build = latest.buildVersion.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                guard !build.isEmpty else { throw VMStorageError.invalidWorkspace }
                let destination = folder.appendingPathComponent("macOS-\(build).ipsw")
                if FileManager.default.fileExists(atPath: destination.path) { busy = false; await loadImage(destination); return }
                let downloader = try VMImageDownload(source: latest.url, destination: destination, progress: { [weak self] value in
                    Task { @MainActor in self?.progress = value }
                }, completion: { [weak self] result in
                    Task { @MainActor in
                        guard let self else { return }
                        self.download = nil; self.progress = nil; self.busy = false
                        switch result {
                        case .success(let url): await self.loadImage(url)
                        case .failure(let error): self.error = error.localizedDescription; self.status = ""
                        }
                    }
                })
                download = downloader; downloader.start()
            } catch { self.error = error.localizedDescription; busy = false; status = "" }
        }
    }
    func cancelDownload() { download?.cancel() }
    var downloading: Bool { download != nil }
    func createAndInstall() {
        guard storageReady, !loadingStorage, !savingNetwork, !busy, !running, manifest?.phase != .ready, let image, let imageURL,
              let requirements = image.mostFeaturefulSupportedConfiguration else { return }
        busy = true; error = nil; progress = nil; installationFailure = nil; installationNotice = nil
        installationProgress = .init(.preparing); status = VML("Создаём виртуальный диск…")
        installationID = UUID()
        VMPreferences.defaults.set(true, forKey: "installationInProgress")
        let operationID = installationID
        let selectedPlan = plan
        let directoryURL = URL(fileURLWithPath: directory)
        let existingWorkspace = workspace
        Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Installing guest macOS")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            defer { VMPreferences.defaults.set(false, forKey: "installationInProgress") }
            var storage: VMInstallationStorage?
            do {
                try selectedPlan.validate(hostMemory: ProcessInfo.processInfo.physicalMemory, hostCPUs: ProcessInfo.processInfo.processorCount,
                    minimumCPUs: requirements.minimumSupportedCPUCount, minimumMemory: requirements.minimumSupportedMemorySize)
                var value = try existingWorkspace.map { try VMStorage.read(from: $0) } ?? VMManifest(plan: selectedPlan, macOSBuild: image.buildVersion)
                if value.phase == .ready, let existingWorkspace {
                    // A completed out-of-process recovery may have replaced an
                    // old incomplete package since the view was last loaded.
                    workspace = existingWorkspace; manifest = value; plan = value.plan
                    installationProgress = .init(.complete, fraction: 1)
                    VMPreferences.defaults.set(existingWorkspace.path, forKey: "lastWorkspace")
                    status = VML("macOS установлена"); busy = false
                    return
                }
                guard value.phase != .ready, value.macOSBuild == image.buildVersion, value.plan.diskGiB == selectedPlan.diskGiB else { throw VMStorageError.invalidResources }
                value.plan = selectedPlan
                let initialValue = value
                // Keep an incomplete destination locked until installation has
                // finished. The verified copier acquires its own leases later.
                if let existingWorkspace { lease = try VMWorkspaceLease(bundle: existingWorkspace) }
                let location = try await Task.detached(priority: .userInitiated) {
                    try VMInstallationStorage.prepare(directory: directoryURL, existing: existingWorkspace, manifest: initialValue)
                }.value
                storage = location
                VMPreferences.defaults.set(location.destination.path, forKey: "pendingInstallationWorkspace")
                workspace = location.destination; manifest = value
                if !location.needsCopy, existingWorkspace == nil { lease = try VMWorkspaceLease(bundle: location.bundle) }
                var stagingLease: VMWorkspaceLease? = location.needsCopy ? try VMWorkspaceLease(bundle: location.bundle) : nil
                defer { withExtendedLifetime(stagingLease) {} }
                let identityExists = [VMStorage.hardwareName, VMStorage.machineName, VMStorage.auxiliaryName]
                    .map { FileManager.default.fileExists(atPath: location.bundle.appendingPathComponent($0).path) }
                if identityExists.allSatisfy({ !$0 }) { try VMConfiguration.prepareIdentity(in: location.bundle, image: image) }
                value.phase = .installing; try VMStorage.write(value, to: location.bundle); manifest = value
                if !location.needsCopy { VMPreferences.defaults.set(location.destination.path, forKey: "lastWorkspace") }
                try await installGuest(in: location.bundle, manifest: value, imageURL: imageURL, operationID: operationID)
                value.phase = .ready; try VMStorage.write(value, to: location.bundle)
                stagingLease = nil; lease = nil
                if location.needsCopy {
                    acceptInstallationProgress(.init(.copying), operationID: operationID)
                    let controller = self
                    try await Task.detached(priority: .userInitiated) {
                        try VMInstalledWorkspaceCopy.copy(from: location.bundle, to: location.destination) { point in
                            Task { @MainActor in controller.acceptInstallationProgress(point, operationID: operationID) }
                        }
                    }.value
                }
                acceptInstallationProgress(.init(.finalizing), operationID: operationID)
                do { try await Task.detached(priority: .utility) { try location.close(removeTemporaryFiles: true) }.value }
                catch { installationNotice = VML("Среда готова. Временный образ сохранён: не удалось завершить очистку.") }
                storage = nil
                workspace = location.destination; manifest = value
                VMPreferences.defaults.set(location.destination.path, forKey: "lastWorkspace")
                VMPreferences.defaults.removeObject(forKey: "pendingInstallationWorkspace")
                installationProgress = .init(.complete, fraction: 1)
                status = VML("macOS установлена"); busy = false
            } catch {
                installationFailure = error.localizedDescription; self.error = nil; progress = nil
                observation = nil; installer = nil; virtualMachine = nil; lease = nil
                if var value = manifest {
                    value.phase = .failed; manifest = value
                    if let bundle = storage?.bundle, (try? VMStorage.read(from: bundle).phase) != .ready {
                        try? VMStorage.write(value, to: bundle)
                    }
                }
                if let storage {
                    _ = try? await Task.detached(priority: .utility) { try storage.close(removeTemporaryFiles: false) }.value
                    // Do not reuse a partial mounted path on the next attempt.
                    workspace = existingWorkspace
                }
                status = ""; busy = false
            }
        }
    }
    private func acceptInstallationProgress(_ point: VMInstallationProgress, operationID: UUID) {
        guard operationID == installationID, point.follows(installationProgress) else { return }
        installationProgress = point
    }
    private func installGuest(in bundle: URL, manifest: VMManifest, imageURL: URL, operationID: UUID) async throws {
        defer { observation = nil; installer = nil; virtualMachine = nil }
        // The temporary installation machine is offline even when the selected
        // normal-boot plan uses the private LAN.
        var installation = manifest; installation.plan.network = .disconnected
        let configuration = try VMConfiguration.make(bundle: bundle, manifest: installation)
        let machine = VZVirtualMachine(configuration: configuration)
        machine.delegate = self; virtualMachine = machine
        let newInstaller = VZMacOSInstaller(virtualMachine: machine, restoringFromImageAt: imageURL)
        installer = newInstaller; status = VML("Устанавливаем macOS…")
        acceptInstallationProgress(.init(.installing, fraction: 0), operationID: operationID)
        observation = newInstaller.progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] p, _ in
            let fraction = p.fractionCompleted
            Task { @MainActor in self?.acceptInstallationProgress(.init(.installing, fraction: fraction), operationID: operationID) }
        }
        try await newInstaller.install()
    }
    func openWorkspace() {
        guard !busy, !running, !loadingStorage, !savingNetwork else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            loadingStorage = true
            Task {
            defer { loadingStorage = false }
            do {
                let value = try await Task.detached(priority: .utility) {
                    let value = try VMStorage.read(from: url)
                    try VMStorage.validateFiles(in: url, manifest: value)
                    return value
                }.value
                guard value.phase == .ready else { throw VMStorageError.invalidWorkspace }
                workspace = url; manifest = value; plan = value.plan; error = nil; status = ""; storageReady = true
                installationProgress = .init(.complete, fraction: 1); installationFailure = nil; installationNotice = nil
                VMPreferences.defaults.set(url.path, forKey: "lastWorkspace")
                VMPreferences.defaults.set(false, forKey: "installationInProgress")
                VMPreferences.defaults.removeObject(forKey: "pendingInstallationWorkspace")
            } catch { self.error = error.localizedDescription }
            }
        }
    }
    func newWorkspace() {
        guard !busy, !running, !loadingStorage, !savingNetwork else { return }
        workspace = nil; manifest = nil; status = ""; error = nil
        installationProgress = nil; installationFailure = nil; installationNotice = nil
        VMPreferences.defaults.removeObject(forKey: "lastWorkspace")
        VMPreferences.defaults.set(false, forKey: "installationInProgress")
        VMPreferences.defaults.removeObject(forKey: "pendingInstallationWorkspace")
    }
    func start() {
        guard storageReady, !loadingStorage, !savingNetwork, !busy, !running, let workspace, var value = manifest, value.phase == .ready else { return }
        busy = true; error = nil
        networkSessionID = UUID(); internetBlocked = false; activeVPNTunnel = ""
        let networkID = networkSessionID
        shutdownWait?.cancel(); shutdownWait = nil; shutdownRequested = false; shutdownTimedOut = false
        Task {
            do {
                try plan.validate(hostMemory: ProcessInfo.processInfo.physicalMemory, hostCPUs: ProcessInfo.processInfo.processorCount)
                value.plan = plan
                lease = try VMWorkspaceLease(bundle: workspace)
                if plan.network == .isolatedLAN {
                    isolatedLAN = try VMIsolatedLAN(configuration: VMLANConfiguration(subnet: plan.lanSubnet), identifier: value.identifier)
                } else if plan.network == .hostVPN {
                    let selectedPlan = plan, identifier = value.identifier
                    let connection = try await Task.detached(priority: .userInitiated) {
                        let pin = try Self.selectedPin(for: selectedPlan)
                        let backend = try VMHostVPN(configuration: VMLANConfiguration(subnet: selectedPlan.lanSubnet), identifier: identifier,
                            pin: pin, dnsServers: selectedPlan.dnsServers, dnsOverTCP: selectedPlan.dnsOverTCP) { [weak self] reason in
                                Task { @MainActor in self?.vpnBlocked(reason, session: networkID) }
                            }
                        return (backend, pin.name)
                    }.value
                    hostVPN = connection.0; activeVPNTunnel = connection.1
                }
                let configuration = try VMConfiguration.make(bundle: workspace, manifest: value, isolatedLAN: isolatedLAN, hostVPN: hostVPN)
                try VMStorage.write(value, to: workspace); manifest = value
                let machine = VZVirtualMachine(configuration: configuration)
                machine.delegate = self; virtualMachine = machine
                try await machine.start()
                running = true; paused = false; busy = false; status = VML("Среда работает")
                console = VMConsoleWindow(machine: machine, owner: self)
                console?.present()
                pauseForVPNLoss()
            } catch {
                self.error = vpnError(error); busy = false; virtualMachine = nil; lease = nil
                isolatedLAN?.stop(); isolatedLAN = nil; hostVPN?.stop(); hostVPN = nil; activeVPNTunnel = ""
                networkSessionID = UUID()
            }
        }
    }
    func showConsole() { guard running else { return }; console?.present() }
    func pauseOrResume() {
        guard !busy, running, !shutdownRequested, !(paused && internetBlocked && plan.network == .hostVPN), let virtualMachine else { return }; busy = true; console?.update()
        Task {
            do {
                if paused { try await virtualMachine.resume() } else { try await virtualMachine.pause() }
                paused.toggle(); status = VML(paused ? "Среда приостановлена" : "Среда работает")
            } catch { self.error = error.localizedDescription }
            busy = false
            console?.update()
            pauseForVPNLoss()
        }
    }
    func requestShutdown() {
        guard !busy, running, !shutdownRequested, let virtualMachine else { return }
        busy = true; error = nil; shutdownTimedOut = false; console?.update()
        Task {
            do {
                if paused { try await virtualMachine.resume(); paused = false }
                try virtualMachine.requestStop()
                shutdownRequested = true; status = VML("Ожидаем завершение macOS…")
                shutdownWait?.cancel()
                shutdownWait = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                    guard let self, running, shutdownRequested else { return }
                    shutdownTimedOut = true
                    status = VML("macOS не ответила на запрос выключения.")
                    console?.update()
                }
            } catch {
                self.error = error.localizedDescription
                shutdownRequested = true; shutdownTimedOut = true
                status = VML("macOS не ответила на запрос выключения.")
            }
            busy = false; console?.update()
        }
    }
    func forceStop() {
        guard !busy, running, let virtualMachine else { return }
        let alert = NSAlert(); alert.messageText = VML("Принудительно выключить среду?")
        alert.informativeText = VML("Несохранённые данные гостевой системы могут быть потеряны.")
        alert.addButton(withTitle: VML("Отмена")); alert.addButton(withTitle: VML("Выключить"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }; busy = true
        Task {
            do { try await virtualMachine.stop(); stopped() } catch { self.error = error.localizedDescription; busy = false }
        }
    }
    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        if installer == nil, running, self.virtualMachine === virtualMachine { stopped() }
    }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        if installer == nil, running, self.virtualMachine === virtualMachine { self.error = error.localizedDescription; stopped() }
    }
    private func stopped() {
        running = false; paused = false; busy = false
        shutdownWait?.cancel(); shutdownWait = nil; shutdownRequested = false; shutdownTimedOut = false
        console?.detach(); console = nil
        virtualMachine = nil; lease = nil; isolatedLAN?.stop(); isolatedLAN = nil; status = VML("Среда выключена")
        hostVPN?.stop(); hostVPN = nil; activeVPNTunnel = ""; internetBlocked = false; reconnectingVPN = false; networkSessionID = UUID()
    }
    nonisolated private static func selectedPin(for plan: VMPlan) throws -> VMVPNPin {
        guard #available(macOS 26, *) else { throw VMHostVPNError.unavailable }
        let name = plan.vpnInterface.isEmpty ? NetworkGuard.shared.checkRoute(target: "1.1.1.1").interface : plan.vpnInterface
        return try VMVPNPin.capture(name)
    }
    func refreshVPNTunnels() {
        Task {
            let names = await Task.detached(priority: .utility) {
                VMVPNPin.availableNames()
            }.value
            vpnCandidates = names
        }
    }
    private func vpnBlocked(_ reason: String, session: UUID) {
        guard session == networkSessionID else { return }
        internetBlocked = true; networkError = VML("VPN изменился. Интернет среды заблокирован. Подключите VPN и нажмите «Переподключить».")
        console?.update()
        GuardModel.shared.notificationManager.workspaceBlocked(enabled: GuardModel.shared.notificationsEnabled)
        pauseForVPNLoss()
    }
    private func pauseForVPNLoss() {
        guard plan.network == .hostVPN, internetBlocked, running, !paused, !busy,
              !shutdownRequested, let machine = virtualMachine else { return }
        let session = networkSessionID
        busy = true; console?.update()
        Task {
            do {
                try await machine.pause()
                guard session == networkSessionID else { return }
                paused = true; status = VML("Среда приостановлена после потери VPN")
            } catch {
                if session == networkSessionID { self.error = VML("Не удалось приостановить среду. Интернет остаётся заблокированным.") }
            }
            if session == networkSessionID { busy = false; console?.update() }
        }
    }
    func reconnectWorkspaceVPN() {
        guard running, !busy, !reconnectingVPN, let backend = hostVPN else { return }
        reconnectingVPN = true; networkError = nil
        let selectedPlan = plan, session = networkSessionID
        Task {
            defer { reconnectingVPN = false }
            do {
                let name = try await Task.detached(priority: .utility) {
                    let pin = try Self.selectedPin(for: selectedPlan)
                    try backend.reconnect(pin: pin)
                    return pin.name
                }.value
                guard session == networkSessionID else { return }
                activeVPNTunnel = name; internetBlocked = false; networkMessage = VML("Туннель подключён")
                console?.update()
            } catch { if session == networkSessionID { internetBlocked = true; networkError = vpnError(error); console?.update() } }
        }
    }
    func addHappProfile() {
        do {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "su.ffg.happ") else {
                networkError = VML("Happ не установлен. Можно использовать другой VPN с системным туннелем."); return
            }
            let link = try HappRoutingProfile.addURL()
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([link], withApplicationAt: app, configuration: configuration) { _, _ in }
            networkMessage = VML("Профиль передан в Happ. Для его применения выберите Claude Schleuse VPN и переподключите VPN.")
        } catch { networkError = error.localizedDescription }
    }
    private func vpnError(_ error: Error) -> String {
        guard let value = error as? VMHostVPNError else { return error.localizedDescription }
        switch value {
        case .unavailable: return VML("Интернет через VPN основного Mac требует macOS 26 или новее.")
        case .invalidTunnel: return VML("Подключите VPN с системным туннелем. Прокси браузера не подходит.")
        case .invalidDNS: return VML("Укажите от одного до четырёх публичных IPv4-адресов DNS.")
        case .tunnelChanged: return VML("VPN изменился. Интернет среды заблокирован. Подключите VPN и нажмите «Переподключить».")
        case .transport: return VML("Сеть среды остановлена. Прямой выход заблокирован.")
        case .system(let code): return VML("Не удалось подключить виртуальную сеть.") + " (\(code))"
        }
    }
    func saveNetworkSettings() {
        guard !busy, !running, !loadingStorage, !savingNetwork else { return }
        do {
            let subnet: VMLANConfiguration
            if let parsed = try? VMLANConfiguration(subnet: plan.lanSubnet) { subnet = parsed }
            else if plan.network == .disconnected { subnet = try VMLANConfiguration() }
            else { throw VMStorageError.invalidNetwork }
            plan.lanSubnet = subnet.subnet
            try plan.validateNetwork()
            networkError = nil; networkMessage = ""
            guard let workspace, manifest != nil else { networkMessage = VML("Сеть будет сохранена при создании среды."); return }
            let selectedPlan = plan
            savingNetwork = true
            Task {
                defer { savingNetwork = false }
                do {
                    let updated = try await Task.detached(priority: .utility) {
                        let lease = try VMWorkspaceLease(bundle: workspace)
                        defer { withExtendedLifetime(lease) {} }
                        var value = try VMStorage.read(from: workspace)
                        value.plan.network = selectedPlan.network; value.plan.lanSubnet = subnet.subnet
                        value.plan.vpnInterface = selectedPlan.vpnInterface; value.plan.dnsServers = selectedPlan.dnsServers
                        value.plan.dnsOverTCP = selectedPlan.dnsOverTCP
                        try VMStorage.write(value, to: workspace)
                        return value
                    }.value
                    manifest = updated; networkMessage = VML("Настройки сети сохранены")
                } catch { networkError = error.localizedDescription }
            }
        } catch { networkError = error is VMHostVPNError ? vpnError(error) : VML("Укажите частную подсеть .0/24, например 192.168.231.0/24.") }
    }
}
private struct ExternalImageProgress: Decodable { let received: UInt64; let total: UInt64 }
#endif
