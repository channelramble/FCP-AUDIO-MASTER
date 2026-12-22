import AppKit
import ApplicationServices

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
    /// When the running caption job began, how old it must be for a second press to start over, and the timer that gives up on it.
    private var captionBegan: Date?
    private var patience = CaptionLimit().patience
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

    /// Final Cut has quit: there is nothing left to work on. The helper lets go of the Whisper model and quits, unless
    /// a command is still writing its result.
    @objc private func editorQuit(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let identifier = app.bundleIdentifier, finalCutIDs.contains(identifier), FinalCut.running == nil else { return }
        WhisperServer.shared.stop()
        if job == nil { leave() } else { quit(after: 1) }
    }

    /// True once this helper has put an update in its own place. It is then the old version still in memory, and only
    /// has to go.
    private var replaced = false

    /// The helper has nothing more to do and quits. This is the moment a waiting update goes in (`Updater.apply`):
    /// nothing is running, and the next command starts whatever is in the app's place. Only for a helper that has
    /// served a Services command: a run from the command line never changes the app it was started from.
    private func leave() {
        // Not while one of the helper's windows is up: whoever is at it is still choosing.
        if asking { quit(after: 30); return }
        guard fromService, job == nil, !replaced, let version = Updater.apply() else { NSApp.terminate(nil); return }
        replaced = true
        WhisperServer.shared.stop()
        report("FCP Audio Master updated itself to \(version).", final: true, lasting: 4)
        // Gone when the message is. Through the usual timer: a command that arrives in these seconds is still served,
        // by the version in memory, and the helper goes when that is done.
        quit(after: 4.3)
    }

    func applicationWillTerminate(_ notification: Notification) {
        WhisperServer.shared.stop()
    }

    /// True once Final Cut has been seen running.
    private var sawEditor = false
    private var editorWatch: Timer?

    /// The same, looked at every few seconds, in case the system's notice never comes: once Final Cut has been seen
    /// and is gone, the helper goes too.
    private func watchEditor() {
        editorWatch = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in
                if FinalCut.running != nil { self.sawEditor = true; return }
                guard self.sawEditor else { return }
                WhisperServer.shared.stop()
                if self.job == nil { self.leave() }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(editorQuit(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        sawEditor = FinalCut.running != nil
        watchEditor()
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
        // The screen refuses levels that cannot be reached, and so does the command line.
        if let problem = levels.problem {
            report("\(problem) Nothing was changed.", final: true)
            quit(after: 0.1)
            return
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
        case "--customize-captions":
            // The window Customize Captions opens. With a file name, a picture of it is saved instead.
            if arguments.count > 1 {
                report(CaptionStyleDialog.picture(CaptionStyle.saved, to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the window." : "Could not draw the window.", final: true)
                quit(after: 0.1)
                break
            }
            if let chosen = CaptionStyleDialog.ask(CaptionStyle.saved) {
                chosen.save()
                report("New captions: \(CaptionFonts.describe(chosen)).", final: true)
            } else {
                report("Cancelled.", final: true)
            }
            quit(after: 0.1)
        case "--hear" where arguments.count > 1:
            // What Whisper hears in a 16 kHz sound file, through the same server the captions use. For checking that
            // the installed helper can start Whisper and talk to it.
            let sound = URL(fileURLWithPath: arguments[1])
            job = Task { @MainActor [weak self] in
                guard let self else { return }
                let began = Date()
                WhisperServer.shared.warm(language: UserDefaults.standard.string(forKey: "language") ?? "en-US")
                var said = "Whisper is not installed."
                if SecondOpinion.available, WhisperServer.tool != nil {
                    if await WhisperServer.shared.ready(within: 30), let words = try? await WhisperServer.shared.hear(sound) {
                        said = String(format: "Whisper heard, in %.1f s: ", Date().timeIntervalSince(began)) + words.joined(separator: " ")
                    } else { said = "Whisper did not answer." }
                }
                WhisperServer.shared.stop()
                report(said, final: true)
                job = nil
                quit(after: 0.5)
            }
        case "--update":
            // Looks for an update now and puts it in place at once. The same as the helper does by itself, without the wait.
            job = Task { @MainActor [weak self] in
                guard let self else { return }
                report("Looking for an update…", final: false)
                let message: String
                switch await Updater.stage() {
                case .staged(let version): message = Updater.apply().map { "Updated to \($0)." } ?? "Version \(version) is fetched but could not be put in place."
                case .upToDate(let version): message = "FCP Audio Master \(version) is the latest version."
                case .off(let why): message = "Updates are off: \(why)."
                case .failed(let why): message = "No update: \(why)."
                }
                report(message, final: true)
                job = nil
                quit(after: 0.5)
            }
        case "--warm-whisper":
            // Loads Whisper and stays, as after a Services command. For checking that the model is let go of again:
            // when the helper quits, and when Final Cut does.
            fromService = true
            WhisperServer.shared.warm(language: UserDefaults.standard.string(forKey: "language") ?? "en-US")
            report(SecondOpinion.available && WhisperServer.tool != nil ? "Whisper is loading." : "Whisper is not installed.", final: true)
            quit(after: Self.linger)
        case "--check":
            // Says which version this is and whether macOS lets it drive Final Cut. It never asks for the permission.
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let message = "FCP Audio Master \(version). Accessibility is \(AXIsProcessTrusted() ? "on" : "off"). Captions: \(CaptionFonts.describe(CaptionStyle.saved)). \(SecondOpinion.state) \(Updater.state)"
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
        guard !asking else { pointToWindow(); return }
        if job != nil {
            // Apple's speech model is on its way. Starting over would only wait for the same one.
            if captionBegan != nil, SpeechModel.isFetching { notice.show(SpeechModel.notice); return }
            // A caption still being made: a second press waits for it, unless it has been at it too long to be healthy.
            guard let captionBegan, Date().timeIntervalSince(captionBegan) > patience else {
                notice.show(captionBegan == nil ? "A balance is running. Captions can be made when it has finished." : "Still captioning. One moment.", lasting: 4)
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

    /// A command was chosen while one of the helper's windows waits for an answer (`NSAlert.answer` lets it through). The
    /// helper has no icon in the Dock to find that window by, and it may be on another desktop, so it is brought here.
    private func pointToWindow() {
        // Not up yet, or just closed: nothing to point to.
        guard let window = NSApp.modalWindow else { return }
        window.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        notice.show("Close the FCP Audio Master window first.", lasting: 4)
    }

    /// Customize Captions: the font and size new captions get. Final Cut waits on this call, so the window comes up
    /// after it returns.
    @objc(customizeCaptions:userData:error:)
    func customizeCaptions(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        fromService = true
        guard !asking else { pointToWindow(); return }
        if job != nil {
            notice.show(captionBegan != nil ? "A caption is being made. Choose Customize Captions again in a moment." : "A balance is running. Choose Customize Captions when it has finished.", lasting: 4)
            return
        }
        asking = true
        exit?.invalidate()
        DispatchQueue.main.async { [self] in
            let chosen = CaptionStyleDialog.ask(CaptionStyle.saved)
            asking = false
            if let chosen {
                chosen.save()
                notice.show("New captions: \(CaptionFonts.describe(chosen)).", lasting: 4)
            }
            quit(after: Self.linger)
        }
    }

    @objc(balanceAudio:userData:error:)
    func balanceAudio(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // Choosing the same command again while it runs stops it. Choosing another one does not: it only says what is running.
        fromService = true
        // Before anything else: while the echo window is up its run counts as running, and choosing the command again to
        // find that window stopped the run instead.
        guard !asking else { pointToWindow(); return }
        if let job {
            if captionBegan != nil { notice.show("A caption is being made. Choose the command again in a moment.", lasting: 4) }
            else if userData == running { job.cancel() } else { notice.show("Another balance is still running. Choose it again to stop it, or wait.", lasting: 4) }
            return
        }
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
                notice.show("Cancelled. Nothing was changed.", lasting: 4)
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
                echo.ask = { [weak self] finding in
                    self?.asking = true
                    defer { self?.asking = false }
                    return EchoDialog.ask(finding)
                }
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

    /// Gives up on the running caption at its limit (`CaptionLimit`). Called again when the limit has moved.
    private func watch(_ limit: CaptionLimit) {
        let mine = generation
        captionBegan = limit.began
        patience = limit.patience
        watchdog?.invalidate()
        guard let ends = limit.ends else { return }
        watchdog = Timer.scheduledTimer(withTimeInterval: max(0, ends.timeIntervalSinceNow), repeats: false) { _ in
            Task { @MainActor in if self.generation == mine, self.job != nil { self.giveUp(silently: false) } }
        }
    }

    private func start(rehearsal: URL?) {
        guard job == nil else { return }
        exit?.invalidate()
        // Return to the caller first: Final Cut cannot answer accessibility requests while it waits on the service.
        generation += 1
        let mine = generation
        let limit = CaptionLimit()
        CaptionLog.note("caption asked for")
        // Whisper starts loading now, while the clip is copied and heard the first time.
        let language = UserDefaults.standard.string(forKey: "language") ?? "en-US"
        if SecondOpinion.available, SecondOpinion.hears(language), WhisperServer.tool != nil { WhisperServer.shared.warm(language: language) }
        watch(limit)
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
                workflow.limit = limit
                workflow.limited = { [weak self] in if self?.generation == mine { self?.watch($0) } }
                message = try await workflow.run()
            } catch {
                failed = true
                message = error is CancellationError ? "Stopped." : error.localizedDescription
            }
            // A job that was given up on says nothing more: a newer one may be running.
            guard generation == mine else { return }
            CaptionLog.note("caption done in \(String(format: "%.1f", Date().timeIntervalSince(captionBegan ?? Date()))) s: \(message)")
            // "Added …" is read at a glance. Something that went wrong stays a little longer.
            report(message, final: true, lasting: failed ? 5 : 2.5)
            watchdog?.invalidate()
            captionBegan = nil
            job = nil
            quit(after: fromService ? Self.linger : failed ? 4.5 : 1.8)
        }
    }

    /// Shows a message and notes it as the helper's last word. A final message leaves the screen after `lasting`
    /// seconds, long enough to read a result. A progress message stays until the next one replaces it.
    private func report(_ message: String, final: Bool, lasting: TimeInterval = 7) {
        UserDefaults.standard.set(message, forKey: "lastStatus")
        notice.show(message, lasting: final ? lasting : nil)
        if final, let statusFile { try? message.write(to: statusFile, atomically: true, encoding: .utf8) }
        if !final, let stopAt, message.contains(stopAt) {
            self.stopAt = nil
            job?.cancel()
        }
    }

    private func quit(after seconds: TimeInterval) {
        exit?.invalidate()
        // A helper that has put an update in its own place is the old version, and does not stay around.
        exit = Timer.scheduledTimer(withTimeInterval: replaced ? min(seconds, 4.3) : seconds, repeats: false) { _ in
            Task { @MainActor in if self.job == nil { self.leave() } }
        }
        // After a command is the time to look for an update: once a day, in the background, and it only goes in
        // when the helper quits.
        if fromService { Updater.lookSoon() }
    }
}

@main struct FCPAudioMaster {
    @MainActor static func main() {
        // A copy of the helper started to hold the Whisper server on its leash is nothing but that.
        Leash.runIfAsked()
        let app = NSApplication.shared
        // Never become the active app: the editor must keep keyboard focus.
        app.setActivationPolicy(.prohibited)
        let service = CaptionService()
        app.delegate = service
        withExtendedLifetime(service) { app.run() }
    }
}
