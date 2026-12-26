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
    /// True while a window that asks something is up.
    private var asking = false
    /// The levels for a voices balance started from the command line.
    private var levels = BalanceLevels()
    /// The Voice Isolation Amount for an echo run started from the command line. Nil asks on screen.
    private var echoAmount: Int?
    /// The edit that is running, Edit Tech or Edit Vlog. It has a place of its own beside `job`: it takes a quarter of an
    /// hour and needs Final Cut only at both ends, so captions and balances work in between.
    private var edit: Task<Void, Never>?
    private var editStyle = EditStyle.tech
    /// Counts edits, so that one that was given up on is not listened to any more.
    private var editNumber = 0
    /// What the edit has Final Cut in use for: at its beginning the timeline and the clipboard, at its end the import.
    private var editTurn: AIEdit.Turn?
    /// What the edit said last, which step of it was on the screen last and when, and until when choosing its command once more
    /// stops it.
    private var editSaid = (text: "", stage: "", at: Date.distantPast)
    private var editStops = Date.distantPast
    /// Until when the result of another command is on the screen. The edit neither talks over it nor begins its import.
    private var resultEnds = Date.distantPast
    /// What is on the screen is the end of the last edit itself. Nobody has to wait for that.
    private var isEditsResult = false
    /// True from the moment it was told to stop.
    private var editEnds = false
    /// Says how the last edit ended (`tell`), and until somebody has read it.
    private var telling: Task<Void, Never>?
    /// Asks what kind of video it is. The checks put a stand-in for that window in here.
    var askStyle: () -> EditStyle? = { EditStyleDialog.ask() }
    /// What an edit starts from. The checks put stand-ins for its window and for Final Cut in here.
    var newEdit: (EditStyle) -> AIEdit = { AIEdit(style: $0) }
    /// The window in which the picks of an edit are looked over. It is a program of its own (`ReviewApp`), and nothing waits for it:
    /// captions and balances go on, and the edit is over until the editor wants the project. `isAgain` when it was opened a second time
    /// because the first one was lost.
    private var review: (window: any ReviewHandle, style: EditStyle, place: URL, isAgain: Bool)?
    /// Opens that window. The checks put a stand-in in here.
    var newReview: (URL, @escaping @MainActor (ReviewRun.End) -> Void) -> (any ReviewHandle)? = { ReviewRun($0, ended: $1) }
    /// How long an edit may take to stop.
    var stopsWithin: TimeInterval = 20
    /// For runs from the command line that must not put a window on the screen, and for those that ask nothing and still show the picks.
    private var noWindow = false, showsPicks = false
    /// Something in this process does not come back, such as the system's sound reader when it stands still, and what comes after
    /// it would wait for it too. The helper goes as soon as it has nothing to do, and begins nothing more (`hasToWait`). The reader
    /// tells by itself, whichever command it was that waited for it. And so it is with a helper whose app is no longer where it was
    /// started from, renamed or thrown away by somebody else: it does not find its own files any more, and the next one does.
    private var isStuck: Bool {
        get { SoundReader.isStuck || leftBehind || !FileManager.default.fileExists(atPath: Bundle.main.bundlePath) }
        set { leftBehind = newValue }
    }
    private var leftBehind = false
    /// How long the helper stays running with nothing to do, once it has served a command. The checks set less.
    static var linger: TimeInterval = 900

    /// The updater checks a staged copy while the installed helper is still serving commands.
    /// Never register that copy with Services, watch the editor, or expire saved picks.
    static func diagnostic(former isFormer: Bool) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return "\(isFormer ? Toolkit.formerName : Toolkit.name) \(version). Accessibility is \(AXIsProcessTrusted() ? "on" : "off"). Captions: \(CaptionFonts.inUse(CaptionStyle.saved)). AI review: \(CaptionReviewer.saved.title). \(SecondOpinion.state) \(EditJudge.state) \(Updater.state)"
    }

    /// Answer the installer's and both updaters' exact probes without running an application delegate.
    /// Preserve the ordinary command parser for combinations with --status and developer options.
    static func probe(_ args: [String]) -> String? {
        if args == ["--check"] { return diagnostic(former: false) }
        if args == ["--check", "--formerly"] { return diagnostic(former: true) }
        return nil
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if !CommandLine.arguments.contains("--check") { NSApp.servicesProvider = self }
    }

    /// Final Cut has quit: there is nothing left to work on. The helper lets go of the Whisper model and quits, unless
    /// a command is still writing its result.
    @objc private func editorQuit(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let identifier = app.bundleIdentifier, finalCutIDs.contains(identifier), FinalCut.running == nil else { return }
        // An edit goes on without Final Cut, and still needs Whisper. The window with the picks stays as well, but needs nothing.
        guard edit == nil else { return }
        WhisperServer.shared.stop()
        guard review == nil else { return }
        if job == nil { leave() } else { quit(after: 1) }
    }

    /// True once this helper has put an update in its own place. It is then the old version still in memory, and only
    /// has to go.
    private var replaced = false

    /// The helper has nothing more to do and quits. This is the moment a waiting update goes in (`Updater.apply`):
    /// nothing is running, and the next command starts whatever is in the app's place. Only for a helper that has
    /// served a Services command: a run from the command line never changes the app it was started from.
    private func leave() {
        // Not while one of the helper's windows is up: whoever is at it is still choosing. And not while an edit runs, or before
        // somebody has seen how it ended. An update of a tool that goes on by itself would go on without the helper too, but the next one
        // would not know why the tool is not there. One that is stuck goes all the same: it serves no command any more.
        if asking || edit != nil || telling != nil || review != nil || (EditJudge.updating != nil && !isStuck) {
            // Nobody speaks to it while the picks are looked over, and the model takes three gigabytes.
            if edit == nil, job == nil { WhisperServer.shared.stop() }
            quit(after: 30)
            return
        }
        guard fromService, job == nil, !replaced, let version = Updater.apply() else {
            if fromService, job == nil, !replaced { Updater.settle() }
            NSApp.terminate(nil)
            return
        }
        replaced = true
        WhisperServer.shared.stop()
        report("FCP Toolkit updated itself to \(version).", final: true, lasting: 4)
        // Gone when the message is. Through the usual timer: a command that arrives in these seconds is still served,
        // by the version in memory, and the helper goes when that is done.
        quit(after: 4.3)
    }

    func applicationWillTerminate(_ notification: Notification) {
        WhisperServer.shared.stop()
        review?.window.stop()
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
                guard self.sawEditor, self.edit == nil else { return }
                WhisperServer.shared.stop()
                if self.job == nil, self.review == nil { self.leave() }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !CommandLine.arguments.contains("--check") {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(editorQuit(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
            sawEditor = FinalCut.running != nil
            watchEditor()
            // What an edit heard is kept for a month, also when no other edit follows.
            DispatchQueue.global(qos: .utility).async {
                EditListener.tidy()
                EditReviews().tidy()
            }
        }
        var arguments = Array(CommandLine.arguments.dropFirst())
        // Started by its former name (Helper/Former/FCPAudioMaster.c): an older version wants to know whether this is an update for it.
        let isFormer = arguments.contains("--formerly")
        arguments.removeAll { $0 == "--formerly" }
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
        for (flag, path) in [("--no-window", \CaptionService.noWindow), ("--picks-window", \CaptionService.showsPicks)] {
            if let index = arguments.firstIndex(of: flag) {
                self[keyPath: path] = true
                arguments.remove(at: index)
            }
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
        case "--edit-tech", "--edit-vlog":
            startEdit(arguments[0] == "--edit-vlog" ? .vlog : .tech, rehearsal: nil)
        case "--edit-tech-plan" where arguments.count > 1, "--edit-vlog-plan" where arguments.count > 1:
            startEdit(arguments[0] == "--edit-vlog-plan" ? .vlog : .tech, rehearsal: URL(fileURLWithPath: arguments[1], isDirectory: true))
        case "--edit-picks" where arguments.count > 1:
            // What Make Project does, for the picks in a folder.
            let place = URL(fileURLWithPath: arguments[1], isDirectory: true)
            startEdit(place.lastPathComponent.hasPrefix(EditStyle.vlog.rawValue) ? .vlog : .tech, rehearsal: nil, making: place)
        case "--ask-edit":
            // The question an edit starts with. With a file name, a picture of it is saved instead.
            if arguments.count > 1 {
                answer(EditStyleDialog.picture(to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the window." : "Could not draw the window.")
                break
            }
            answer(EditStyleDialog.ask().map { "\($0.name)." } ?? "Cancelled.")
        case "--ask-edit-tech" where arguments.count > 1, "--ask-edit-vlog" where arguments.count > 1:
            // A picture of the window that comes after it. Like --check it shows nothing on the screen.
            answer(EditDialog.picture(arguments[0] == "--ask-edit-vlog" ? .vlog : .tech, to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the window." : "Could not draw the window.")
        case "--ask-review" where arguments.count > 2:
            // The same of the window in which the picks of an edit are looked over, for the picks in a folder.
            answer(ReviewApp.picture(URL(fileURLWithPath: arguments[1], isDirectory: true), to: URL(fileURLWithPath: arguments[2])) ? "Saved a picture of the window." : "Could not draw the window.")
        case "--ask-echo" where arguments.count > 1:
            answer(EchoDialog.picture(to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the screen." : "Could not draw the screen.")
        case "--ask":
            // Shows the screen a voices balance starts with and says what was chosen. For checking the screen itself.
            if arguments.count > 1 {
                answer(LevelsDialog.picture(to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the screen." : "Could not draw the screen.")
                break
            }
            let chosen = LevelsDialog.ask()
            answer(chosen.map { String(format: "Speech %g dB, limiter %g dB.", $0.speech, $0.limit) } ?? "Cancelled.")
        case "--customize-captions":
            // The window Customize Captions opens. With a file name, a picture of it is saved instead.
            if arguments.count > 1 {
                answer(CaptionStyleDialog.picture(CaptionStyle.saved, to: URL(fileURLWithPath: arguments[1])) ? "Saved a picture of the window." : "Could not draw the window.")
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
                case .upToDate(let version): message = "FCP Toolkit \(version) is the latest version."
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
            answer(Self.diagnostic(former: isFormer))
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
        guard !hasToWait() else { return }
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
            // Its sound has not come: the system's reader may be standing still. A new helper has a new one.
            if edit == nil, SoundReader.underWay > 0 { isStuck = true }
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
        notice.show("Close the FCP Toolkit window first.", lasting: 4)
    }

    /// Customize Captions: the font and size new captions get. Final Cut waits on this call, so the window comes up
    /// after it returns.
    @objc(customizeCaptions:userData:error:)
    func customizeCaptions(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        fromService = true
        guard !asking else { pointToWindow(); return }
        guard !hasToWait() else { return }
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
        guard !hasToWait() else { return }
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
        // Which one it is, is seen now (`FinalCut.running`).
        _ = FinalCut.running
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

    /// True, and says so, when a command cannot begin now. An edit has Final Cut in use for a few seconds at its beginning and at its
    /// end. And a helper that is stuck makes way for a new one as soon as its edit is over: what is begun in it would not come back
    /// either, and the edit would wait for that.
    private func hasToWait() -> Bool {
        if isStuck, job == nil {
            if edit == nil {
                telling?.cancel()
                telling = nil
                // It would stay as long as the window with the picks does. That one closes, and opens again with the last picks.
                let picks = review == nil ? "" : " Your picks are kept: choose \(review!.style.way), on the same clips to open them again."
                review?.window.stop()
                review = nil
                notice.show("FCP Toolkit has to restart. Choose the command again in a few seconds.\(picks)", lasting: picks.isEmpty ? 4 : 8)
                quit(after: picks.isEmpty ? 3 : 7)
            } else { notice.show("\(editStyle.title) is running. Choose the command again when it has finished.", lasting: 4) }
            return true
        }
        guard let editTurn else { return false }
        notice.show(editTurn.said(editStyle), lasting: 3)
        remind(after: 3)
        return true
    }

    /// What there is to do in the browser stays on the screen, also when another message has taken its place for some seconds.
    private func remind(after seconds: Double) {
        guard editTurn == .errand else { return }
        let mine = editNumber
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((seconds + 0.5) * 1e9))
            guard let self, editNumber == mine, editTurn == .errand, !editEnds, !notice.isShowing else { return }
            notice.show(editSaid.text)
        }
    }

    /// Editing Assistant: a first cut of raw footage. It asks what kind of video it is, and the edit of that kind begins.
    @objc(aiEdit:userData:error:)
    func aiEdit(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        fromService = true
        guard !asking else { pointToWindow(); return }
        // Each kind had an entry of its own once, and a Final Cut that was open during the update can still have those in its menu.
        let named = userData.flatMap(EditStyle.init)
        // The picks of the last edit are still on the screen, perhaps behind everything else. One cut at a time.
        if let review, edit == nil {
            review.window.show(at: nil)
            notice.show("These are the picks of your last \(review.style.title). Make the project or close the window, then choose \(EditStyle.command) again.", lasting: 6)
            return
        }
        if edit != nil {
            let name = editStyle.title, said = editSaid.text.isEmpty ? "\(name) is running." : editSaid.text
            // The next message about the same step does not wipe the answer off.
            editSaid.at = Date()
            // Once the new project is on its way into Final Cut there is nothing left to stop.
            if editEnds || editTurn == .importing { notice.show(editEnds ? "\(name) is stopping. One moment." : said, lasting: 4); return }
            if let named, named != editStyle { notice.show("\(said) Choose \(EditStyle.command) when that is done.", lasting: 6); remind(after: 6); return }
            // An edit runs for a quarter of an hour. Whoever chooses the command again most likely wants to know how far it is.
            guard Date() < editStops else {
                editStops = Date().addingTimeInterval(8)
                notice.show("\(said) Choose \(EditStyle.command) once more to stop it.", lasting: 6)
                remind(after: 6)
                return
            }
            stopEdit()
            return
        }
        guard job == nil else {
            notice.show(captionBegan != nil ? "A caption is being made. Choose the command again in a moment." : "A balance is running. Choose \(EditStyle.command) when it has finished.", lasting: 4)
            return
        }
        guard !hasToWait() else { return }
        if let named { startEdit(named, rehearsal: nil); return }
        // Final Cut waits on this call, so the question comes up after it returns. Which one it is, is seen now (`FinalCut.running`).
        _ = FinalCut.running
        asking = true
        exit?.invalidate()
        DispatchQueue.main.async { [self] in
            let chosen = askStyle()
            asking = false
            guard let chosen else {
                notice.show("Cancelled. Nothing was changed.", lasting: 4)
                quit(after: Self.linger)
                return
            }
            startEdit(chosen, rehearsal: nil)
        }
    }

    /// `making` is the folder with the picks the project is to be made of. Only new caption lines may need proofreading. Final Cut is only
    /// needed at the end.
    private func startEdit(_ style: EditStyle, rehearsal: URL?, making: URL? = nil, leaveCuts: Bool? = nil) {
        guard job == nil || making != nil, edit == nil else { return }
        exit?.invalidate()
        telling?.cancel()
        telling = nil
        editNumber += 1
        let mine = editNumber
        // In use from now on, and not from the moment the task gets its turn: another command could come in between.
        (editStyle, editTurn, editSaid, editStops, editEnds) = (style, making == nil ? .reading : nil, ("", "", .distantPast), .distantPast, false)
        if making == nil { resultEnds = .distantPast }
        edit = Task { @MainActor [weak self] in
            guard let self else { return }
            var run = newEdit(style)
            let ask = run.ask, idle = run.idle
            run.status = { [weak self] in if self?.editNumber == mine { self?.sayEdit($0) } }
            run.borrows = { [weak self] in if self?.editNumber == mine { self?.editTurn = $0 } }
            run.isBusy = { [weak self] in self?.isTaken ?? true }
            // A caption needs Whisper. A balance does not.
            run.keepsWhisper = { [weak self] in self?.captionBegan != nil }
            run.stands = { [weak self] in self?.isStuck = true }
            run.rehearsal = rehearsal
            run.onlyProject = onlyProject
            run.making = making
            run.reviewLeaveCuts = leaveCuts
            if !noWindow || showsPicks, rehearsal == nil { run.opensReview = { [weak self] place, spot, isWanted in self?.openReview(place, style, at: spot, isWanted: isWanted) ?? false } }
            run.ask = { [weak self] style, subject, minds in
                if self?.noWindow == true { return EditOptions.remembered(style, minds: minds) }
                self?.asking = true
                defer { self?.asking = false }
                self?.notice.hide()
                return ask(style, subject, minds)
            }
            var message: String, lasting = 10.0
            do { message = try await run.run() } catch {
                let goesOn = EditJudge.updating.map { "The update of \($0.program) goes on by itself." }
                message = error is CancellationError ? "\(style.title) stopped. \(goesOn ?? "Nothing was changed.")" : error.localizedDescription
                if error is AIEdit.Cancelled { lasting = 4 }
                // Half an hour of choosing is not lost with it.
                if making != nil { message += " Your picks are kept: choose \(style.way), on the same clips to open them again." }
            }
            if editNumber == mine { endEdit(message, lasting: lasting, idle: idle) }
        }
    }

    /// Opens the window with the picks of an edit. False when there can be none. It takes the keyboard only from somebody who has just asked
    /// for it.
    private func openReview(_ place: URL, _ style: EditStyle, at spot: EditReview.Spot? = nil, isAgain: Bool = false, isWanted: Bool = false) -> Bool {
        guard review == nil, let window = newReview(place, { [weak self] end in self?.closed(place, end) }) else { return false }
        review = (window, style, place, isAgain)
        if isWanted { window.show(at: spot) }
        return true
    }

    /// The window is gone: the editor wants the project, or not now.
    private func closed(_ place: URL, _ end: ReviewRun.End) {
        guard let review, review.place == place else { return }
        self.review = nil
        review.window.stop()
        // "Look it over" has been done.
        if isEditsResult { resultEnds = .distantPast }
        let kept = "Your picks are kept. Choose \(review.style.way), on the same clips to go on.", edit = newEdit(review.style), idle = edit.idle
        switch end {
        case .make, .later, .unsaved: edit.reviews.closed(place, byItself: false)
        case .lost: edit.reviews.closed(place, byItself: true)
        case .unreadable: break
        }
        switch end {
        // What is stuck would keep the project from being made as well.
        case .make where isStuck:
            tell("FCP Toolkit has to restart first. Your picks are kept: in a few seconds, choose \(review.style.way), on the same clips, and press Open Last Picks.", lasting: 8, idle: idle)
            quit(after: 7)
            return
        case .make(let leaveCuts):
            // It can take minutes until there is anything to see of it.
            if job != nil || asking { notice.show("The project is being made. It goes to Final Cut as soon as the other command has finished.", lasting: 5) }
            startEdit(review.style, rehearsal: nil, making: place, leaveCuts: leaveCuts)
            return
        case .later: say(kept, lasting: 6)
        case .unsaved: say("The last changes to your picks could not be saved.", lasting: 8)
        // Whatever it was, it is most likely over: the drive is back, or the one frame that cannot be shown is behind.
        case .lost(atOnce: false) where !review.isAgain && openReview(place, review.style, isAgain: true): return
        case .lost: tell("The window with the picks closed by itself. \(kept)", lasting: 10, idle: idle)
        case .unreadable: tell("The picks could not be opened. Choose \(EditStyle.command) again.", lasting: 10, idle: idle)
        }
        quit(after: fromService ? Self.linger : 6)
    }

    /// Shows a message, unless a command is at work that has more important things to say.
    private func say(_ message: String, lasting seconds: TimeInterval) { if !isTaken { notice.show(message, lasting: seconds) } }

    /// Stops the edit. It comes back at once from nearly everything, but a drive that was asleep can take a moment. One that has
    /// not come back after `stopsWithin` is left to itself, and the next command is for a new helper.
    private func stopEdit() {
        editEnds = true
        edit?.cancel()
        // This message has just taken the place of another command's result, and nobody has to wait for that to be read. It goes by itself in
        // any case: the end of the edit waited for it to go once, and it for the end of the edit.
        if job == nil, !asking { resultEnds = .distantPast }
        notice.show("Stopping \(editStyle.title)…", lasting: stopsWithin + 2)
        let mine = editNumber
        Task { @MainActor [weak self] in
            guard let seconds = self?.stopsWithin else { return }
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard let self, editNumber == mine, edit != nil else { return }
            isStuck = true
            // An edit left behind may never get to where it lets go of Whisper.
            if captionBegan == nil { WhisperServer.shared.stop() }
            endEdit("\(editStyle.title) stopped. Nothing was changed, and what was heard so far is kept.", lasting: 10)
        }
    }

    private func endEdit(_ message: String, lasting seconds: TimeInterval, idle: @escaping () -> Double = AIEdit.sinceInput) {
        editNumber += 1
        (edit, editTurn, editEnds) = (nil, nil, false)
        // From the command line nobody is waited for.
        if fromService { tell(message, lasting: seconds, idle: idle) } else { report(message, final: true, lasting: seconds) }
        quit(after: fromService ? Self.linger : 6)
    }

    /// Another command is at work or asks something, or its result has not been on the screen for long enough.
    private var isTaken: Bool { job != nil || asking || Date() < resultEnds }

    /// Says how an edit ended when somebody can see it: not among the messages of a balance that is running, and not to an empty
    /// chair. Nobody knows when to look for the end of something that takes a quarter of an hour, and when it went wrong this
    /// message is all there is of it.
    private func tell(_ message: String, lasting seconds: TimeInterval, idle: @escaping () -> Double) {
        telling?.cancel()
        telling = Task { @MainActor [weak self] in
            guard let self else { return }
            func wait(while condition: () -> Bool) async throws { while condition() { try await Task.sleep(nanoseconds: 500_000_000) } }
            do {
                if isTaken { try await wait { self.isTaken || self.notice.isShowing } }
                if idle() > 15 {
                    report(message, final: false)
                    try await wait { idle() > 15 }
                }
                report(message, final: true, lasting: seconds)
                isEditsResult = true
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                telling = nil
            } catch {}
        }
    }

    /// What an edit says while it runs. It runs for long, and its message must not stand over the timeline all that time: each
    /// new step is shown for a few seconds, and the step it is at once a minute.
    private func sayEdit(_ message: String) {
        guard edit != nil, !editEnds else { return }
        UserDefaults.standard.set(message, forKey: "lastStatus")
        editSaid.text = message
        let stage = AIEdit.step(message)
        // A caption or a balance that is at work says more important things, and so does its result. A step that began meanwhile
        // is shown after that.
        if !isTaken, editTurn != nil || stage != editSaid.stage || Date().timeIntervalSince(editSaid.at) > 60 {
            (editSaid.stage, editSaid.at) = (stage, Date())
            notice.show(message, lasting: editTurn == nil ? 5 : nil)
        }
        if let stopAt, message.contains(stopAt) { self.stopAt = nil; stopEdit() }
    }

    /// Balances the open project's audio, or undoes the last balance. These runs take minutes, not seconds.
    private func startBalance(undo: Bool, rehearsal: URL?, scope: BalanceScope = .voices) {
        guard job == nil else { return }
        exit?.invalidate()
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            var begun = false
            do {
                var balance = AudioBalance()
                balance.began = { begun = true }
                // The run's messages all begin "Balancing audio". A music run says so.
                balance.status = { [weak self] in self?.report(scope == .music ? $0.replacingOccurrences(of: "Balancing audio", with: "Balancing music") : $0, final: false) }
                balance.rehearsal = rehearsal
                balance.onlyProject = onlyProject
                balance.scope = scope
                balance.levels = levels
                report(undo ? "Undoing audio balance…" : scope == .music ? "Balancing music…" : "Balancing audio…", final: false)
                report(try await (undo ? balance.undo() : balance.run()), final: true)
            } catch {
                report(error is CancellationError ? AudioBalance.stopped(undoing: undo, begun: begun) : error.localizedDescription, final: true)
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
            var begun = false
            do {
                var echo = EchoReduction()
                echo.began = { begun = true }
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
                report(error is CancellationError ? AudioBalance.stopped(undoing: false, begun: begun) : error.localizedDescription, final: true)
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
        if final { (resultEnds, isEditsResult) = (Date().addingTimeInterval(lasting), false) }
        if final, let statusFile { try? message.write(to: statusFile, atomically: true, encoding: .utf8) }
        if !final, let stopAt, message.contains(stopAt) {
            self.stopAt = nil
            job?.cancel()
        }
    }

    /// What a run from the command line has to say that shows nothing on the screen: into the `--status` file, or printed. Then the
    /// helper goes.
    private func answer(_ message: String) {
        if let statusFile { try? message.write(to: statusFile, atomically: true, encoding: .utf8) } else { print(message) }
        quit(after: 0.1)
    }

    private func quit(after seconds: TimeInterval) {
        exit?.invalidate()
        // A helper that has put an update in its own place is the old version, and does not stay around. Nor does one that is
        // stuck, beyond its last message.
        exit = Timer.scheduledTimer(withTimeInterval: replaced ? min(seconds, 4.3) : isStuck ? min(seconds, 12) : seconds, repeats: false) { _ in
            Task { @MainActor in if self.job == nil { self.leave() } }
        }
        // After a command is the time to look for an update: once a day, in the background, and it only goes in
        // when the helper quits.
        if fromService { Updater.lookSoon() }
    }
}

@main struct FCPToolkit {
    @MainActor static func main() {
        // A copy of the helper started to hold the Whisper server on its leash is nothing but that. And one that shows the picks of an
        // edit is only that window.
        Leash.runIfAsked()
        ReviewApp.runIfAsked()
        // Before anything is read. Not for a question, which an older version asks while it is at work itself, and not in a copy for tests, which has no commands.
        if !CommandLine.arguments.contains("--check"), Bundle.main.object(forInfoDictionaryKey: "NSServices") != nil { Toolkit.moveIn() }
        let app = NSApplication.shared
        // Never become the active app: the editor must keep keyboard focus.
        app.setActivationPolicy(.prohibited)
        if let answer = CaptionService.probe(Array(CommandLine.arguments.dropFirst())) {
            print(answer)
            return
        }
        let service = CaptionService()
        app.delegate = service
        withExtendedLifetime(service) { app.run() }
    }
}
