import AppKit
import ApplicationServices

/// A small message near the bottom of the screen. It never takes focus from the editor.
@MainActor
final class Notice {
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")

    func show(_ message: String) {
        if panel == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let back = NSVisualEffectView()
            back.material = .hudWindow
            back.state = .active
            back.wantsLayer = true
            back.layer?.cornerRadius = 12
            back.layer?.masksToBounds = true
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            back.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 18),
                label.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -18),
                label.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            ])
            panel.contentView = back
            self.panel = panel
        }
        label.stringValue = message
        let screen = NSScreen.main ?? NSScreen.screens.first
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(max(label.intrinsicContentSize.width + 36, 220), area.width - 80)
        panel?.setFrame(NSRect(x: area.midX - width / 2, y: area.minY + 90, width: width, height: 44), display: true)
        panel?.orderFrontRegardless()
    }
}

/// macOS launches this app for the Services command and it quits when the command is done.
@MainActor
final class CaptionService: NSObject, NSApplicationDelegate {
    private var job: Task<Void, Never>?
    private let notice = Notice()
    private var exit: Timer?
    private var statusFile: URL?
    private var again = false
    /// The balance command that is running, as its Services entry names it.
    private var running: String?
    private var onlyProject: String?
    /// When set, a run is stopped as soon as a progress message contains this text, the way choosing the command
    /// again stops it. Used when testing what a stop leaves behind.
    private var stopAt: String?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        var arguments = Array(CommandLine.arguments.dropFirst())
        if let index = arguments.firstIndex(of: "--status"), index + 1 < arguments.count {
            statusFile = URL(fileURLWithPath: arguments[index + 1])
            arguments.removeSubrange(index...(index + 1))
        }
        if let index = arguments.firstIndex(of: "--only-project") {
            // The guard must never fall away silently: without a name after it, nothing runs.
            guard index + 1 < arguments.count, !arguments[index + 1].isEmpty, !arguments[index + 1].hasPrefix("--") else {
                report("--only-project needs a project name. Nothing was changed.", final: true)
                quit(after: 0.1)
                return
            }
            onlyProject = arguments[index + 1]
            arguments.removeSubrange(index...(index + 1))
        }
        if let index = arguments.firstIndex(of: "--stop-at"), index + 1 < arguments.count {
            stopAt = arguments[index + 1]
            arguments.removeSubrange(index...(index + 1))
        }
        if let index = arguments.firstIndex(of: "--again") {
            again = true
            arguments.remove(at: index)
        }
        switch arguments.first {
        case "--caption":
            start(rehearsal: nil)
        case "--rehearse" where arguments.count > 1:
            start(rehearsal: URL(fileURLWithPath: arguments[1], isDirectory: true))
        case "--balance":
            startBalance(undo: false, rehearsal: nil)
        case "--balance-plan" where arguments.count > 1:
            startBalance(undo: false, rehearsal: URL(fileURLWithPath: arguments[1], isDirectory: true))
        case "--balance-music":
            startBalance(undo: false, rehearsal: nil, scope: .music)
        case "--balance-music-plan" where arguments.count > 1:
            startBalance(undo: false, rehearsal: URL(fileURLWithPath: arguments[1], isDirectory: true), scope: .music)
        case "--undo-balance":
            startBalance(undo: true, rehearsal: nil)
        case "--ask":
            // Shows the screen a voices balance starts with and says what was chosen. For checking the screen itself.
            if arguments.count > 1 {
                report(LevelsDialog.picture(to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the screen." : "Could not draw the screen.", final: true)
                quit(after: 0.1)
                break
            }
            let chosen = LevelsDialog.ask()
            report(chosen.map { String(format: "Speech %g dB, limiter %g dB.", $0.speech, $0.limit) } ?? "Cancelled.", final: true)
            quit(after: 0.1)
        case "--check":
            // Says which version this is and whether macOS lets it drive Final Cut. It never asks for the permission.
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let message = "FCP Audio Master \(version). Accessibility is \(AXIsProcessTrusted() ? "on" : "off")."
            if let statusFile { try? message.write(to: statusFile, atomically: true, encoding: .utf8) } else { print(message) }
            quit(after: 0.1)
        case "--save-clipboard" where arguments.count > 1:
            let data = NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(finalCutClipboardType))
            let saved = (try? data?.write(to: URL(fileURLWithPath: arguments[1]))) != nil
            report(saved ? "Saved the copied Final Cut item." : "The clipboard holds no Final Cut item.", final: true)
            quit(after: 0.1)
        default:
            if !AXIsProcessTrusted() {
                let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(prompt)
            }
            // A launch from Finder or the installer has nothing to do.
            if job == nil { quit(after: 8) }
        }
    }

    @objc(quoteCaptions:userData:error:)
    func quoteCaptions(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        start(rehearsal: nil)
    }

    @objc(balanceAudio:userData:error:)
    func balanceAudio(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // Choosing the same command again while it runs stops it. Choosing another one does not: it only says what is running.
        if let job {
            if userData == running { job.cancel() } else { notice.show("Another balance is still running. Choose it again to stop it, or wait.") }
            return
        }
        running = userData
        // Voices and music have a command each, so that balancing one never moves the other.
        startBalance(undo: userData == "undo", rehearsal: nil, scope: userData == "music" ? .music : .voices)
    }

    /// Balances the open project's audio, or undoes the last balance. These runs take minutes, not seconds.
    private func startBalance(undo: Bool, rehearsal: URL?, scope: BalanceScope = .voices) {
        guard job == nil else { return }
        exit?.invalidate()
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var balance = AudioBalance()
                // The run's messages all begin "Balancing audio". A music run says so.
                balance.status = { [weak self] in self?.report(scope == .music ? $0.replacingOccurrences(of: "Balancing audio", with: "Balancing music") : $0, final: false) }
                balance.rehearsal = rehearsal
                balance.onlyProject = onlyProject
                balance.scope = scope
                report(undo ? "Undoing audio balance…" : scope == .music ? "Balancing music…" : "Balancing audio…", final: false)
                report(try await (undo ? balance.undo() : balance.run()), final: true)
            } catch {
                let stopped = undo ? "Undo stopped partway. Choose Services › Undo Audio Balance again to finish it."
                                   : "Stopped. Changes made so far are kept. Services › Undo Audio Balance puts them back."
                report(error is CancellationError ? stopped : error.localizedDescription, final: true)
            }
            // No sound at the end: the message on screen says it. The user asked for the sound to go (2026-12-04).
            job = nil
            quit(after: 6)
        }
    }

    private func start(rehearsal: URL?) {
        guard job == nil else { return }
        exit?.invalidate()
        // Return to the caller first: Final Cut cannot answer accessibility requests while it waits on the service.
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            var failed = false
            do {
                var workflow = CaptionWorkflow()
                workflow.status = { [weak self] in self?.report($0, final: false) }
                workflow.rehearsal = rehearsal
                workflow.again = again
                workflow.onlyProject = onlyProject
                report(try await workflow.run(), final: true)
            } catch {
                failed = true
                report(error is CancellationError ? "Stopped." : error.localizedDescription, final: true)
            }
            job = nil
            quit(after: failed ? 4.5 : 1.8)
        }
    }

    private func report(_ message: String, final: Bool) {
        UserDefaults.standard.set(message, forKey: "lastStatus")
        notice.show(message)
        if final, let statusFile { try? message.write(to: statusFile, atomically: true, encoding: .utf8) }
        if !final, let stopAt, message.contains(stopAt) {
            self.stopAt = nil
            job?.cancel()
        }
    }

    private func quit(after seconds: TimeInterval) {
        exit?.invalidate()
        exit = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            Task { @MainActor in if self.job == nil { NSApp.terminate(nil) } }
        }
    }
}

@main struct FCPAudioMaster {
    @MainActor static func main() {
        let app = NSApplication.shared
        // Never become the active app: the editor must keep keyboard focus.
        app.setActivationPolicy(.prohibited)
        let service = CaptionService()
        app.delegate = service
        withExtendedLifetime(service) { app.run() }
    }
}
