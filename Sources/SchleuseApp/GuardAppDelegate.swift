import AppKit
import SwiftUI
import SchleuseCore
import Combine

@MainActor
final class GuardAppDelegate: NSObject, NSApplicationDelegate {
    private var decidingExit = false
    private var reopenedWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var lastStatusColor: NSColor?
    private var statusSubscription: AnyCancellable?
    private var initiallyPresented = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification, object: nil)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.setAccessibilityLabel(L("Claude Schleuse"))
        statusItem = item
        updateStatusMenu()
        statusSubscription = GuardModel.shared.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.updateStatusMenu()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(languageChanged), name: .schleuseLanguageChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showAbout), name: .schleuseShowAbout, object: nil)
        GuardModel.shared.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        GuardModel.shared.continueApprovedInstallation()
    }

    func prepareInitialPresentation() {
        guard !initiallyPresented else { return }
        initiallyPresented = true
        guard !GuardModel.shared.isPreview, GuardModel.shared.startMinimized, SchleuseClient.isDaemonInstalled else { return }
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
            NSApp.windows.filter { ["Claude Schleuse", "Claude Schleuse"].contains($0.title) }.forEach { $0.orderOut(nil) }
        }
    }

    private func updateStatusMenu() {
        let model = GuardModel.shared
        let color = model.protectionColor
        if lastStatusColor?.isEqual(color) != true {
            // Non-template vector drawing preserves the status colour in the
            // menu bar instead of macOS turning it into a monochrome symbol.
            statusItem?.button?.image = SVGReader.menuBarImage(color: color, template: false)
            lastStatusColor = color
        }
        statusItem?.button?.setAccessibilityLabel(L("Claude Schleuse: ") + model.statusTitle)
        if let menu = statusItem?.menu {
            for item in menu.items { if let key = item.representedObject as? String { item.title = L(key) } }
            menu.items.first?.title = model.statusTitle
            menu.item(withTag: 1)?.isEnabled = model.state?.isGuardActive == true && !model.busy
            statusItem?.button?.toolTip = L("Claude Schleuse: ") + model.statusTitle
            return
        }
        let menu = NSMenu()
        let status = NSMenuItem(title: model.statusTitle, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        let open = NSMenuItem(title: L("Открыть окно"), action: #selector(openWindow), keyEquivalent: "")
        open.representedObject = "Открыть окно"
        open.target = self; menu.addItem(open)
        let verify = NSMenuItem(title: L("Проверить защиту"), action: #selector(verifyProtection), keyEquivalent: "")
        verify.representedObject = "Проверить защиту"
        verify.target = self
        verify.tag = 1
        verify.isEnabled = model.state?.isGuardActive == true && !model.busy
        menu.addItem(verify)
        let about = NSMenuItem(title: L("О приложении"), action: #selector(showAbout), keyEquivalent: "")
        about.representedObject = "О приложении"
        about.target = self; menu.addItem(about)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: L("Выйти"), action: #selector(quitApplication), keyEquivalent: "q")
        quit.representedObject = "Выйти"
        quit.target = self; menu.addItem(quit)
        menu.autoenablesItems = false
        statusItem?.menu = menu
        statusItem?.button?.toolTip = L("Claude Schleuse: ") + model.statusTitle
    }

    @objc private func languageChanged() {
        updateStatusMenu()
        for window in NSApp.windows where ["Claude Schleuse", "Claude Schleuse"].contains(window.title) { window.title = L("Claude Schleuse") }
        if let about = NSApp.windows.first(where: { $0.isVisible && $0.title.isEmpty && !$0.canBecomeMain }) { about.orderOut(nil) }
    }

    @objc func showAbout() {
        NSApp.setActivationPolicy(.regular)
        let credits = NSMutableAttributedString(string: "")
        credits.append(NSAttributedString(string: L("Вайнберг"), attributes: [.link: DeveloperInfo.website]))
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: L("Claude Schleuse"),
            .applicationIcon: SVGReader.menuBarImage(size: 96, color: .labelColor, template: false),
            .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            .credits: credits
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openWindow() {
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
    }

    @objc private func verifyProtection() { GuardModel.shared.command(.selfTest, verify: true) }
    @objc private func quitApplication() { NSApp.terminate(nil) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }
        // willClose fires before visibility changes. Evaluate the remaining windows
        // on the next main-loop turn and leave the status item and guard running.
        DispatchQueue.main.async {
            let anotherWindowIsVisible = NSApp.windows.contains { window in
                window !== closingWindow && window.isVisible && !window.isMiniaturized
                    && window.level.rawValue <= NSWindow.Level.modalPanel.rawValue
                    && (window.canBecomeMain || window.canBecomeKey)
            }
            if !anotherWindowIsVisible {
                NSApp.setActivationPolicy(.accessory)
                NSLog("Schleuse window closed; activationPolicy=%ld", NSApp.activationPolicy().rawValue)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        guard !flag else { return true }
        if let window = sender.windows.first(where: { $0.canBecomeMain && ["Claude Schleuse", "Claude Schleuse"].contains($0.title) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 660),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = L("Claude Schleuse")
            window.contentView = NSHostingView(rootView: GuardView())
            window.isReleasedWhenClosed = false
            window.center()
            reopenedWindow = window
            window.makeKeyAndOrderFront(nil)
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if arch(arm64)
        let workspace = VMController.shared
        if workspace.running || workspace.busy {
            let alert = NSAlert()
            alert.messageText = L("Виртуальная среда ещё работает")
            alert.informativeText = L("Сначала завершите гостевую macOS или дождитесь окончания операции.")
            alert.addButton(withTitle: L("ОК"))
            alert.runModal()
            return .terminateCancel
        }
        #endif
        let model = GuardModel.shared
        guard !decidingExit, !model.busy else { return .terminateCancel }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let externalQuit = event?.eventClass == kCoreEventClass && event?.eventID == kAEQuitApplication
        if externalQuit || model.isPreview { return .terminateNow }
        if model.exitBehavior == .keepProtection || !SchleuseClient.isDaemonInstalled { return .terminateNow }
        decidingExit = true
        model.busy = true
        Task {
            let status = await Task.detached { SchleuseClient.send(.status) }.value
            model.state = status?.state
            let shouldExit: Bool
            switch model.exitBehavior.decision(state: status?.state, externalQuitRequest: externalQuit) {
            case .keep: shouldExit = true
            case .unavailable:
                showFailure(L("Служба не отвечает. Защита не изменена."))
                shouldExit = false
            case .disableIfIdle:
                shouldExit = await disableIfIdle()
            case .askToCloseApps:
                shouldExit = await askToCloseApps(state: status!.state!)
            }
            model.busy = false
            decidingExit = false
            sender.reply(toApplicationShouldTerminate: shouldExit)
        }
        return .terminateLater
    }

    private func askToCloseApps(state: SchleuseState) async -> Bool {
        if state.protectedProcesses.contains(where: { $0.category == "Browsers" }) {
            let alert = NSAlert()
            alert.messageText = L("Браузеры ещё открыты")
            alert.informativeText = L("Можно выйти из Claude Schleuse, сохранив сетевую защиту ИИ-сайтов. Вкладки браузеров останутся открытыми.")
            alert.addButton(withTitle: L("Оставить защиту и выйти"))
            alert.addButton(withTitle: L("Отмена"))
            return alert.runModal() == .alertFirstButtonReturn
        }
        let alert = NSAlert()
        alert.messageText = L("Приложения ещё работают")
        alert.informativeText = Array(Set(state.protectedProcesses.map(\.category))).sorted().joined(separator: ", ")
        alert.addButton(withTitle: L("Оставить защиту и выйти"))
        alert.addButton(withTitle: L("Закрыть приложения и выключить"))
        alert.addButton(withTitle: L("Отмена"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return true
        case .alertSecondButtonReturn:
            // Request a normal quit, allowing each app to save or cancel. Never force-kill it.
            let protectedPIDs = Set(state.protectedProcesses.map(\.pid))
            for app in NSWorkspace.shared.runningApplications where protectedPIDs.contains(app.processIdentifier) {
                _ = app.terminate()
            }
            for _ in 0..<24 {
                try? await Task.sleep(for: .milliseconds(500))
                let current = await Task.detached { SchleuseClient.send(.status, timeout: 2) }.value
                GuardModel.shared.state = current?.state
                guard let currentState = current?.state else { break }
                if currentState.protectedProcesses.isEmpty { return await disableIfIdle() }
            }
            showFailure(L("Приложения не закрылись. Защита остаётся включённой."))
            return false
        default: return false
        }
    }

    private func disableIfIdle() async -> Bool {
        let response = await Task.detached { SchleuseClient.send(.disableIfIdle) }.value
        GuardModel.shared.state = response?.state
        guard response?.success == true, response?.state?.isGuardActive == false else {
            showFailure(response?.message ?? L("Не удалось выключить защиту. Приложение останется открытым."))
            return false
        }
        return true
    }

    private func showFailure(_ message: String) {
        GuardModel.shared.error = message
        let alert = NSAlert()
        alert.messageText = L("Выход отменён")
        alert.informativeText = L(message)
        alert.addButton(withTitle: L("Понятно"))
        alert.runModal()
    }
}
