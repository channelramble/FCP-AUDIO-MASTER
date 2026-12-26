import AppKit
import os

/// Edit Tech and Edit Vlog: from raw footage in the timeline to a first cut, the way the author cuts.
///
/// Final Cut is needed twice, for a few seconds each: to copy the clips at the beginning, and to take in the new project at
/// the end. In between the footage is listened to, the transcript goes to whoever decides, and the editor works on.
///
/// When the picks are there, the editor may look them over (`ReviewWindow`). That can take a minute or a week, and no edit waits for
/// it: this one puts everything down (`EditReviews`), opens the window and is over. The project is made by a second, short one.
///
/// So only those two turns and the window after the first are on the main thread. Final Cut waits for the helper whenever a
/// command is chosen, and the captions and balances made meanwhile need that thread. For three hours of footage the steps
/// around the question take up to half a second each, and a drive that was asleep takes seconds to say whether a file is there.
struct AIEdit {
    /// What Final Cut is in use for. Other commands have to wait that long.
    enum Turn {
        case reading, importing
        /// Final Cut is free, but the window comes back as soon as somebody is signed in, and it takes the keyboard.
        case errand

        /// What another command is told.
        func said(_ style: EditStyle) -> String {
            switch self {
            case .reading: return "\(style.title) is reading the timeline. Try again in a moment."
            case .importing: return "\(style.title) is handing its project to Final Cut. Try again in a moment."
            case .errand: return "\(style.title) is waiting for a sign-in or an update. Choose \(EditStyle.command) twice to stop it."
            }
        }
    }

    /// The window was closed with Cancel.
    struct Cancelled: LocalizedError { var errorDescription: String? { "Cancelled. Nothing was changed." } }

    var style: EditStyle
    /// Told what the edit is at. Nothing waits for it.
    var status: @MainActor (String) -> Void = { _ in }
    /// Told when Final Cut's timeline and the clipboard are in use, and with nil when they are free again.
    var borrows: @MainActor (Turn?) -> Void = { _ in }
    /// Whether another command of the helper is at work in Final Cut. The new project waits for it.
    var isBusy: @MainActor () -> Bool = { false }
    /// Whether something else still needs Whisper when the listening is over.
    var keepsWhisper: @MainActor () -> Bool = { false }
    var ask: @MainActor (EditStyle, EditDialog.Subject, [EditJudge.Mind]) -> EditOptions? = { EditDialog.ask($0, $1, minds: $2) }
    /// Opens the window in which a cut that was put down is looked over. When somebody has just asked for it, it comes in front of
    /// everything, at the line they were at. Nil where there is no window, and false when it does not open: then the project is made at once.
    var opensReview: (@MainActor (URL, _ spot: EditReview.Spot?, _ isWanted: Bool) -> Bool)?
    /// Saved picks skip listening and line selection. New caption text can still need proofreading.
    var making: URL?
    /// The review window's choice applies to this project only, not future edits or saved picks.
    var reviewLeaveCuts: Bool?
    var reviews = EditReviews()
    /// Where Final Cut puts what is copied.
    var board = NSPasteboard.general
    /// Final Cut at the end of the edit.
    var editor = EditLibrary.Editor()
    /// For how many seconds nobody has touched the keyboard or the mouse, and for how many no key and no button was pressed.
    var idle: @Sendable () -> Double = AIEdit.sinceInput
    var still: @Sendable () -> Double = AIEdit.sincePress
    /// Hears a file.
    var ears = Ears()
    /// Reads how loud a stretch of a file is: from a second on, for some seconds.
    var measure: @Sendable (URL, Double, Double, LevelMeter.Tracks?) async -> LevelMeter.Reading = { await LevelMeter.read($0, from: $1, duration: $2, tracks: $3) }
    /// After how many seconds without a sign something is taken to stand still for good, and who is told then.
    var standstill = 60.0
    var stands: @MainActor () -> Void = {}
    /// Opens the report beside Final Cut.
    var shows: @MainActor (URL) -> Void = { AudioBalance.open($0) }
    /// When set, the edit works out everything and writes it here. Final Cut gets nothing.
    var rehearsal: URL?
    var onlyProject: String?
    var language = EditListener.language

    /// What an edit listens with.
    struct Ears {
        /// Gets ready for a language. `waiting` hears when Apple's speech model has to be fetched first.
        var open: @Sendable (_ language: String, _ waiting: @escaping @Sendable (Bool) -> Void) async throws -> Void = { try await Transcriber.locale(for: $0, waiting: $1) }
        var hear: @Sendable (URL, _ parts: [EditStretch], _ language: String, _ whisper: Bool, _ pause: @escaping @Sendable (Double) -> Double) async throws -> EditHearing = {
            try await EditListener.hear($0, parts: $1, language: $2, whisper: $3, pause: $4)
        }
    }

    /// What an edit works on, once Final Cut has handed it over.
    struct Job {
        var project: String
        var shoot: EditShoot
        /// The recordings' files, one for each.
        var files: [URL]
        var home: EditHome
        var name: String
        var options: EditOptions
        /// Final Cut's own description of a project file, to check the new one against.
        var form: URL?
        /// Whether the title for captions is installed.
        var hasTitle = true

        /// Final Cut's names for the files.
        var media: Set<String> { Set(shoot.recordings.map(\.asset.identifier)) }
    }

    /// What an edit comes to.
    struct Result {
        var project: EditProject
        var report: EditReport
        var document: String
        /// What is wrong with the document, if anything is. Final Cut does not get it then.
        var mistake: String?
        /// Something did not work, and stands among the report's notes.
        var hasTrouble = false
        /// The editor has been through all of it before it was made.
        var isLookedOver = false
        /// Where the cut is kept that it was made of.
        var cut: URL?
    }

    /// What an edit knows once it is decided what stays. All that is left to do from here takes a minute or two.
    struct Thought {
        /// The shoot. A clip that could not be listened to counts as one without sound, and is among the `unheard`.
        var shoot: EditShoot
        /// What was heard, by the file's identifier.
        var heard: [String: EditHearing]
        var phrases: [EditPhrase]
        var decision: EditDecision
        /// Who decided, as the report names it.
        var mind: String
        var notes = [String]()
        var unheard = [Int]()
    }

    @Sendable static func sinceInput() -> Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
    @Sendable static func sincePress() -> Double { [.keyDown, .leftMouseDown].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min()! }

    // MARK: Running

    @MainActor
    func run() async throws -> String {
        let order: Order?
        do { order = making == nil ? try await prepare() : nil } catch let error as CaptionError { throw CaptionError(Self.adapted(error.message)) }
        // Nobody may be at the Mac for most of it. One that goes to sleep stops listening, and loses the answer on its way. Not before the
        // start window is closed: that can stay open all night.
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: style.title)
        defer { ProcessInfo.processInfo.endActivity(awake) }
        if let making { return try await deliver(from: making) }
        guard let order else { throw Cancelled() }
        var result: Result, folder: URL?
        let job = order.job, copied = order.copied, key = order.key
        do {
            if let picks = order.picks {
                folder = picks.folder
                let reviews = reviews
                let place = try await Task.detached {
                    let place = try reviews.part(picks, of: job.project)
                    try reviews.renew(place, for: job, timeline: picks.found == .footage ? copied : nil) { $0.url(editor: order.editor) }
                    return place
                }.value
                folder = place
                // Its window does not last, whatever the reason is. The work in it is not lost over that.
                if picks.isStuck { return try await deliver(from: place) }
                guard let said = try await look(over: place, seconds: picks.seconds, at: order.spot, isWanted: true) else { throw CaptionError("The window with the picks could not be opened. They are kept: choose \(style.way), to try again.") }
                return said
            }
            var thought = try await think(job)
            // Kept also when nobody wants to look now: after a look at the project in Final Cut there may be a take to change. A cut is
            // not lost over a full disk, only that possibility.
            if rehearsal == nil {
                let (reviews, style, job) = (reviews, style, job), kept = thought
                do {
                    let (place, seconds) = try await Task.detached {
                        let review = EditReview(kept.shoot, phrases: kept.phrases, decided: kept.decision, style: style)
                        return (try reviews.keep(job, kept, review, style: style, timeline: copied, key: key), review.seconds)
                    }.value
                    folder = place
                    if job.options.review, opensReview != nil {
                        if let said = try await look(over: place, seconds: seconds) { return said }
                        thought.notes.append("The window to look over the picks could not be opened. Choose \(style.way), on the same clips to try again.")
                    }
                } catch where !(error is CancellationError) {
                    if job.options.review { thought.notes.append("The picks could not be saved, so there was no window to look them over: \(error.localizedDescription)") }
                }
            }
            result = try await build(job, thought, savedIn: folder)
            result.cut = folder
        } catch is CancellationError { throw CaptionError("\(style.title) stopped. Nothing was changed, and \(folder == nil ? "what was heard so far is kept." : "the picks are kept: choose \(style.way), on the same clips to look them over.")") }
        guard let rehearsal else { return try await deliver(result, of: job) }
        try FileManager.default.createDirectory(at: rehearsal, withIntermediateDirectories: true)
        try copied.write(to: rehearsal.appendingPathComponent("timeline.archive"))
        try result.document.write(to: rehearsal.appendingPathComponent("edit.fcpxml"), atomically: true, encoding: .utf8)
        try result.report.text.write(to: rehearsal.appendingPathComponent("edit.txt"), atomically: true, encoding: .utf8)
        if let mistake = result.mistake { throw CaptionError("The project file has a mistake in it: \(mistake)") }
        return "Rehearsed: \(EditReport.clock(result.report.seconds)) of \(EditReport.clock(job.shoot.seconds)) would stay"
    }

    /// What Final Cut's side of the helper says, as it is right for an edit. The other commands want a click in the timeline when
    /// something does not work. Here that would land on one clip and leave out all the others. And an edit has made no changes yet.
    static func adapted(_ said: String) -> String {
        [(" and click in its timeline.", " with your footage, then try again."), ("Click in the timeline and try again.", "Select the clips in the timeline and try again."), ("Changes made so far are kept.", "Nothing was changed.")]
            .reduce(said) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Opens the window in which the picks are looked over, and says so. Its first moment is not in the middle of a word somebody types,
    /// nor over what another command is at: for half a minute it waits for a pause. `isWanted` when somebody has just asked for it.
    /// Nil when there can be no window.
    @MainActor
    private func look(over place: URL, seconds: Double, at spot: EditReview.Spot? = nil, isWanted: Bool = false) async throws -> String? {
        // A balance can take minutes. Whoever asks meanwhile must not hear that somebody is still reading.
        if isBusy() { status("\(style.title): the picks are ready. Their window opens as soon as the other command has finished…") }
        var patience = isWanted ? 0 : 60
        while isBusy() || (patience > 0 && idle() < 2) {
            if !isBusy() { patience -= 1 }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        try Task.checkCancellation()
        guard opensReview?(place, spot, isWanted) == true else { return nil }
        // Over an editor that fills the whole screen macOS shows no other program's window.
        return "\(style.title): \(EditReport.clock(seconds)) picked. Look it over, or press Make Project." + (isWanted ? "" : " No window in sight? Choose \(EditStyle.command) again.")
    }

    /// Makes the project of a cut that was looked over, and hands it to Final Cut.
    @MainActor
    private func deliver(from place: URL) async throws -> String {
        status("\(style.title): making the project from your picks…")
        let reviews = reviews
        let cut = try await Task.detached { try reviews.open(place) }.value
        var job = cut.job
        if let reviewLeaveCuts { job.options.leaveCuts = reviewLeaveCuts }
        var result = try await build(job, cut.thought, looked: cut.review, savedIn: place)
        (result.isLookedOver, result.cut) = (true, place)
        return try await deliver(result, of: job)
    }

    /// What comes of Final Cut's first turn.
    private struct Order {
        var job: Job
        /// The clips as they were copied.
        var copied: Data
        /// The name cuts of this footage are kept under.
        var key: String?
        /// The picks that are to be opened once more, in place of a new cut, and the moment of the footage the editor was at.
        var picks: EditReviews.Last?
        var spot: EditReview.Spot?
        /// Final Cut's process.
        var editor: pid_t
    }

    /// Final Cut's first turn: what is selected, where it belongs, and what the editor wants done with it.
    @MainActor
    private func prepare() async throws -> Order {
        borrows(.reading)
        defer { borrows(nil) }
        let fcp = try await back()
        guard !fcp.projectName.isEmpty else { throw CaptionError("Open the project with your footage, then try again.") }
        if let onlyProject, fcp.projectName != onlyProject {
            throw CaptionError("Final Cut is showing “\(fcp.projectName)”, not “\(onlyProject)”. Nothing was changed.")
        }
        status("\(style.title): reading “\(fcp.projectName)”…")
        let begun = EditJudge.updating
        async let ready = EditJudge.ready()
        let project = fcp.projectName, process = fcp.process, playhead = fcp.playhead, chosen = try await copy(fcp)
        func look(_ copy: (data: Data, isWhole: Bool)) async throws -> Seen {
            try await self.look(at: copy.data, isWhole: copy.isWhole, project: project, editor: process.processIdentifier, application: process.bundleURL, edition: process.bundleIdentifier)
        }
        var copied = chosen, seen: Seen
        do { seen = try await look(chosen) } catch let error as CaptionError where !chosen.isWhole && opensReview != nil && reviews.hasMade(project, style) {
            // In a project that was made of picks, somebody has clicked a line that is switched off or the title of the teaser. There is
            // nothing to cut in that, and the picks are what they want.
            copied = try await copy(fcp, all: true)
            guard let all = try? await look(copied), all.picks.first?.found == .made else { throw error }
            seen = all
        }
        var minds = await ready, remark: String?
        // An update that an edit before this one did not wait for. Until it is done there may be no tool at all. On a slow line that is a long
        // time, and somebody else can decide meanwhile, or the last picks be opened: after a minute or two the window comes in any case.
        if let mind = EditJudge.updating {
            borrows(.errand)
            status("\(style.title): \(EditJudge.Errand.update.said(mind))")
            let words = try await EditJudge.run(.update, mind, within: 120 * EditJudge.pace)
            try await pause()
            minds = await EditJudge.ready()
            remark = left(of: EditOptions.last(style).flatMap { $0.mind == mind ? $0 : nil } ?? .init(mind: mind), words)
            borrows(.reading)
        } else if begun != nil {
            // It has ended while the timeline was read, and the look at the tools can be older than that.
            minds = await EditJudge.ready()
        }
        // Stopped meanwhile: no window comes up for something that is over.
        try Task.checkCancellation()
        // What is decided on this Mac alone was learned from videos made at the desk. For a day out it would be a guess.
        if style == .vlog { minds.removeAll { $0 == .own } }
        // The last picks can be opened again without asking anybody.
        let canHelp = seen.lost == nil && [.claude, .codex].contains { EditJudge.errand(for: .init(mind: $0), EditJudge.standings) != nil }
        guard !minds.isEmpty || !seen.picks.isEmpty || canHelp else { throw CaptionError(EditJudge.updating.flatMap { _ in remark } ?? Self.nobody(EditJudge.standings)) }
        if seen.lost != nil { minds = [] }
        var job = seen.job
        var subject = EditDialog.Subject(name: job.name, clips: job.shoot.recordings.count, seconds: job.shoot.seconds, isWhole: copied.isWhole, left: job.shoot.left, takes: seen.takes, picks: seen.picks, missing: seen.missing, remark: remark, editor: process.processIdentifier)
        guard var options = ask(style, subject, minds) else { throw Cancelled() }
        // Somebody has to sign in first, or a tool to be brought up to date. The window comes back after it.
        while let errand = options.errand {
            borrows(.errand)
            (minds, subject.remark) = try await getReady(options.agent, errand)
            subject.before = options
            // Whoever goes on in the browser would think that it has not come through.
            if subject.remark == nil, still() < 2 { status("\(style.title): \(options.agent.mind.program) is ready. The window comes back when you pause for a moment…") }
            try await pause()
            borrows(.reading)
            guard let more = ask(style, subject, minds.filter { style == .tech || $0 != .own }) else { throw Cancelled() }
            options = more
        }
        job.options = options
        let picks = options.opens.flatMap { id in seen.picks.first { $0.id == id } }
        // A new cut needs all of its files. The window does not offer one then.
        if picks == nil, let lost = seen.lost { throw lost }
        // Without a window nobody was chosen, and there is nobody to sign in.
        if picks == nil, style == .vlog, options.mind == .own { throw CaptionError(Self.nobody(EditJudge.standings)) }
        // A project that has another name by now is only known by its clips. The raw footage begins with the first of them.
        let isAt = picks?.found == .made || (picks?.found == .clips && project != picks.flatMap { try? reviews.open($0.folder).job.project })
        return Order(job: job, copied: copied.data, key: seen.key, picks: picks, spot: isAt ? Self.spot(in: chosen.data, playhead: chosen.isWhole ? playhead : nil) : nil, editor: process.processIdentifier)
    }

    /// Final Cut, as soon as it is back. The question what kind of video it is has only just closed (`EditStyleDialog`). If macOS has to go
    /// back to Final Cut's desktop, it seems to have no window until then, and that gets more time than anything else that is missing.
    @MainActor
    private func back() async throws -> FinalCut {
        let began = Date()
        var said = false
        while true {
            do { return try FinalCut() } catch {
                let waited = Date().timeIntervalSince(began), isElsewhere = (error as? CaptionError)?.message == FinalCut.elsewhere
                guard waited < (isElsewhere ? 5 : 1.5) else { throw error }
                if isElsewhere, waited > 1, !said { said = true; status("\(style.title): waiting for Final Cut's window…") }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// The window takes the keyboard. It does not come in the middle of a word somebody types elsewhere, for half a minute at most: Return
    /// begins the edit.
    private func pause() async throws {
        var patience = 60
        while patience > 0, still() < 2 {
            patience -= 1
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// What there is to say when nobody waits for an update any more. Nil when it did what it was for.
    private func left(of agent: EditJudge.Agent, _ words: String) -> String? {
        let mind = agent.mind
        if EditJudge.updating == mind { return "\(mind.program) is still being updated, and that goes on by itself. Choose somebody else for this one, or choose \(EditStyle.command) again in a few minutes." }
        if EditJudge.tool(mind) == nil { return EditJudge.Trouble(mind: mind, kind: .gone).localizedDescription }
        return EditJudge.errand(for: agent, EditJudge.standings) == .update ? Self.failed(.update, agent, words) : nil
    }

    /// Why something that a tool was to do by itself was no use, in its own words.
    private static func failed(_ errand: EditJudge.Errand, _ agent: EditJudge.Agent, _ words: String) -> String {
        errand.failed(agent) + (words.isEmpty ? "" : " It says: “\(brief(words, longest: 160))”")
    }

    /// Has a tool sign in or bring itself up to date, or both, until the one the editor wants can be asked. Gives who can be asked now, and
    /// what to say when it was no use.
    @MainActor
    private func getReady(_ wanted: EditJudge.Agent, _ first: EditJudge.Errand) async throws -> (minds: [EditJudge.Mind], remark: String?) {
        var agent = wanted, next: EditJudge.Errand? = first, words = [EditJudge.Errand: String](), minds = [EditJudge.Mind](), remark: String?
        while let errand = next {
            guard let said = words[errand] else {
                words[errand] = try await saying({ [mind = agent.mind] in errand.said(mind, isLong: $0 > 150 * EditJudge.pace) }) { try await EditJudge.run(errand, agent.mind) }
                minds = await EditJudge.ready()
                try Task.checkCancellation()
                if errand == .update, EditJudge.updating == agent.mind { return (minds, left(of: agent, "")) }
                // Nothing seemed to be wrong with it before either. Then it counts that this was no use.
                next = EditJudge.errand(for: agent, EditJudge.standings) ?? EditJudge.standings[agent.mind]?.lacked.flatMap { words[$0] == nil ? nil : $0 }
                continue
            }
            // It has been done, and is wanted all the same. What it said then is the reason, and not what another one has said since.
            remark = Self.failed(errand, agent, said)
            // Its own model may do, and that one only needs the sign-in.
            guard errand == .update, agent.model != nil else { break }
            agent.model = nil
            next = EditJudge.errand(for: agent, EditJudge.standings)
        }
        let left = EditJudge.standings[agent.mind]?.trouble ?? (EditJudge.tool(agent.mind) == nil ? .init(mind: agent.mind, kind: .gone) : nil)
        return (minds, remark ?? left?.localizedDescription)
    }

    /// What is known of the clips at hand before anybody is asked.
    private struct Seen {
        var job: Job
        /// A guess at how long the listening and the question take, in seconds.
        var takes = 0.0
        /// The name cuts of this footage are kept under.
        var key: String?
        var picks: [EditReviews.Last]
        /// "the file of IMG_1", when there can be no new cut over that, and what is said about it.
        var missing: String?
        var lost: CaptionError?
    }

    /// The moment of the footage somebody is at in a project: under the playhead when nothing is selected, or else at the beginning of the
    /// first clip that is. An edit's projects begin at zero.
    static func spot(in copied: Data, playhead: String?) -> EditReview.Spot? {
        guard let timeline = try? MixTimeline(clipboard: copied) else { return nil }
        let frame = playhead.flatMap { MixDriver.frame(of: $0, rate: Int((1 / timeline.frameSeconds).rounded())) }
        guard let clip = timeline.clips.first(where: { clip in clip.row == .main && frame.map { (clip.start..<clip.start + clip.frames).contains($0) } ?? (playhead == nil) }),
              let (media, begins) = clip.media.map({ ($0, clip.inFile(clip.sourceStart)) }) ?? clip.picture.map({ ($0.media, $0.start) }), let name = media.identifier else { return nil }
        // A piece begins a little before the first word in it.
        let inside = frame.map { Double($0 - clip.start) } ?? min(0.4 / timeline.frameSeconds, Double(clip.frames) / 2)
        return .init(media: name, second: begins + inside * timeline.frameSeconds * clip.fitted.pace)
    }

    /// Why Edit Vlog does not begin when there is nobody to ask, and what to do about it.
    static func nobody(_ standings: [EditJudge.Mind: EditJudge.Standing]) -> String {
        let why = [EditJudge.Mind.claude, .codex].compactMap { standings[$0]?.trouble?.localizedDescription }.first
        return "Edit Vlog goes by what was said, and needs Claude Code or Codex to judge that. \(why ?? "Neither is on this Mac: install one and sign in.")"
    }

    /// Copies what is selected in the timeline, or all of it when nothing is.
    @MainActor
    private func copy(_ fcp: FinalCut, all: Bool = false) async throws -> (data: Data, isWhole: Bool) {
        let loan = ClipboardLoan.shared.begin()
        defer { ClipboardLoan.shared.end(loan) }
        guard !all, !fcp.selected.isEmpty else { return (try await MixDriver.copyTimeline(fcp), true) }
        for attempt in 0..<3 {
            _ = fcp.area.set("AXFocused", kCFBooleanTrue)
            do {
                if let data = try await Self.taken(from: board, after: { try await fcp.choose(["Edit", "Copy"]) }) { return (data, false) }
            } catch is CaptionError where attempt < 2 && fcp.blockingWindow == nil {
                // Final Cut can be slow to take the keyboard back too, and its commands are dimmed until it has. `MixDriver.copyTimeline` is as
                // patient with a whole timeline.
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        throw CaptionError("Final Cut would not copy the selected clips. Select them again and try again.")
    }

    /// What a copy puts on the clipboard. Nil when nothing of Final Cut's comes: what was there before is never taken for it.
    @MainActor
    static func taken(from pasteboard: NSPasteboard, within seconds: Double = 8, after copy: () async throws -> Void) async throws -> Data? {
        let type = NSPasteboard.PasteboardType(finalCutClipboardType), before = pasteboard.changeCount
        try await copy()
        for _ in 0..<Int(seconds * 10) where pasteboard.changeCount == before { try await Task.sleep(nanoseconds: 100_000_000) }
        guard pasteboard.changeCount != before else { return nil }
        // The clipboard changes a moment before Final Cut has put the clips on it.
        for _ in 0..<20 {
            if let data = pasteboard.data(forType: type), data.count > 1000 { return data }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// Reads the copy, finds the files and the place for the new project, and says how long the rest will take. Nothing in here
    /// needs the main thread.
    private func look(at copied: Data, isWhole: Bool, project: String, editor: pid_t, application: URL?, edition: String?) async throws -> Seen {
        let shoot = try EditShoot(clipboard: copied)
        guard !shoot.recordings.isEmpty || shoot.left.isEmpty else {
            throw CaptionError("There is nothing to cut in \(isWhole ? "this timeline" : "the selection"), only \(shoot.left.map { EditShoot.count($0.count, $0.what) }.joined(separator: ", ")). \(style.title) cuts video clips with sound in the main storyline.")
        }
        guard shoot.recordings.contains(where: { !$0.isMute }) else {
            throw CaptionError(isWhole ? "This timeline has no clips with sound to cut." : "The selected clips have no sound to cut by. Select your footage and try again.")
        }
        // A file that was cut up before is there many times.
        var found = [String: URL](), files = [URL](), away = [String]()
        for recording in shoot.recordings {
            try Task.checkCancellation()
            // One that is not there keeps its place among them, with a path that nothing has.
            let file = found[recording.asset.identifier] ?? recording.media.url(editor: editor)
            if file == nil { away.append(recording.name) }
            found[recording.asset.identifier] = file
            files.append(file ?? Self.nowhere.appendingPathComponent(recording.asset.identifier))
        }
        // A folder that macOS keeps the helper out of looks the same as a drive that is not there.
        let its = Set(away).count == 1 ? "its" : "their", lost = CaptionError("Could not find \(Self.listed(away)). Connect \(its) drive, or allow \(its) folder in System Settings › Privacy & Security › Files & Folders.")
        let libraries = Set(shoot.recordings.compactMap(\.media.libraryID))
        guard let home = EditLibrary.home(of: project, footage: shoot.recordings.compactMap(\.media.relativePath), ids: libraries, in: MediaLocator.openLibraries(of: editor)) else {
            throw away.isEmpty ? CaptionError("Could not find the library this project is in, so there is no place for a new one. Nothing was changed.") : lost
        }
        let job = Job(project: project, shoot: shoot, files: files, home: home, name: EditLibrary.freeName(project, style, taken: EditLibrary.names(in: home.library)), options: EditOptions(),
                      form: EditLibrary.description(in: application), hasTitle: EditLibrary.hasTitle(for: edition))
        // Without a window for it nobody could open the last cut again.
        let key = away.isEmpty ? EditReviews.key(style, shoot, files: files, language: language) : nil, picks = opensReview == nil ? [] : reviews.last(key, style, project: project, home: home, media: job.media)
        // Somebody has thrown a bad take away, or put a clip from another drive into the finished project. A new cut would need its file, and
        // the picks that are there may well do without it.
        guard away.isEmpty || !picks.isEmpty else { throw lost }
        return Seen(job: job, takes: away.isEmpty ? Self.estimate(shoot, files: files, language: language) : 0, key: key, picks: picks, missing: away.isEmpty ? nil : Self.listed(away), lost: away.isEmpty ? nil : lost)
    }

    /// Stands in the path of a file that could not be found. Nothing is ever in there.
    static let nowhere = URL(fileURLWithPath: "/dev/null", isDirectory: true)

    /// "the file of IMG_1", "the files of IMG_1, IMG_2, IMG_3 and 4 more clips".
    static func listed(_ names: [String]) -> String {
        var names = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard names.count > 1 else { return "the file of \(names.first ?? "a clip")" }
        let more = names.count > 4 ? names.count - 3 : 0, last = more > 0 ? MixReport.count(more, "more clip") : names.removeLast()
        return "the files of \(names.prefix(more > 0 ? 3 : names.count).joined(separator: ", ")) and \(last)"
    }

    // MARK: Delivering

    /// Final Cut's second turn: hands it the new project, and says how that went.
    @MainActor
    private func deliver(_ result: Result, of job: Job) async throws -> String {
        // A balance or a caption that is at work in Final Cut comes first. So does a hand on the keyboard or the mouse, for half
        // a minute at most: what is typed while Final Cut is busy with an import could be lost.
        if isBusy() { status("\(style.title): the cut is done and goes to Final Cut as soon as the other command has finished…") }
        else if idle() < 2 { status("\(style.title): the cut is done and goes to Final Cut in a moment…") }
        var patience = 60
        while isBusy() || (patience > 0 && idle() < 2) {
            if !isBusy() { patience -= 1 }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        try Task.checkCancellation()
        borrows(.importing)
        defer { borrows(nil) }
        // Once Final Cut has the file there is nothing left to stop, so this part runs to its end whatever happens.
        return try await Task { @MainActor in try await finish(result, of: job) }.value
    }

    @MainActor
    private func finish(_ result: Result, of job: Job) async throws -> String {
        var result = result
        let home = job.home
        // The name was chosen a quarter of an hour ago. A project that has it by now would be taken for this one.
        let taken = await Task.detached { EditLibrary.names(in: home.library) }.value
        if taken.contains(where: { EditLibrary.plain($0) == EditLibrary.plain(result.project.name) }) {
            let name = EditLibrary.freeName(job.project, style, taken: taken)
            (result.project.name, result.report.name) = (name, name)
            result.document = result.project.document()
        }
        let place = try await Self.keep(result)
        let file = place.appendingPathExtension("fcpxml"), report = place.appendingPathExtension("txt")
        // Whoever has this project open and chooses the command again finds the picks it was made of. Also when its file is opened by hand,
        // because the drive or Final Cut was not there.
        if let cut = result.cut { reviews.made(result.project.name, in: cut) }
        // Somebody who has just been through every line does not need the list of them. When something did not work, or the project is not
        // there, it says why.
        var isNews = !result.isLookedOver || result.hasTrouble
        defer { if isNews { shows(report) } }
        let length = "\(EditReport.clock(result.report.seconds)) from \(EditReport.clock(job.shoot.seconds))"
        let folder = place.deletingLastPathComponent(), shown = folder == EditReport.folder ? "Movies › AI Edits" : (folder.path as NSString).abbreviatingWithTildeInPath

        /// The project is not there. The report opens all the same, and says so at its top.
        func undelivered(_ why: String, _ what: String) -> String {
            isNews = true
            let note = "NOT IN FINAL CUT YET: \(why) \(what)\nThe file: \(file.path)\n\(result.mistake.map { "The mistake: \($0)\n" } ?? "")\n"
            try? (note + result.report.text).write(to: report, atomically: true, encoding: .utf8)
            return "The cut is done (\(length)), but \(why) \(what)"
        }
        if result.mistake != nil { return undelivered("its project file has a mistake in it, so Final Cut did not get it.", "The report lists every cut.") }
        let open = "Open the project file in \(shown) to import it."
        switch await Self.missing(job, for: result.project.pieces) {
        case .library:
            // Named after that library no longer, or Final Cut would make an empty one where it was. Now it asks for one.
            try? Self.homeless(result.document).write(to: file, atomically: true, encoding: .utf8)
            return undelivered("the library “\(home.library.deletingPathExtension().lastPathComponent)” is not where it was.", open)
        case .footage(let clips): return undelivered(clips.isEmpty ? "the drive with the footage is not connected." : "\(Self.listed(clips)) could not be found.", "Connect \(clips.isEmpty ? "it" : "the drive"), then open the project file in \(shown).")
        case nil: break
        }
        if editor.isRunning() { status("\(style.title): handing “\(result.project.name)” to Final Cut…") }
        let end = await EditLibrary.hand(file, result.project.name, to: home, through: editor)
        if let kept = Self.kept(end, shown) { return undelivered(kept.why, kept.what) }
        let whole = Set(result.project.pieces.filter(\.isOn).map(\.recording)).filter { !job.shoot.recordings[$0].isMute && result.report.shoot.recordings[$0].isMute }.count
        return "“\(result.project.name)” is ready: \(length). It is in the event “\(home.event)”." + (whole > 0 ? " \(MixReport.count(whole, "clip")) could not be heard and \(whole == 1 ? "is" : "are") whole." : "")
            + ((Self.another(than: job.options.agent, result.report.decision) ?? (result.isLookedOver ? "To change a pick, stop at it there and choose \(style.way)." : nil)).map { " \($0)" } ?? "")
    }

    /// What kept the project from coming in, and what helps. Nil when it is there. `folder` is where its file lies.
    static func kept(_ end: EditLibrary.Handover, _ folder: String) -> (why: String, what: String)? {
        let open = "Open the project file in \(folder) to import it."
        switch end {
        case .arrived: return nil
        case .closed: return ("Final Cut is closed.", open)
        case .refused: return ("Final Cut did not take it.", open)
        // Its alert about a file it does not take has this title.
        case .waiting(let window?) where window.contains("Import XML"): return ("Final Cut did not take it. Its “Import XML” window says why.", open)
        case .waiting(let window?): return ("Final Cut has \(window) open.", "Close that, and the project comes in.")
        case .waiting(nil): return ("Final Cut has not taken it in yet.", "If it does not come, open the project file in \(folder).")
        }
    }

    /// A project file that names no library. How it is to be taken in stays the same.
    static func homeless(_ document: String) -> String { document.replacingOccurrences(of: #"\n[ \t]*<option key="library location"[^>]*/>"#, with: "", options: .regularExpression) }

    /// The clips whose files are not there are named, unless it is all of them.
    enum Missing: Equatable { case library, footage([String]) }

    /// What the new project needs and is no longer there. In place of a library that has gone Final Cut would make a new one,
    /// and a file that has gone could bring up an alert. One that no piece is from can be anywhere.
    static func missing(_ job: Job, for pieces: [EditPiece]) async -> Missing? {
        let files = FileManager.default
        guard files.fileExists(atPath: job.home.library.path) else { return .library }
        let needed = Set(pieces.filter(\.isOn).map(\.recording)).sorted(), gone = needed.filter { !files.fileExists(atPath: job.files[$0].path) }
        return gone.isEmpty ? nil : .footage(gone.count == needed.count ? [] : gone.map { job.shoot.recordings[$0].name })
    }

    /// Where the files of an edit go. When Movies cannot be written to, the helper's own folder will do: a quarter of an hour of
    /// work is not lost for want of a place.
    private static var folders: [URL] {
        [EditReport.folder, Toolkit.support.appendingPathComponent("AI Edits", isDirectory: true)]
    }

    /// Keeps the project file and the report, and gives their place without the ending.
    static func keep(_ result: Result, in folders: [URL] = AIEdit.folders, date: Date = Date()) async throws -> URL {
        let files = FileManager.default
        var why = ""
        for folder in folders {
            do {
                let first = try EditReport.file(result.project.name, date: date, in: folder)
                // Files are named after the minute, and nothing that is there is written over.
                let place = ([""] + (2...99).map { " \($0)" }).map { folder.appendingPathComponent(first.lastPathComponent + $0) }
                    .first { place in !["fcpxml", "txt"].contains { files.fileExists(atPath: place.appendingPathExtension($0).path) } } ?? first
                try result.document.write(to: place.appendingPathExtension("fcpxml"), atomically: true, encoding: .utf8)
                try result.report.text.write(to: place.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
                return place
            } catch { why = error.localizedDescription }
        }
        throw CaptionError("The cut is done, but its files could not be saved. \(why)")
    }

    // MARK: Telling

    /// Leaves something to the main thread. While one of the helper's windows is open, neither tasks nor the main queue get a turn
    /// there, but the run loop does (see `Notice`): an edit does not stand still because somebody is choosing a font.
    nonisolated static func later(_ work: @escaping @MainActor () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated(work) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// The same, for what the main thread alone may do, and waits for what comes of it.
    private static func onMain<Value>(_ work: @escaping @MainActor () -> Value) async -> Value {
        await withCheckedContinuation { continuation in later { continuation.resume(returning: work()) } }
    }

    private func say(_ text: String) {
        let status = status, line = "\(style.title): \(text)"
        Self.later { status(line) }
    }

    /// Says what it is at while something takes its time, and again every quarter of a minute. `text` gets the seconds gone by.
    private func saying<Value>(_ text: @escaping (Double) -> String, _ work: () async throws -> Value) async throws -> Value {
        let status = status, title = style.title, began = ProcessInfo.processInfo.systemUptime
        // Once cancelled it says nothing any more, so that nothing old comes after something new.
        let clock = DispatchSource.makeTimerSource(queue: .main)
        clock.schedule(deadline: .now(), repeating: 15 * EditJudge.pace)
        clock.setEventHandler { MainActor.assumeIsolated { status("\(title): \(text(ProcessInfo.processInfo.systemUptime - began))") } }
        clock.activate()
        defer { clock.cancel() }
        return try await work()
    }

    private struct Standstill: Error {}

    /// Waits for something that may never come back, such as the system's reader. When the time is over, or the edit is stopped,
    /// it is told to stop, and nobody waits for it any more.
    private static func within<Value: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let (results, said) = AsyncThrowingStream.makeStream(of: Value.self)
        let job = Task.detached { do { said.yield(try await work()) } catch { said.finish(throwing: error) } }
        // The clock stands still while the Mac sleeps. It goes in small steps on the main thread, and so it stands still while a
        // window of the helper is open, too: should the system want that thread for anything, it waits as long as the window is up.
        // Nor does it count while sound is read. Then it may be another command's turn, and `SoundReader` has a clock for that.
        let limit = Task { @MainActor in
            for _ in 0..<20 { repeat { try await Task.sleep(for: .seconds(seconds / 20), clock: .suspending) } while SoundReader.underWay > 0 }
            said.finish(throwing: Standstill())
        }
        defer { job.cancel(); limit.cancel() }
        for try await value in results { return value }
        throw CancellationError()
    }

    // MARK: Listening

    /// Whether Whisper takes part.
    private static func hasWhisper(for language: String) -> Bool { SecondOpinion.available && WhisperServer.tool != nil && SecondOpinion.hears(language) }

    /// How long listening takes, as a share of the footage. An hour was heard in seven minutes on the author's Mac, and takes ten
    /// while somebody works there and Whisper has its breaks. Apple's recognizer alone needs a minute and a half.
    private static func pace(_ whisper: Bool) -> Double { 1 / (whisper ? 6 : 40) }

    /// How long an edit takes, roughly, in seconds. `files` are the recordings' files, one for each.
    static func estimate(_ shoot: EditShoot, files: [URL], language: String = EditListener.language) -> Double {
        let whisper = hasWhisper(for: language), places = Dictionary(zip(shoot.recordings.map(\.asset.identifier), files), uniquingKeysWith: { first, _ in first })
        let unheard = parts(shoot).filter { identifier, parts in known(places[identifier].flatMap { key(identifier, $0) }, parts, in: language, whisper: whisper) == nil }
        return unheard.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.length } } * pace(whisper) + 150
    }

    /// What of each file is in the project, over all its recordings, by the file's identifier.
    static func parts(_ shoot: EditShoot) -> [String: [EditStretch]] {
        var found = [String: [EditStretch]]()
        for recording in shoot.recordings where !recording.isMute { found[recording.asset.identifier, default: []] += recording.parts }
        return found.mapValues { parts in
            var out = [EditStretch]()
            for part in parts.sorted(by: { $0.start < $1.start }) {
                if let last = out.last, part.start <= last.end + 0.01 { out[out.count - 1].end = max(last.end, part.end) } else { out.append(part) }
            }
            return out
        }
    }

    /// What was heard of a file is kept under this name: the file's identifier, its size and when it was last changed. One that was
    /// put in the place of another can have the same identifier, and is heard again. Nil when the file cannot be looked at.
    static func key(_ identifier: String, _ file: URL) -> String? {
        // In a library there is often only a link to the footage. Its own size and date say nothing.
        guard let found = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path), let size = found[.size] as? NSNumber, let changed = found[.modificationDate] as? Date else { return nil }
        return "\(String(identifier.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }.prefix(80)))-\(size)-\(Int(changed.timeIntervalSince1970))"
    }

    /// What was heard of a file before, when that is enough. What Apple heard alone while there was no Whisper is worth another
    /// listen now that there is.
    private static func known(_ key: String?, _ parts: [EditStretch], in language: String, whisper: Bool) -> EditHearing? {
        key.flatMap { EditListener.remembered($0, language: language) }.flatMap { $0.covers(parts) && ($0.by != "apple" || !whisper) ? $0 : nil }
    }

    /// Hears every file once. What was heard is kept, so another edit of the same footage starts where this one stops.
    private func listen(_ job: Job) async throws -> [String: EditHearing] {
        let needed = Self.parts(job.shoot), whisper = Self.hasWhisper(for: language)
        typealias Item = (identifier: String, name: String, file: URL, key: String?, length: Double)
        var heard = [String: EditHearing](), waiting = [Item]()
        for (index, recording) in job.shoot.recordings.enumerated() where !recording.isMute {
            let identifier = recording.asset.identifier
            guard heard[identifier] == nil, !waiting.contains(where: { $0.identifier == identifier }), let parts = needed[identifier] else { continue }
            // Before it is heard: a file that is changed meanwhile has another name the next time.
            let key = Self.key(identifier, job.files[index])
            if let known = Self.known(key, parts, in: language, whisper: whisper) { heard[identifier] = known; continue }
            waiting.append((identifier, recording.name, job.files[index], key, parts.reduce(0) { $0 + $1.length }))
        }
        // What was heard a month ago goes, also when there is nothing new to hear.
        EditListener.tidy()
        reviews.tidy()
        guard !waiting.isEmpty else { return heard }
        /// The drive can be unplugged at any time. Without it every clip that is still to come would be in the video whole.
        func checkDrive(_ item: Item) throws {
            guard !FileManager.default.fileExists(atPath: item.file.path) else { return }
            throw CaptionError("“\(item.name)” is not there any more. Connect the drive with the footage and choose \(EditStyle.command) again: what was heard so far is kept.")
        }
        try checkDrive(waiting[0])
        // Asked for here and not in the middle of the first clip, because it can take minutes the first time, which has to be
        // said, and because without it no clip can be heard.
        do {
            try await ears.open(language) { isFetching in if isFetching { say(MainActor.assumeIsolated { SpeechModel.notice }) } }
        } catch {
            try Task.checkCancellation()
            throw CaptionError(error.localizedDescription.replacingOccurrences(of: "press ⇧⌘J again", with: "choose \(EditStyle.command) again"))
        }
        if whisper { WhisperServer.shared.warm(language: language) }
        // The model takes three gigabytes of memory, and nothing more is asked of it when this is over, however it ends.
        defer { if whisper { Self.later { [keepsWhisper] in if !keepsWhisper() { WhisperServer.shared.stop() } } } }

        let whole = waiting.reduce(0) { $0 + $1.length }, rest: Double = job.options.mind == .own ? 20 : 120 + job.options.agent.effort.extra, idle = idle
        var done = 0.0, spent = 0.0, why = "", stuck = 0
        for (number, item) in waiting.enumerated() {
            try Task.checkCancellation()
            // The first minute is too short to tell by.
            let pace = done > 60 ? spent / done : Self.pace(whisper), left = (whole - done) * pace, least = (whole - done - item.length) * pace
            let began = ProcessInfo.processInfo.systemUptime
            do {
                let hearing = try await saying({ gone in
                    let minutes = max(1, Int(((max(left - gone, least) + rest) / 60).rounded()))
                    return "listening to \(waiting.count == 1 ? "the footage" : "clip \(number + 1) of \(waiting.count)"), about \(MixReport.count(minutes, "minute")) to go…"
                }) {
                    // Hearing a file takes a sixth of the time it plays. It gets twice as long as it plays up to the last moment that
                    // is used of it, and five minutes more.
                    let parts = needed[item.identifier] ?? []
                    return try await Self.within(standstill * (5 + (parts.last?.end ?? 0) / 30)) { [ears, language] in
                        try await ears.hear(item.file, parts, language, whisper) { took in
                            // The model works on the graphics chip, which Final Cut plays with. While somebody is at the Mac
                            // it takes breaks, so that playback stays smooth.
                            idle() < 5 ? took * 0.5 : 0
                        }
                    }
                }
                if let key = item.key { EditListener.remember(hearing, as: key) }
                heard[item.identifier] = hearing
            } catch {
                try Task.checkCancellation()
                try checkDrive(item)
                // The system hands out no more sound, and does not begin again in this program. Every file from here on would count as
                // one that cannot be read, and would be in the video whole.
                if SoundReader.isStuck { throw CaptionError("Listening came to a standstill at “\(item.name)”. Choose \(EditStyle.command) again: what was heard so far is kept.") }
                // One file that cannot be read does not stop the rest. It stays whole. So does one that is never done, but after a
                // second one of that kind nothing in this program will be heard any more.
                why = error.localizedDescription
                if error is Standstill {
                    Self.later(stands)
                    stuck += 1
                    guard stuck < 2 else { throw CaptionError("Listening came to a standstill at “\(item.name)”. Choose \(EditStyle.command) again: what was heard so far is kept.") }
                    why = "Choose \(EditStyle.command) again."
                }
            }
            done += item.length
            spent += ProcessInfo.processInfo.systemUptime - began
        }
        guard !heard.isEmpty else { throw CaptionError("Could not listen to any of the clips. \(why)") }
        return heard
    }

    // MARK: Making the cut

    /// Everything between Final Cut's two turns, when nobody looks the picks over. None of it holds up the main thread.
    func make(_ job: Job) async throws -> Result { try await build(job, think(job)) }

    /// Listens, asks, and knows what stays.
    func think(_ job: Job) async throws -> Thought {
        // Read first: without it nothing can be decided, and that is better known before the listening than after.
        let agent = job.options.agent, mind = agent.mind, guide = mind == .own ? "" : try EditJudge.guide(style, note: job.options.note)
        let heard = try await listen(job)
        try Task.checkCancellation()
        var shoot = job.shoot
        var phrases = [EditPhrase](), notes = [String](), unheard = [Int]()
        for index in shoot.recordings.indices where !shoot.recordings[index].isMute {
            guard let hearing = heard[shoot.recordings[index].asset.identifier] else {
                notes.append("“\(shoot.recordings[index].name)” could not be listened to\(Self.whole)")
                shoot.recordings[index].isMute = true
                unheard.append(index)
                continue
            }
            phrases += EditPhrase.phrases(of: hearing.sound, words: hearing.spoken, recording: index, within: shoot.recordings[index].parts, ends: EditPhrase.ends(style), from: phrases.count + 1)
        }
        guard phrases.contains(where: { !$0.isSilent }) else { throw CaptionError("No speech was found in these clips, so there is nothing to cut by.") }

        let transcript = EditTranscript(recordings: shoot.recordings.map { .init(name: $0.name, seconds: $0.seconds) }, phrases: phrases), text = transcript.text
        var decision = try await decide(agent, guide: guide, transcript: transcript, text: text)
        try Task.checkCancellation()
        decision.tidy(phrases)
        if style == .tech, mind != .own { decision.beginWithLines(phrases) }
        // Not with its lines named by the rules on this Mac: those were found the way this corrects.
        if style == .tech { decision.retakes = EditTakes.retakes(phrases, decision, once: mind == .own ? [] : decision.once.map(\.ids)) }
        // A teaser is a glimpse. One that runs on is a beginning told twice, and is only suggested, line by line. One nobody asked for is
        // suggested as it is.
        let isGlimpse = EditPlanner.isGlimpse(EditPlanner.opening(shoot, phrases: phrases, decision: decision, rhythm: .of(style)), shoot)
        if !job.options.opening || !isGlimpse {
            if isGlimpse, decision.opening.count > 1, decision.opening.allSatisfy(decision.keep.contains) { decision.teaser = decision.opening } else {
                decision.openings = (decision.opening + decision.openings).filter { decision.keep.contains($0) }
            }
            decision.opening = []
        }
        guard EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: .of(style)).contains(where: \.isOn) else { throw CaptionError("Nothing would be left of these clips, so no project was made.") }
        // The report names the model that has decided, and not the one that was asked.
        var signer = agent
        if let model = decision.model { signer.model = model }
        if let why = Self.another(than: agent, decision) { notes.append(why) }
        return Thought(shoot: shoot, heard: heard, phrases: phrases, decision: decision, mind: mind == .own ? Self.rules : signer.signature, notes: notes, unheard: unheard)
    }

    /// Said when another model has decided than the one that was chosen. The safeguards of a model can keep it from something that was said,
    /// and the tool goes on with the next one by itself.
    static func another(than agent: EditJudge.Agent, _ decision: EditDecision) -> String? {
        guard agent.model != nil, let model = decision.model else { return nil }
        return "\(agent.mind.program) switched from \(agent.title) to \(EditJudge.title(of: model, agent.mind)) for this one."
    }

    /// Who decided when nobody was asked, as the report names them.
    static let rules = "the rules on this Mac"

    /// How a note about a clip ends that could not be judged.
    private static let whole = " and is in the video whole."

    /// Makes the project of what stays: as it was decided, or as the editor has left it after looking it over.
    func build(_ job: Job, _ thought: Thought, looked: EditReview? = nil, savedIn folder: URL? = nil) async throws -> Result {
        let shoot = thought.shoot, phrases = thought.phrases, heard = thought.heard, agent = job.options.agent, mind = agent.mind, decision = looked?.decision ?? thought.decision, rhythm = looked?.rhythm ?? .of(style)
        let text = EditTranscript(recordings: shoot.recordings.map { .init(name: $0.name, seconds: $0.seconds) }, phrases: phrases).text
        var notes = thought.notes, sounds = [Int: EditSound](), hasTrouble = Self.another(than: agent, thought.decision) != nil
        func complain(_ text: String) { notes.append(text); hasTrouble = true }
        // The first notes are about the clips that could not be judged, one about each. The editor may have taken some out.
        for (number, index) in thought.unheard.enumerated() where decision.dropped.contains(index) && notes.indices.contains(number) && notes[number].hasSuffix(Self.whole) {
            notes[number] = notes[number].dropLast(Self.whole.count) + ", and you took it out."
        }
        for index in shoot.recordings.indices where !shoot.recordings[index].isMute { sounds[index] = heard[shoot.recordings[index].asset.identifier]?.sound }
        let opening = EditPlanner.opening(shoot, phrases: phrases, decision: decision, rhythm: rhythm)
        // Whoever has looked it over knows why there is none.
        if job.options.opening, opening.isEmpty, looked == nil { notes.append(mind == .own ? "There is no teaser: the rules on this Mac cannot choose one." : "There is no teaser: no short moment stood out for one.") }
        var pieces = EditPlanner.joined(opening, EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: rhythm, leaveCuts: job.options.leaveCuts))
        guard pieces.contains(where: { $0.isOn && !$0.isOpening }) else { throw CaptionError("Nothing would be left of these clips, so no project was made.") }
        // Somebody has thrown a bad take away. Final Cut would refuse the project over what is switched off in it. With the drive away
        // everything is gone, and nothing is left out for that.
        let gone = Set(Set(pieces.map(\.recording)).filter { !FileManager.default.fileExists(atPath: job.files[$0].path) })
        if !gone.isEmpty, !pieces.contains(where: { $0.isOn && gone.contains($0.recording) }) {
            pieces.removeAll { gone.contains($0.recording) }
            complain("What went of \(Self.listed(gone.sorted().map { shoot.recordings[$0].name }).replacingOccurrences(of: "the files? of ", with: "", options: .regularExpression)) is not in the timeline, because \(gone.count == 1 ? "its file is" : "their files are") not there any more.")
        }

        // The library's address goes without a slash at its end. With one it is a folder's, and Apple says that Final Cut then uses a
        // library of its standard name in there, and makes one when there is none.
        let library = URL(fileURLWithPath: job.home.library.path, isDirectory: false)
        var project = EditProject(name: job.name, event: job.home.event, library: library, shoot: shoot, pieces: pieces, files: job.files)
        if !opening.isEmpty {
            project.dissolve = project.longestDissolve(Int((0.75 * shoot.fps).rounded()))
            project.card = EditDress.card(in: job.home.library)
        }
        Self.label(&project, phrases: phrases, decision: decision)
        (project.look, project.hasTitle) = (CaptionStyle.saved, job.hasTitle)
        if !job.hasTitle, job.options.captions || (project.card == nil && !opening.isEmpty) {
            complain("The title “SF Outline” is not installed, so the video has \(job.options.captions ? "no captions" : "no “COMING UP...” over the teaser"). Run the installer again to get it.")
        } else if let font = project.look.font, !CaptionFonts.installed(font), job.options.captions {
            complain("“\(font)” is not on this Mac, so the captions have their standard font.")
        }
        if job.options.captions, job.hasTitle {
            var words = [Int: [SpokenWord]]()
            for index in sounds.keys { words[index] = heard[shoot.recordings[index].asset.identifier]?.spoken }
            project.captions = EditCaptions.captions(for: pieces, phrases: phrases, sounds: sounds, words: words, fps: shoot.fps)
        }
        // Two things that take a minute each and have nothing to do with each other.
        enum Part { case sounds([Int: EditProject.Sound], unread: Int), captions([EditCaption], remark: String?) }
        let bare = project, toRead = mind == .own ? 0 : project.captions.count, reading = "\(agent.title) is checking \(MixReport.count(toRead, "caption"))…"
        try await withThrowingTaskGroup(of: Part.self) { group in
            var isReading = toRead > 0
            if job.options.balance { group.addTask { let (sounds, unread) = try await balance(bare, levels: job.options.levels); return .sounds(sounds, unread: unread) } } else if isReading { say(reading) }
            if isReading { group.addTask { let (captions, remark) = try await proofread(bare, transcript: text, agent: agent, savedIn: folder); return .captions(captions, remark: remark) } }
            for try await part in group {
                switch part {
                case .sounds(let sounds, let unread):
                    project.sounds = sounds
                    if !sounds.isEmpty { notes.append(String(format: "Voices balanced to %g dB, nothing over %g dB.", job.options.levels.speech, job.options.levels.limit)) }
                    if unread > 0 { complain("The sound of \(MixReport.count(unread, "piece")) could not be measured, so the volume there is as it was. Balance Project Audio can try again.") }
                    if isReading { say(reading) }
                case .captions(let captions, let remark):
                    isReading = false
                    project.captions = captions
                    if let remark { complain(remark) }
                }
            }
        }
        // The last thing, because it parts pieces that belong together, and they are to stay equally loud.
        let hidden = Self.hidden(project, heard: heard)
        if !hidden.isEmpty { project.tone = EditDress.tone(in: job.home.library) }
        project.bleep(hidden)
        // Fonts are looked up for it, and the list of them belongs to the main thread. It takes a few hundredths of a second, with
        // 8,000 captions too.
        let whole = project, document = await Self.onMain { whole.document() }
        // One with a mistake stays here. The cut is not lost over it: the report still says what goes and what stays.
        var mistake: String?
        do { try EditLibrary.check(document, against: job.form) } catch { mistake = error.localizedDescription }
        let report = EditReport(project: job.project, name: job.name, event: job.home.event, style: style, mind: thought.mind, shoot: shoot, phrases: phrases, decision: decision, pieces: project.pieces, leaveCuts: job.options.leaveCuts, notes: notes, looked: looked)
        return Result(project: project, report: report, document: document, mistake: mistake, hasTrouble: hasTrouble)
    }

    /// Whether a question that failed after some seconds is worth a second try. A slip of the network is over a moment later, and
    /// a plan that is used up is not back. With a long think ahead it is worth it for longer.
    static func asksAgain(after error: Error, _ seconds: Double, effort: EditJudge.Effort = .standard) -> Bool {
        let worth = effort.patience / 3
        guard let trouble = error as? EditJudge.Trouble else { return seconds < worth }
        // Without a network Claude Code has tried for three minutes by itself.
        return !trouble.isLasting && seconds < (trouble.kind == .offline ? 60 : worth)
    }

    /// Asks for what stays, and once more when that can help.
    private func decide(_ agent: EditJudge.Agent, guide: String, transcript: EditTranscript, text: String) async throws -> EditDecision {
        guard agent.mind != .own else {
            say("deciding what stays…")
            var decision = try EditModel.decision(transcript.phrases, recordings: transcript.recordings)
            decision.retakes = EditTakes.retakes(transcript.phrases, decision, once: [])
            decision.nameOnce(transcript.phrases)
            return decision
        }
        let last = transcript.phrases.last?.id ?? 0, began = ProcessInfo.processInfo.systemUptime
        func asked() async throws -> EditDecision {
            try await saying({ Self.reading(agent, for: $0) }) { try await EditJudge.ask(agent, guide: guide, transcript: text, upTo: last) }
        }
        do { return try await asked() } catch {
            try Task.checkCancellation()
            var why = error
            if Self.asksAgain(after: error, ProcessInfo.processInfo.systemUptime - began, effort: agent.effort) {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                do { return try await asked() } catch {
                    try Task.checkCancellation()
                    why = error
                }
            }
            throw CaptionError("\(Self.brief(why.localizedDescription)) What was heard is kept: choose \(EditStyle.command) again to ask once more.")
        }
    }

    /// Which step a message is about: what comes before its first number. The rest changes all along. The name of a model has a number in it
    /// too, so of somebody who does something only that counts.
    static func step(_ message: String) -> String {
        String(message[(message.range(of: " is ")?.lowerBound ?? message.startIndex)...].prefix { !$0.isNumber && $0 != "," && $0 != "…" })
    }

    /// What is said while the answer is on its way. At the standard effort it took between half a minute and two minutes.
    static func reading(_ agent: EditJudge.Agent, for seconds: Double) -> String {
        "\(agent.title) is " + (seconds < 170 + 2 * agent.effort.extra ? "reading what was said. \(wait(agent.effort))…" : "taking longer than usual to read what was said…")
    }

    /// How long the answer takes, in words.
    static func wait(_ effort: EditJudge.Effort) -> String {
        effort.extra == 0 ? "This takes a minute or two" : "At \(effort.title.lowercased()) effort this can take \(MixReport.count(Int((effort.extra / 60 + 2).rounded()), "minute")) or more"
    }

    /// The first sentence or so of what went wrong. A tool's own words can go on for lines, and a message on the screen has one.
    static func brief(_ text: String, longest: Int = 90) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let short = line.count > longest ? line.prefix(longest).trimmingCharacters(in: .whitespaces) + "…" : line
        return short.last.map { ".!?…".contains($0) } ?? true ? short : short + "."
    }

    /// Has the captions read over by whoever decided on the cut. When that fails they stay as they were heard: a wrong word is
    /// no reason to lose an edit.
    private func proofread(_ project: EditProject, transcript: String, agent: EditJudge.Agent, savedIn folder: URL?) async throws -> (captions: [EditCaption], remark: String?) {
        let captions = project.captions
        guard !captions.isEmpty, agent.mind != .own else { return (captions, nil) }
        let (lines, places) = Self.asked(project)
        // Only an explicit match opts a whole edit into a longer review. Never change who receives an edit.
        let full = CaptionReviewer.saved.agent == agent
        var proof = EditReviews.Proof(in: folder, agent: agent, fullEffort: full, transcript: transcript)
        var fixes = [Int: String](), pending = [Int](), remark: String?
        for (index, line) in lines.enumerated() {
            if let text = proof.correction(line) {
                if !text.isEmpty { fixes[index] = text }
            } else { pending.append(index) }
        }
        try Task.checkCancellation()
        if !pending.isEmpty {
            do {
                let reply = try await EditJudge.proofread(agent, pending.map { lines[$0] }, transcript: transcript, fullEffort: full, within: full ? 900 : 240)
                try Task.checkCancellation()
                for (slot, index) in pending.enumerated() {
                    fixes[index] = reply[slot]
                    proof.record(lines[index], correction: reply[slot])
                }
                if let folder {
                    do { try proof.save(in: folder) } catch {
                        remark = "The corrections are in this project, but could not be saved with the picks. Making another project may use another caption review."
                    }
                }
            } catch {
                try Task.checkCancellation()
                remark = pending.count == lines.count
                    ? "\(agent.title) could not read the captions over, so they are as they were heard."
                    : "\(agent.title) could not check the new captions. Earlier corrections were kept."
            }
        }
        return (zip(captions, places).map { caption, line in
            guard let text = fixes[line] else { return caption }
            var caption = caption
            caption.text = EditCaptions.quoted(text, inOpening: project.pieces[caption.piece].isOpening, replacing: caption.text)
            return caption
        }, remark)
    }

    /// The lines somebody is asked to read over, and which of them each caption is.
    ///
    /// The same words stand in the teaser and in their place, and are asked about once. But a teaser can end in the middle of a sentence, and
    /// its caption with it. That one is a line of its own, or it would get the words of the whole sentence. The number of its words tells,
    /// because the words themselves differ by the stars.
    static func asked(_ project: EditProject) -> (lines: [EditJudge.Line], places: [Int]) {
        struct Place: Hashable { var recording: Int, first: Int, words: Int }
        var lines = [EditJudge.Line](), known = [Place: Int](), places = [Int](repeating: 0, count: project.captions.count)
        func isOpening(_ caption: EditCaption) -> Bool { project.pieces[caption.piece].isOpening }
        // The teaser's last, because words are starred there that are not elsewhere.
        for (index, caption) in project.captions.enumerated().filter({ !isOpening($0.element) }) + project.captions.enumerated().filter({ isOpening($0.element) }) {
            let place = Place(recording: project.pieces[caption.piece].recording, first: caption.first, words: caption.text.split(whereSeparator: \.isWhitespace).count)
            if known[place] == nil {
                known[place] = lines.count
                lines.append(.init(recording: place.recording, second: Double(caption.first) / project.shoot.fps, text: String(caption.text.dropFirst().dropLast())))
            }
            places[index] = known[place]!
        }
        return (lines, places)
    }

    /// Names the pieces that are switched off, and marks the places where something went that is worth a second look: a line that
    /// was said only once, or shots in which nobody speaks.
    static func label(_ project: inout EditProject, phrases: [EditPhrase], decision: EditDecision) {
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func words(_ ids: [Int], _ longest: Int) -> String {
            let all = ids.compactMap { known[$0]?.text }.joined(separator: " ").split(separator: " ")
            return all.prefix(longest).joined(separator: " ") + (all.count > longest ? "…" : "")
        }
        for (index, piece) in project.pieces.enumerated() where !piece.isOn {
            let said = words(piece.phrases, 7)
            project.titles[index] = "CUT · \(said.isEmpty ? "no words" : said)"
        }
        // What is not in the timeline any more, by its place in the footage. A line that is there switched off has its words on the
        // clip, and only the reason on a marker.
        var gone = [(recording: Int, frame: Double, text: String)]()
        for cut in decision.once {
            guard let first = EditReport.said(cut, known).first else { continue }
            let start = project.shoot.place(of: first.stretch.start, in: first.recording)
            if let place = project.pieces.firstIndex(where: { !$0.isOn && $0.phrases.contains(first.id) }) {
                // Where the line begins and not the clip, which can have ten seconds of other lines before it.
                if !cut.why.isEmpty { project.marks.append(.init(piece: place, frame: Int(start.rounded()), text: cut.why)) }
            } else { gone.append((first.recording, start, "Cut: “\(words(cut.ids, 14))”" + (cut.why.isEmpty ? "" : " – \(cut.why)"))) }
        }
        /// The piece that comes after such a place. The marker stands at its beginning.
        func next(_ recording: Int, _ frame: Double) -> Int? { project.pieces.firstIndex { !$0.isOpening && $0.spot >= EditPiece.Spot(recording: recording, frame: frame) } }
        // The shots the report names, unless they are there switched off. Thirty of them can come in a row, and with a marker for each the
        // last one would stand a second further on, over the next line. So those with one place have one marker.
        let shots = EditReport.wordless(project.shoot, phrases, project.pieces, dropped: decision.dropped).named.filter { shot in !project.pieces.contains(where: shot.isIn) }
        for row in Dictionary(grouping: shots, by: { next($0.recording, Double($0.first)) }).values {
            let names = row.prefix(20).map { EditReport.named($0, project.shoot) } + (row.count > 20 ? ["and \(row.count - 20) more"] : [])
            gone.append((row[0].recording, Double(row[0].first), "Cut: \(row.count == 1 ? "a shot" : "\(row.count) shots") in which nobody speaks – \(names.joined(separator: "; "))"))
        }
        guard let last = project.pieces.indices.last else { return }
        // In the order it was shot. What was at the end has no piece after it, and stands on the last frames of the video.
        gone.sort { ($0.recording, $0.frame) < ($1.recording, $1.frame) }
        for (index, item) in gone.enumerated() {
            let place = next(item.recording, item.frame)
            project.marks.append(.init(piece: place ?? last, frame: place.map { project.pieces[$0].first } ?? project.pieces[last].end - gone.count + index, text: item.text))
        }
    }

    /// The words that get a tone, by piece.
    static func hidden(_ project: EditProject, heard: [String: EditHearing]) -> [Int: [EditStretch]] {
        var spoken = [Int: [SpokenWord]](), out = [Int: [EditStretch]]()
        for (index, piece) in project.pieces.enumerated() {
            let recording = project.shoot.recordings[piece.recording]
            guard !recording.isMute else { continue }
            let words = spoken[piece.recording] ?? heard[recording.asset.identifier]?.spoken.filter { EditBleep.hides($0.text, inOpening: true) } ?? []
            spoken[piece.recording] = words
            func place(_ second: Double) -> Double { project.shoot.place(of: second, in: piece.recording) }
            let found = EditBleep.stretches(words.filter { place($0.end) > Double(piece.first) && place($0.start) < Double(piece.end) }, inOpening: piece.isOpening)
            if !found.isEmpty { out[index] = found }
        }
        return out
    }

    /// Loudness and volume for every piece, worked out as Balance Project Audio does it, so that nothing is left to set in
    /// Final Cut afterwards. `unread` is how many pieces could not be measured.
    private func balance(_ project: EditProject, levels wanted: BalanceLevels) async throws -> (sounds: [Int: EditProject.Sound], unread: Int) {
        let shoot = project.shoot, fps = shoot.fps
        var clips = [MixClip](), jobs = [(id: String, url: URL, start: Double, duration: Double)]()
        for (index, piece) in project.pieces.enumerated() where !shoot.recordings[piece.recording].isMute {
            let recording = shoot.recordings[piece.recording]
            var clip = MixClip(id: String(index), name: recording.name, row: .main, start: 0, frames: piece.frames)
            clip.media = recording.media
            clip.sourceStart = max(0, (Double(piece.first) - shoot.place(of: 0, in: piece.recording)) / fps)
            clip.role = recording.role
            clips.append(clip)
            jobs.append((clip.id, project.files[piece.recording], clip.sourceStart, Double(piece.frames) / fps))
        }
        let (measured, unread) = try await levels(of: jobs)
        let sounds = LoudnessPlanner.settings(for: clips, levels: measured, frameSeconds: 1 / fps, wanted: wanted).reduce(into: [Int: EditProject.Sound]()) { sounds, setting in
            if let index = Int(setting.key) { sounds[index] = .init(volume: setting.value.volume, loudness: setting.value.amount, uniformity: setting.value.uniformity) }
        }
        return (sounds, unread)
    }

    /// The levels of pieces by their identifiers, four read at a time, and how many could not be read.
    ///
    /// The system's reader can stand still for good. On macOS 27.2 one read in some hundred thousand did not come back, and after
    /// it none in the same program. A finished cut is not lost over that: when nothing has come for a minute, the rest is left.
    private func levels(of pieces: [(id: String, url: URL, start: Double, duration: Double)]) async throws -> (levels: [String: ClipLevels], unread: Int) {
        say("measuring the voices…")
        let tracks: [URL: LevelMeter.Tracks], measure = measure
        do { tracks = try await Self.within(standstill * 5) { try await LevelMeter.tracks(in: pieces.map { ($0.url, $0.start, $0.duration) }) } } catch is Standstill {
            Self.later(stands)
            return ([:], pieces.count)
        }
        let (readings, said) = AsyncStream.makeStream(of: (String, LevelMeter.Reading).self), taken = OSAllocatedUnfairLock(initialState: 0)
        // Tasks of their own. A group would wait for one that stands still.
        let readers = (0..<4).map { _ in
            Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    let next = taken.withLock { next in defer { next += 1 }; return next }
                    guard next < pieces.count else { return }
                    let piece = pieces[next]
                    said.yield((piece.id, await measure(piece.url, piece.start, piece.duration, tracks[piece.url])))
                }
            }
        }
        defer { for reader in readers { reader.cancel() } }
        var measured = [String: ClipLevels](), finished = 0, unread = 0, coming = readings.makeAsyncIterator()
        while finished < pieces.count {
            // The clock stands still while the Mac sleeps. Sound that is read, or waits behind what another command reads, has a clock
            // of its own (`SoundReader`).
            let limit = Task { [standstill] in
                repeat { try await Task.sleep(for: .seconds(standstill), clock: .suspending) } while SoundReader.underWay > 0
                said.finish()
            }
            defer { limit.cancel() }
            guard let (id, reading) = await coming.next() else { break }
            switch reading {
            case .measured(let levels): measured[id] = levels
            case .nothing: break
            case .unreadable: unread += 1
            }
            finished += 1
            if finished % 100 == 0 { say("measuring the voices, \(finished) of \(pieces.count) pieces…") }
        }
        // Nothing comes either when the edit is stopped.
        try Task.checkCancellation()
        if finished < pieces.count {
            unread += pieces.count - finished
            Self.later(stands)
        }
        return (measured, unread)
    }
}
