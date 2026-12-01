import AppKit
import ApplicationServices
import ServiceManagement

/// macOS launches this Services provider for a menu command and it exits after that command.
@MainActor
final class QuoteServices: NSObject, NSApplicationDelegate {
    private var job: Task<Void, Never>?
    private var statusItem: NSStatusItem?
    private let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var idleExit: Timer?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
        if !AXIsProcessTrusted() {
            let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(prompt)
        }
        // A Finder launch, installation, or an abandoned Services request must also exit.
        if job == nil { scheduleExit(after: 8) }
    }

    @objc(quoteCaptions:userData:error:)
    func quoteCaptions(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard job == nil else { return }
        idleExit?.invalidate()
        let action: CaptionAction = userData == "existing" ? .existing : .selection
        // Return to the Services caller before asking its Accessibility server for the timeline.
        job = Task { @MainActor in
            do {
                try Task.checkCancellation()
                try await Self.returnFocusToFinalCut()
                let fcp = try FinalCut()
                let workflow = CaptionWorkflow(status: self.report)
                let result = try await workflow.run(action, in: fcp, selection: fcp.selected)
                report(result)
                job = nil
                scheduleExit(after: 0.3)
            } catch {
                report(error is CancellationError ? "Stopped." : error.localizedDescription)
                job = nil
                scheduleExit(after: 5)
            }
        }
    }

    // Launch Services can briefly activate the provider before delivering the request.
    // Return focus only when our own process owns it. A user switch cancels the handoff.
    private static func returnFocusToFinalCut() async throws {
        let workspace = NSWorkspace.shared
        guard workspace.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return }
        guard let editor = workspace.runningApplications.first(where: { finalCutIDs.contains($0.bundleIdentifier ?? "") }) else { return }
        _ = editor.activate(options: [.activateIgnoringOtherApps])
        for _ in 0..<40 {
            try Task.checkCancellation()
            if let front = workspace.frontmostApplication,
               front.processIdentifier != ProcessInfo.processInfo.processIdentifier { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func report(_ message: String) {
        UserDefaults.standard.set(message, forKey: "lastStatus")
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(systemSymbolName: "quote.bubble", accessibilityDescription: "Quoted captions")
            let menu = NSMenu()
            menu.addItem(info)
            let stop = NSMenuItem(title: "Stop", action: #selector(cancel), keyEquivalent: "")
            stop.target = self
            menu.addItem(stop)
            item.menu = menu
            statusItem = item
        }
        info.title = message
        statusItem?.button?.toolTip = message
    }

    @objc private func cancel() { job?.cancel() }

    private func scheduleExit(after seconds: TimeInterval) {
        idleExit?.invalidate()
        idleExit = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            Task { @MainActor in if self.job == nil { NSApp.terminate(nil) } }
        }
    }
}

@main struct SFOutlineQuotes {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let services = QuoteServices()
        app.delegate = services
        withExtendedLifetime(services) { app.run() }
    }
}
