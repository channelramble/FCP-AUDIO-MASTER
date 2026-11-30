import AppKit
import ApplicationServices
import Carbon
import ServiceManagement

private let hotKeySignature: OSType = 0x53465154

private func handleHotKey(_ call: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var key = EventHotKeyID()
    let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
    guard result == noErr, key.signature == hotKeySignature, key.id == 1 else { return OSStatus(eventNotHandledErr) }
    let controller = Unmanaged<QuotesApp>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in controller.captionSelection() }
    return noErr
}

@MainActor
final class QuotesApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    private let info = NSMenuItem(title:"", action:nil, keyEquivalent:"")
    private var cancelItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var applicationObserver: NSObjectProtocol?
    private var trustTimer: Timer?
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var job: Task<Void, Never>?
    private lazy var workflow = CaptionWorkflow { [weak self] message in self?.updateStatus(message) }
    private var lastTrust: Bool?
    private var lastStatus = "Select a speaking clip in Final Cut, then press ⇧⌘J."

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(info)
        menu.addItem(.separator())
        func add(_ title: String, _ selector: Selector) -> NSMenuItem {
            let item = NSMenuItem(title:title, action:selector, keyEquivalent:"")
            item.target = self
            menu.addItem(item)
            return item
        }
        _ = add("Caption Selected Clip  ⇧⌘J", #selector(captionSelection))
        _ = add("Quote Existing Titles in This Timeline", #selector(quoteExisting))
        cancelItem = add("Stop Current Run", #selector(stopCurrent))
        menu.addItem(.separator())
        _ = add("Accessibility Settings…", #selector(openSettings))
        loginItem = add("Open at Login", #selector(toggleLogin))
        _ = add("Quit SF Outline Quotes", #selector(quit))
        statusItem.menu = menu
        statusItem.button?.image = NSImage(systemSymbolName:"quote.bubble", accessibilityDescription:"SF Outline Quotes")
        statusItem.button?.setAccessibilityLabel("SF Outline Quotes")
        updateStatus(lastStatus)

        var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard), eventKind:UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), handleHotKey, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName:NSWorkspace.didActivateApplicationNotification, object:nil, queue:.main
        ) { [weak self] _ in Task { @MainActor in self?.refreshHotKey() } }
        trustTimer = Timer.scheduledTimer(withTimeInterval:2, repeats:true) { [weak self] _ in
            Task { @MainActor in self?.refreshHotKey() }
        }
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        refreshHotKey()
    }

    func menuWillOpen(_ menu: NSMenu) {
        info.title = lastStatus
        cancelItem.isHidden = job == nil
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    private func refreshHotKey() {
        let trusted = AXIsProcessTrusted()
        if lastTrust != trusted {
            if !trusted { updateStatus("Enable SF Outline Quotes in Accessibility settings.") }
            else if lastTrust == false { updateStatus("Ready. Select a timeline clip and press ⇧⌘J.") }
            lastTrust = trusted
            UserDefaults.standard.set(trusted, forKey:"accessibilityGranted")
        }
        let active = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if trusted && finalCutIDs.contains(active) && hotKey == nil {
            let result = RegisterEventHotKey(UInt32(kVK_ANSI_J), UInt32(cmdKey | shiftKey),
                                             EventHotKeyID(signature:hotKeySignature, id:1),
                                             GetApplicationEventTarget(), 0, &hotKey)
            if result != noErr { updateStatus("⇧⌘J is unavailable. Use Caption Selected Clip in this menu.") }
        } else if (!trusted || !finalCutIDs.contains(active)), let key = hotKey {
            UnregisterEventHotKey(key)
            hotKey = nil
        }
    }

    private func updateStatus(_ message: String, error: Bool = false) {
        lastStatus = message
        info.title = message
        statusItem.button?.toolTip = message
        statusItem.button?.title = error ? "!" : ""
        UserDefaults.standard.set(message, forKey:"lastStatus")
    }

    @objc func captionSelection() { run(.selection) }
    @objc private func quoteExisting() { run(.existing) }

    private func run(_ action: CaptionAction) {
        guard job == nil else { return }
        job = Task { @MainActor in
            defer { job = nil }
            do {
                updateStatus(try await workflow.run(action))
            } catch is CancellationError {
                updateStatus("Stopped. You can finish with Quote Existing Titles.")
            } catch {
                updateStatus(error.localizedDescription, error:true)
            }
        }
    }

    @objc private func stopCurrent() { job?.cancel() }
    @objc private func openSettings() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { updateStatus(error.localizedDescription, error:true) }
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        job?.cancel()
        trustTimer?.invalidate()
        if let applicationObserver { NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver) }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@main struct SFOutlineQuotes {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = QuotesApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
