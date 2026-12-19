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
    /// True once a Services command has arrived. The helper then stays running between commands.
    ///
    /// It used to quit two seconds after every caption. A keypress that arrived while it was quitting was lost, and
    /// every caption paid for a fresh start: the editor saw captions "not starting", or stalling, at random.
    private var fromService = false
    /// Counts jobs, so that a job given up on cannot report or clean up after a newer one has started.
    private var generation = 0
    /// When the running caption job began, and the timer that gives up on it.
    private var captionBegan: Date?
    private var watchdog: Timer?
    /// True while the screen that asks for the levels is up.
    private var asking = false
    /// The levels for a voices balance started from the command line.
    private var levels = BalanceLevels()
    /// The Voice Isolation Amount for an echo run started from the command line. Nil asks on screen.
    private var echoAmount: Int?
    /// How long the helper stays running with nothing to do, once it has served a command.
    private static let linger: TimeInterval = 900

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
        for (flag, path) in [("--speech", \BalanceLevels.speech), ("--limit", \BalanceLevels.limit)] {
            // The two levels of a voices balance, for runs with no screen to ask on.
            if let index = arguments.firstIndex(of: flag), index + 1 < arguments.count, let value = BalanceLevels.parse(arguments[index + 1]) {
                levels[keyPath: path] = value
                arguments.removeSubrange(index...(index + 1))
            }
        }
        if let index = arguments.firstIndex(of: "--echo-amount"), index + 1 < arguments.count, let value = EchoDialog.parse(arguments[index + 1]) {
            echoAmount = value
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
        case "--reduce-echo":
            startEcho(rehearsal: nil)
        case "--echo-plan" where arguments.count > 1:
            startEcho(rehearsal: URL(fileURLWithPath: arguments[1], isDirectory: true))
        case "--ask-echo" where arguments.count > 1:
            report(EchoDialog.picture(to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the screen." : "Could not draw the screen.", final: true)
            quit(after: 0.1)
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
        fromService = true
        if job != nil {
            // A caption still being made: a second press waits for it, unless it has been at it too long to be healthy.
            guard let captionBegan, Date().timeIntervalSince(captionBegan) > 8 else {
                notice.show(captionBegan == nil ? "A balance is running. Captions can be made when it has finished." : "Still captioning. One moment.")
                return
            }
            giveUp(silently: true)
        }
        start(rehearsal: nil)
    }

    /// Lets go of a caption job that has not come back. Whatever it still does later is ignored.
    private func giveUp(silently: Bool) {
        CaptionLog.note("gave up on a caption after \(String(format: "%.1f", captionBegan.map { Date().timeIntervalSince($0) } ?? 0)) s")
        job?.cancel()
        job = nil
        generation += 1
        captionBegan = nil
        watchdog?.invalidate()
        if !silently {
            report("Captioning took too long and was stopped. Press ⇧⌘J to try again.", final: true)
            quit(after: fromService ? Self.linger : 4.5)
        }
    }

    @objc(balanceAudio:userData:error:)
    func balanceAudio(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // Choosing the same command again while it runs stops it. Choosing another one does not: it only says what is running.
        fromService = true
        if let job {
            if captionBegan != nil { notice.show("A caption is being made. Choose the command again in a moment.") }
            else if userData == running { job.cancel() } else { notice.show("Another balance is still running. Choose it again to stop it, or wait.") }
            return
        }
        guard !asking else { return }
        running = userData
        // Echo has its own run. It asks for its Amount once it has measured the room.
        if userData == "echo" {
            echoAmount = nil
            startEcho(rehearsal: nil)
            return
        }
        // Voices and music have a command each, so that balancing one never moves the other.
        guard userData != "undo", userData != "music" else {
            startBalance(undo: userData == "undo", rehearsal: nil, scope: userData == "music" ? .music : .voices)
            return
        }
        // A voices balance starts by asking for its two levels. Final Cut waits on this call, so the screen comes up after it returns.
        asking = true
        exit?.invalidate()
        DispatchQueue.main.async { [self] in
            let chosen = LevelsDialog.ask()
            asking = false
            guard let chosen else {
                running = nil
                notice.show("Cancelled. Nothing was changed.")
                quit(after: Self.linger)
                return
            }
            levels = chosen
            startBalance(undo: false, rehearsal: nil, scope: .voices)
        }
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
                balance.levels = levels
                report(undo ? "Undoing audio balance…" : scope == .music ? "Balancing music…" : "Balancing audio…", final: false)
                report(try await (undo ? balance.undo() : balance.run()), final: true)
            } catch {
                let stopped = undo ? "Undo stopped partway. Choose Services › Undo Audio Balance again to finish it."
                                   : "Stopped. Changes made so far are kept. Services › Undo Audio Balance puts them back."
                report(error is CancellationError ? stopped : error.localizedDescription, final: true)
            }
            // No sound at the end: the message on screen says it. The user asked for the sound to go (2026-12-04).
            job = nil
            quit(after: fromService ? Self.linger : 6)
        }
    }

    /// Takes the room's echo off the open project's dialogue with Voice Isolation.
    private func startEcho(rehearsal: URL?) {
        guard job == nil else { return }
        exit?.invalidate()
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var echo = EchoReduction()
                echo.status = { [weak self] in self?.report($0, final: false) }
                echo.rehearsal = rehearsal
                echo.onlyProject = onlyProject
                echo.amount = echoAmount
                report("Reducing echo…", final: false)
                report(try await echo.run(), final: true)
            } catch {
                report(error is CancellationError ? "Stopped. Changes made so far are kept. Services › Undo Audio Balance puts them back." : error.localizedDescription, final: true)
            }
            job = nil
            running = nil
            quit(after: fromService ? Self.linger : 6)
        }
    }

    private func start(rehearsal: URL?) {
        guard job == nil else { return }
        exit?.invalidate()
        // Return to the caller first: Final Cut cannot answer accessibility requests while it waits on the service.
        generation += 1
        let mine = generation
        captionBegan = Date()
        CaptionLog.note("caption asked for")
        // A caption takes a second or two. One that has not come back in 45 is stuck, and must not block the next.
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { _ in
            Task { @MainActor in if self.generation == mine, self.job != nil { self.giveUp(silently: false) } }
        }
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            var failed = false
            var message = ""
            do {
                var workflow = CaptionWorkflow()
                workflow.status = { [weak self] in if self?.generation == mine { self?.report($0, final: false) } }
                workflow.rehearsal = rehearsal
                workflow.again = again
                workflow.onlyProject = onlyProject
                message = try await workflow.run()
            } catch {
                failed = true
                message = error is CancellationError ? "Stopped." : error.localizedDescription
            }
            // A job that was given up on says nothing more: a newer one may be running.
            guard generation == mine else { return }
            CaptionLog.note("caption done in \(String(format: "%.1f", Date().timeIntervalSince(captionBegan ?? Date()))) s: \(message)")
            report(message, final: true)
            watchdog?.invalidate()
            captionBegan = nil
            job = nil
            quit(after: fromService ? Self.linger : failed ? 4.5 : 1.8)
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
