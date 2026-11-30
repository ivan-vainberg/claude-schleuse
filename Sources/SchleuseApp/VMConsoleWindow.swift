import AppKit
@preconcurrency import Virtualization

#if arch(arm64)
/// A regular window in the same app. AppKit owns its geometry; guest display
/// resizing must never become a SwiftUI minimum-window-size feedback loop.
@MainActor
final class VMConsoleWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private weak var workspaceController: VMController?
    private let display: VZVirtualMachineView
    private let pauseButton = NSButton()
    private let shutdownButton = NSButton()
    private static let pauseID = NSToolbarItem.Identifier("workspace.pause")
    private static let shutdownID = NSToolbarItem.Identifier("workspace.shutdown")

    init(machine: VZVirtualMachine, owner: VMController) {
        self.workspaceController = owner
        display = VZVirtualMachineView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        display.virtualMachine = machine
        display.capturesSystemKeys = false
        display.autoresizingMask = [.width, .height]
        if #available(macOS 14, *) { display.automaticallyReconfiguresDisplay = true }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(960, visible.width - 80), height: min(600, visible.height - 120)),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Claude Schleuse — macOS"
        window.contentMinSize = NSSize(width: 640, height: 400)
        window.isReleasedWhenClosed = false
        window.contentView = display
        window.setFrameAutosaveName("ClaudeSchleuseGuestConsole")
        window.center()
        super.init(window: window)
        window.delegate = self
        pauseButton.target = self; pauseButton.action = #selector(togglePause)
        shutdownButton.target = self; shutdownButton.action = #selector(shutDown)
        pauseButton.bezelStyle = .rounded; shutdownButton.bezelStyle = .rounded
        let toolbar = NSToolbar(identifier: "ClaudeSchleuseGuestToolbar")
        toolbar.delegate = self; toolbar.displayMode = .labelOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        update()
    }
    required init?(coder: NSCoder) { fatalError("Not implemented") }
    func present() {
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(display)
        NSApp.activate(ignoringOtherApps: true)
        update()
    }
    func update() {
        guard let owner = workspaceController else { return }
        pauseButton.title = VML(owner.paused ? "Продолжить" : "Пауза")
        pauseButton.isEnabled = !owner.busy && !owner.shutdownRequested && !(owner.paused && owner.internetBlocked && owner.plan.network == .hostVPN)
        shutdownButton.title = VML(owner.shutdownTimedOut ? "Принудительно выключить" : "Завершить macOS")
        shutdownButton.isEnabled = !owner.busy && (!owner.shutdownRequested || owner.shutdownTimedOut)
        if owner.shutdownRequested { window?.subtitle = owner.status }
        else if owner.paused { window?.subtitle = VML("Среда приостановлена") }
        else if owner.plan.network == .hostVPN {
            window?.subtitle = owner.internetBlocked ? VML("Интернет среды заблокирован") : VML("VPN основного Mac") + " · " + owner.activeVPNTunnel
        } else { window?.subtitle = VML(owner.plan.network == .disconnected ? "Без сети" : "LAN · без Интернета") }
        for item in window?.toolbar?.items ?? [] {
            if item.itemIdentifier == Self.pauseID {
                item.label = pauseButton.title; item.isEnabled = pauseButton.isEnabled
            } else if item.itemIdentifier == Self.shutdownID {
                item.label = shutdownButton.title; item.isEnabled = shutdownButton.isEnabled
            }
        }
    }
    func detach() {
        display.virtualMachine = nil
        close()
    }
    // Closing the display only closes this window, preserving the running VM.
    func windowShouldClose(_ sender: NSWindow) -> Bool { true }
    @objc private func togglePause() { workspaceController?.pauseOrResume() }
    @objc private func shutDown() {
        if workspaceController?.shutdownTimedOut == true { workspaceController?.forceStop() }
        else { workspaceController?.requestShutdown() }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.pauseID, Self.shutdownID, .flexibleSpace]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.pauseID, Self.shutdownID]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.target = self; item.autovalidates = false
        if identifier == Self.pauseID {
            item.view = pauseButton; item.label = VML(workspaceController?.paused == true ? "Продолжить" : "Пауза")
            item.action = #selector(togglePause)
        } else if identifier == Self.shutdownID {
            item.view = shutdownButton; item.label = VML("Завершить macOS")
            item.action = #selector(shutDown)
        }
        else { return nil }
        return item
    }
}
#endif
