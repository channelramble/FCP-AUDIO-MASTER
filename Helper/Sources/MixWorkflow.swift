import AppKit

/// Balances the audio of the open project: speech to one level, music under it, quiet clips lifted where there are real words.
@MainActor
struct AudioBalance {
    var status: (String) -> Void = { _ in }
    /// Called once, just before the first change to a clip. A run stopped before that has changed nothing.
    var began: () -> Void = {}
    /// When set, the balancer only measures and plans. It writes its report here and changes nothing.
    var rehearsal: URL?
    var targets = MixTargets()
    var language = UserDefaults.standard.string(forKey: "language") ?? "en-US"
    /// When set, the balancer refuses to work on any project but this one. Used when testing.
    var onlyProject: String?
    /// What this run may change: the voices, or the music. Never both.
    var scope = BalanceScope.voices
    /// The two levels a voices balance works to, from the screen it starts with.
    var levels = BalanceLevels()

    /// The open timeline, checked against `onlyProject` in the same step that reads it.
    func openProject() throws -> FinalCut {
        let fcp = try FinalCut()
        guard !fcp.projectName.isEmpty else { throw CaptionError("Open the project you want to balance, then try again.") }
        if let onlyProject, fcp.projectName != onlyProject {
            throw CaptionError("Final Cut is showing “\(fcp.projectName)”, not “\(onlyProject)”. Nothing was changed.")
        }
        return fcp
    }

    // MARK: Measuring

    /// The levels of every clip with sound, by clip identifier, and the names of the clips that have none because their
    /// media was not found (`offline`) or was there and could not be read (`unreadable`).
    func measure(_ timeline: MixTimeline, editor: pid_t) async throws -> (levels: [String: ClipLevels], offline: [String], unreadable: [String]) {
        var urls = [String: URL?]()
        var jobs = [(id: String, name: String, url: URL, start: Double, duration: Double)]()
        var offline = Set<String>(), unreadable = Set<String>()
        // Clips there was something to measure of, and how many of them were heard, be it only silence.
        var wanted = 0, heard = 0
        for clip in timeline.clips where clip.hasAudio {
            // A clip with a speed change is measured where it really plays. Until 3.4.2 it was measured at a place its clock
            // seemed to name: past the end of the file, or at the file's opening seconds.
            guard let media = clip.media, let stretch = clip.recorded(timeline.frameSeconds) else { continue }
            // Clips cut from one file share one lookup. A file with nothing to tell it by is looked up on its own.
            let key = clip.mediaKey ?? clip.id
            wanted += 1
            if urls[key] == nil { urls[key] = .some(media.url(editor: editor)) }
            guard let url = urls[key] ?? nil else { offline.insert(clip.name); continue }
            jobs.append((clip.id, clip.name, url, stretch.start, stretch.seconds))
        }
        let tracks = try await LevelMeter.tracks(in: jobs.map { ($0.url, $0.start, $0.duration) })
        var levels = [String: ClipLevels]()
        var finished = 0
        try await withThrowingTaskGroup(of: (String, String, LevelMeter.Reading).self) { group in
            var next = 0
            func add() {
                let job = jobs[next], which = tracks[job.url]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    return (job.id, job.name, await LevelMeter.read(job.url, from: job.start, duration: job.duration, tracks: which))
                }
            }
            for _ in 0..<min(8, jobs.count) { add() }
            for try await (id, name, reading) in group {
                switch reading {
                case .measured(let measured): levels[id] = measured; heard += 1
                case .nothing: heard += 1
                case .unreadable: unreadable.insert(name)
                }
                finished += 1
                if finished % 25 == 0 { status("Balancing audio: measured \(finished) of \(jobs.count) clips…") }
                if next < jobs.count { add() }
            }
        }
        // A run stopped meanwhile leaves files unread too. It ends as stopped, not with a word about the drive.
        try Task.checkCancellation()
        try SoundReader.check()
        // With not one clip heard, nothing is known about the project. Until 3.4.2 the run went on, took every clip for
        // silent and ended with "Audio already balanced. Nothing changed."
        guard wanted == 0 || heard > 0 else {
            throw CaptionError("Could not read the sound of any clip in this project, so nothing was changed. Check that the drive with the footage is connected, and that FCP Audio Master may open its folder: System Settings › Privacy & Security › Files & Folders.")
        }
        return (levels, offline.sorted(), unreadable.sorted())
    }

    /// Marks the sound files that are someone talking. Without this a voice-over would be set as low as music.
    /// One that could be talking and cannot be listened to is marked as that (`MixClip.unheard`) and left alone. Until 3.4.2
    /// it was taken for music, and turned far down, without a word: on a new Mac with no network, for one.
    func findNarration(in timeline: inout MixTimeline, levels: [String: ClipLevels], editor: pid_t) async throws {
        var listened = Set<String>()
        for index in timeline.clips.indices {
            let clip = timeline.clips[index]
            let seconds = Double(clip.frames) * timeline.frameSeconds
            guard let stretch = clip.recorded(timeline.frameSeconds) else { timeline.clips[index].narration = MixPlanner.markedAsVoice(clip); continue }
            // A sound file with Loudness or Voice Isolation on is a voice by the editor's own hand: no need to listen.
            if MixPlanner.markedAsVoice(clip) { timeline.clips[index].narration = true; continue }
            guard let measured = levels[clip.id], MixPlanner.mightBeNarration(clip, levels: measured, seconds: seconds),
                  let url = clip.media?.url(editor: editor) else { continue }
            try Task.checkCancellation()
            status("Balancing audio: listening to “\(clip.name)”…")
            // Half a minute is enough to tell talking from music.
            let from = stretch.start, length = min(stretch.seconds, 30)
            let heard: [SpokenWord]
            do {
                heard = try await Transcriber.words(in: url, from: from, to: from + length, language: language)
            } catch {
                // A run that was stopped stops here. One file that cannot be listened to does not stop it.
                try Task.checkCancellation()
                try SoundReader.check()
                timeline.clips[index].unheard = error.localizedDescription
                continue
            }
            let inside = CaptionBuilder.words(heard, from: from, to: from + length)
            let confidence = inside.isEmpty ? 0 : inside.map(\.confidence).reduce(0, +) / Double(inside.count)
            timeline.clips[index].narration = MixPlanner.isNarration(words: inside.count, confidence: confidence, seconds: length)
            if let key = clip.mediaKey { listened.insert(key) }
        }
        // One file is one thing: when any piece of it is narration, every piece is, however short.
        let spoken = Set(timeline.clips.filter(\.narration).compactMap(\.mediaKey))
        for index in timeline.clips.indices where timeline.clips[index].audioOnly && timeline.clips[index].role != "music" {
            if let key = timeline.clips[index].mediaKey, spoken.contains(key) { timeline.clips[index].narration = true }
        }
        // The same goes for a file no piece of which could be listened to: every piece is left alone. Where one piece was
        // heard, or carries a voice enhancement, that settles it for the file.
        var unheard = [String: String]()
        for clip in timeline.clips { if let key = clip.mediaKey, let why = clip.unheard, !listened.contains(key), !spoken.contains(key) { unheard[key] = why } }
        for index in timeline.clips.indices where timeline.clips[index].audioOnly && timeline.clips[index].role != "music" {
            if let key = timeline.clips[index].mediaKey { timeline.clips[index].unheard = unheard[key] }
        }
    }

    private func decide(_ timeline: MixTimeline, _ levels: [String: ClipLevels], _ targets: MixTargets) -> [MixDecision] {
        MixPlanner.decideAll(timeline.clips, levels: levels, frameSeconds: timeline.frameSeconds, targets: targets)
    }

    /// The older way of balancing voices, from before 3.0: Loudness switched off, a volume for each clip, volume keyframes
    /// inside uneven clips and Gain effects. `defaults write … classicBalance -bool true` brings it back.
    private var classic: Bool { UserDefaults.standard.bool(forKey: "classicBalance") }

    /// Finds the clips with quiet parts and loud parts and gives each part a volume of its own.
    /// Every stretch of such a clip is measured as if it had been cut out as a clip.
    private func planRides(_ decisions: inout [MixDecision], timeline: MixTimeline, editor: pid_t) async throws {
        guard UserDefaults.standard.object(forKey: "evenOutClips") == nil || UserDefaults.standard.bool(forKey: "evenOutClips") else {
            // Switched off: a clip the balancer evened out on an earlier run goes back to one volume for the whole clip.
            for index in decisions.indices where decisions[index].clip.ridden {
                var flat = decisions[index].clip
                flat.keyframed = false
                flat.curve = nil
                flat.volume = 0
                let seconds = Double(flat.frames) * timeline.frameSeconds
                let volume = MixPlanner.decide(flat, levels: decisions[index].levels, seconds: seconds, targets: targets).volumeAfter
                decisions[index].rides = [Ride(start: 0, end: seconds, volume: volume)]
                decisions[index].rideIsNew = true
            }
            return
        }
        var jobs = [(clip: Int, stretch: Int, url: URL, start: Double, duration: Double, tracks: LevelMeter.Tracks?)]()
        var stretches = [Int: [Stretch]]()
        for (index, decision) in decisions.enumerated() {
            let clip = decision.clip
            guard decision.kind == .speech, let measured = decision.levels, !clip.retimed, !clip.keyframed || clip.ridden,
                  Double(clip.frames) * timeline.frameSeconds >= 3, let url = clip.media?.url(editor: editor), let begins = clip.recorded(timeline.frameSeconds)?.start else { continue }
            let found = RidePlanner.stretches(windows: measured.windows, loud: measured.loud, floor: measured.floor)
            guard found.count > 1 else { continue }
            // Found in the file's seconds, and set in the timeline's.
            stretches[index] = found.map { Stretch(start: $0.start / clip.fitted.pace, end: $0.end / clip.fitted.pace) }
            for (number, stretch) in found.enumerated() { jobs.append((index, number, url, begins + stretch.start, stretch.seconds, measured.tracks)) }
        }
        guard !jobs.isEmpty else { return }
        status("Balancing audio: measuring the parts of \(MixReport.count(stretches.count, "clip"))…")
        var levels = [Int: [ClipLevels?]]()
        for (index, found) in stretches { levels[index] = [ClipLevels?](repeating: nil, count: found.count) }
        try await withThrowingTaskGroup(of: (Int, Int, ClipLevels?).self) { group in
            var next = 0
            func add() {
                let job = jobs[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    return (job.clip, job.stretch, await LevelMeter.levels(of: job.url, from: job.start, duration: job.duration, tracks: job.tracks))
                }
            }
            for _ in 0..<min(8, jobs.count) { add() }
            for try await (clip, stretch, measured) in group {
                levels[clip]?[stretch] = measured
                if next < jobs.count { add() }
            }
        }
        try Task.checkCancellation()
        try SoundReader.check()
        for (index, found) in stretches {
            if let ridden = MixPlanner.ride(decisions[index], stretches: found, levels: levels[index] ?? [], targets: targets) { decisions[index] = ridden }
        }
    }

    func target(_ clip: MixClip, _ value: Int) -> ClipTarget {
        ClipTarget(id: clip.id, name: clip.name, start: clip.start - clip.startPad, frames: clip.frames, value: value)
    }

    /// Whether a clip is still as it was when the plan was made. Where it stands may have changed: a clip that only moved is fine.
    nonisolated static func same(_ clip: MixClip, _ planned: MixClip) -> Bool {
        abs(clip.frames - planned.frames) <= 1 && abs(clip.sourceStart - planned.sourceStart) < 0.01 && alike(clip, planned)
    }

    /// Whether two clips play the same recording with the same settings, as the pieces of a clip that was cut do.
    nonisolated static func alike(_ clip: MixClip, _ other: MixClip) -> Bool {
        func near(_ a: Double?, _ b: Double?) -> Bool { a.map { abs($0 - (b ?? -999)) < 0.01 } ?? (b == nil) }
        let line = clip.curve?.points ?? [], before = other.curve?.points ?? []
        return clip.mediaKey == other.mediaKey && clip.keyframed == other.keyframed && near(clip.volume, other.volume)
            && line.count == before.count && zip(line, before).allSatisfy { near($0.time, $1.time) && near($0.level, $1.level) }
            && near(clip.gain, other.gain) && clip.loudness == other.loudness && near(clip.loudnessAmount, other.loudnessAmount) && near(clip.loudnessUniformity, other.loudnessUniformity)
    }

    /// Whether a clip that was not to be changed can have its new volume from the run all the same. The driver tells clips
    /// apart by name and place and goes by whole decibels. So a clip it took for another has that one's name, and moved the
    /// way that one was to go and no further, by whole decibels or to one of Final Cut's limits. A clip of any other name
    /// can have got a single step at most, when the editor selected it at that very moment. `targets` are the clips just
    /// tried, with the steps each was to go.
    nonisolated static func hit(_ clip: MixClip, was: Double, by targets: [ClipTarget]) -> Bool {
        let way = clip.volume - was, moved = abs(way)
        guard abs(moved - moved.rounded()) < 0.1 || clip.volume > 11.9 || clip.volume < -95.9 else { return false }
        let same = targets.filter { ($0.value > 0) == (way > 0) }
        return moved < 1.1 ? !same.isEmpty : same.contains { $0.name == clip.name && moved < Double(abs($0.value)) + 1.1 }
    }

    // MARK: Running

    /// Reads the timeline when it is known which clips were there before. Between Select All and Copy a click of the editor's
    /// counts too, and the copy then holds the clicked clip alone, as if all the others had been deleted. So a copy with half
    /// of the known clips or fewer, or one that is no timeline, is taken once more, and the fuller one counts. Until 3.4.2 a
    /// run went on with that one clip, left the others half done and said at the end that it had balanced one.
    static func reading(_ fcp: FinalCut, had known: Set<String>) async throws -> (timeline: MixTimeline, data: Data) {
        let copied = try await MixDriver.copyTimeline(fcp)
        let first = try? MixTimeline(clipboard: copied)
        if let first, isWhole(first, had: known) { return (first, copied) }
        let again = try await MixDriver.copyTimeline(fcp)
        let second = try MixTimeline(clipboard: again)
        if let first, first.clips.count > second.clips.count { return (first, copied) }
        return (second, again)
    }

    nonisolated static func isWhole(_ timeline: MixTimeline, had known: Set<String>) -> Bool {
        known.isEmpty || timeline.clips.filter { known.contains($0.id) }.count * 2 > known.count
    }

    /// What the screen says at the end of a run: how many clips were balanced, how many could not be, and how many this
    /// command left alone, with the reasons. Until 3.4.2 a run in which every change failed said "already balanced".
    /// `added` are the clips that came in while it was at work: nobody has measured those. `reported` is whether the report
    /// could be written.
    nonisolated static func closing(_ scope: BalanceScope, changed: Int, missed: Int, alone: [String], added: Int = 0, reported: Bool = true) -> String {
        let clip = scope == .music ? "music clip" : "clip"
        if missed == 0, alone.isEmpty, added == 0 {
            return changed == 0 ? "\(scope == .music ? "Music" : "Audio") already balanced. Nothing changed."
                : "Balanced \(MixReport.count(changed, clip)). " + (reported ? "Report is in Movies › Audio Balance Reports" : MixReport.unsaved)
        }
        // Without one clip done, the ones that failed come first. Some of them can have got part of their change.
        var rest = missed == 0 ? [] : [changed == 0 ? "\(MixReport.count(missed, clip)) could not be balanced" : "\(missed) could not be reached"]
        if !alone.isEmpty { rest.append("\(alone.count) left alone (\(Set(alone).sorted().joined(separator: ", ")))") }
        if added > 0 { rest.append("\(added) came in meanwhile (choose the command again)") }
        let first = changed > 0 ? "Balanced \(MixReport.count(changed, clip)). " : missed > 0 ? "" : scope == .music ? "No music was changed. " : "No clip was changed. "
        return first + rest.joined(separator: ", ") + (reported ? ", see the report." : ". " + MixReport.unsaved)
    }

    /// What the screen says when a run or an Undo was stopped. `begun` is whether it had started to change clips: reading
    /// and listening come first and take most of the time, and until 3.4.2 a run stopped then said that the changes made
    /// so far are kept.
    nonisolated static func stopped(undoing: Bool, begun: Bool) -> String {
        guard begun else { return "Stopped. No clip was changed." }
        return undoing ? "Undo stopped partway. Choose Services › Undo Audio Balance again to finish it."
                       : "Stopped. Changes made so far are kept. Services › Undo Audio Balance puts them back."
    }

    /// Opens a report beside Final Cut, which keeps the focus, unless the `openReport` setting is switched off.
    static func open(_ report: URL?) {
        guard let report, UserDefaults.standard.object(forKey: "openReport") == nil || UserDefaults.standard.bool(forKey: "openReport") else { return }
        let open = NSWorkspace.OpenConfiguration()
        open.activates = false
        NSWorkspace.shared.open(report, configuration: open, completionHandler: nil)
    }

    /// Why a clip that this command is for was left alone, in a word or two for the screen. Nil for every other clip.
    /// `songs` are the recordings that play as music somewhere in the timeline: a short piece of one is music too.
    nonisolated static func leftAlone(_ decision: MixDecision, scope: BalanceScope, seconds: Double, songs: Set<String>, offline: [String], unreadable: [String] = []) -> String? {
        let clip = decision.clip
        if clip.nested { return "clips inside a clip" }
        guard clip.hasAudio, !clip.muted else { return nil }
        // It could be someone talking, so it is as much the voices' concern as the music's.
        if clip.unheard != nil { return "could not be listened to" }
        if scope == .music {
            guard clip.role == "music" || (clip.audioOnly && !clip.narration && (seconds >= MixPlanner.shortestMusic || clip.mediaKey.map(songs.contains) == true)) else { return nil }
        } else {
            // Without its recording a sound file could be anything. A clip with a picture is taken for someone talking.
            guard decision.levels.map({ LoudnessPlanner.isDialogue(clip, levels: $0, seconds: seconds) }) ?? (!clip.audioOnly && clip.role != "music") else { return nil }
        }
        if decision.levels == nil { return offline.contains(clip.name) ? "missing file" : unreadable.contains(clip.name) ? "unreadable file" : decision.note == MixPlanner.unfollowed ? "speed change" : nil }
        guard decision.kind == .skipped else { return nil }
        return clip.keyframed ? "keyframes" : clip.retimed ? "speed change" : clip.loudness ? "Loudness on" : "could not be listened to"
    }

    func run() async throws -> String {
        let fcp = try openProject()
        let loan = ClipboardLoan.shared.begin()
        defer { ClipboardLoan.shared.end(loan) }
        let editor = fcp.process.processIdentifier
        let selection = fcp.selected

        status("Balancing audio: reading “\(fcp.projectName)”…")
        // A rehearsal hands the keyboard back to whatever had it, since reading the timeline takes it.
        let focused = rehearsal == nil ? nil : fcp.application.element("AXFocusedUIElement")
        // Volume keyframes the balancer made on an earlier run are its own to replace. Anyone else's are left alone.
        var earlier = MixUndoRecord.load(project: fcp.projectName)
        let first = try await Self.reading(fcp, had: earlier?.known ?? [])
        let copied = first.data
        if let focused { _ = focused.set("AXFocused", kCFBooleanTrue) }
        var timeline = first.timeline
        guard !timeline.clips.isEmpty else { throw CaptionError("This timeline has no clips with sound.") }
        let measuredIDs = Set(timeline.clips.map(\.id))
        // A piece cut since from a clip on record goes on record itself, with what that clip had before the first run.
        earlier?.adopt(timeline.clips, frameSeconds: timeline.frameSeconds)
        for index in timeline.clips.indices where timeline.clips[index].keyframed {
            let clip = timeline.clips[index]
            // The clip the balancer evened out, or a piece cut from it since: the same file, inside the stretch it covered.
            timeline.clips[index].ridden = earlier?.ride(for: clip.id, media: clip.mediaKey, sourceStart: clip.sourceStart, seconds: Double(clip.frames) * timeline.frameSeconds, curve: clip.curve) != nil
        }
        let measured = try await measure(timeline, editor: editor)
        try await findNarration(in: &timeline, levels: measured.levels, editor: editor)
        var targets = targets
        if !classic {
            // Voices are balanced with Final Cut's Loudness, so a clip that has Loudness on is not one to keep away from.
            targets.keepLoudness = false
            // Music is set against the speech as it plays now, with whatever Loudness and volume each clip has, and
            // keeps the distance under it that the levels were tuned to. A music level set by hand stands as it is.
            if scope == .music, UserDefaults.standard.object(forKey: "musicLevel") == nil,
               let played = LoudnessPlanner.speechLevel(timeline.clips, levels: measured.levels, frameSeconds: timeline.frameSeconds) {
                let under = targets.speech - targets.music
                targets.speech = played
                targets.music = played - under
            }
        }
        var decisions = decide(timeline, measured.levels, targets)
        if scope == .voices {
            if classic { try await planRides(&decisions, timeline: timeline, editor: editor) }
            else { decisions = LoudnessPlanner.plan(decisions, frameSeconds: timeline.frameSeconds, wanted: levels) }
        }
        // Voices and music are separate commands. What this one does not cover is measured and named, never changed.
        decisions = MixPlanner.limit(decisions, to: scope)
        var original = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if let rehearsal {
            // Timecodes in the report match Final Cut's when enough clips are in view to tell where the project starts.
            let viewer = try? MixDriver(fcp: fcp, rate: timeline.rate, totalFrames: timeline.totalFrames)
            viewer?.known = timeline.clips.map { target($0, 0) }
            viewer?.peekOrigin(with: timeline.clips.map { target($0, 0) })
            let text = MixReport.text(project: fcp.projectName, timeline: MixTimeline.keepingOrder(timeline), decisions: decisions, gains: [:], offline: measured.offline, unreadable: measured.unreadable,
                                      notes: ["Rehearsal only. Nothing in the project was changed."], targets: targets, origin: viewer?.origin ?? 0, dropFrame: viewer?.dropFrame ?? false, scope: scope, wanted: levels)
            try FileManager.default.createDirectory(at: rehearsal, withIntermediateDirectories: true)
            try text.write(to: rehearsal.appendingPathComponent(scope == .music ? "music-balance-plan.txt" : "audio-balance-plan.txt"), atomically: true, encoding: .utf8)
            // For checking the balancer's work: every clip's measurements, and the timeline itself for Tools/Plan.swift.
            try MixReport.table(decisions).write(to: rehearsal.appendingPathComponent("clips.tsv"), atomically: true, encoding: .utf8)
            try copied.write(to: rehearsal.appendingPathComponent("timeline.archive"))
            let changes = decisions.filter { $0.change != 0 || $0.loudnessOff || $0.rideIsNew || $0.loudnessNew || $0.gainOff }.count
            return "Rehearsed: \(changes) of \(MixReport.count(decisions.count, "clip")) would change"
        }

        var notes = [String]()
        let wanted = decisions.filter { $0.change != 0 || $0.loudnessOff || $0.rideIsNew || $0.loudnessNew || $0.gainOff }
        let driver = try MixDriver(fcp: fcp, rate: timeline.rate, totalFrames: timeline.totalFrames)
        driver.progress = status
        driver.known = timeline.clips.map { target($0, 0) }
        var undo = MixUndoRecord(project: fcp.projectName, date: Date(), entries: [])
        // Balancing the same project again keeps the first run's record, so Undo still returns to how the project started.
        if let earlier { (undo.entries, undo.seen) = (earlier.entries, earlier.seen) }
        let frameSeconds = timeline.frameSeconds
        // The clips as the last reading found them. The editor may work on while a run is under way, and a clip is picked
        // out by its name and its place, so every target is made from where the clip stands now. Until 3.4.2 the places of
        // the first reading were used to the end: after a clip was deleted, each one behind it got its neighbour's setting.
        var standing = original
        /// What the driver was sent to do since that reading, and the clips that got what was meant for others (`MixErrand`).
        var sent = MixErrands(), strays = Set<String>()
        /// The entry each clip had before this run put it on record. Nil inside when it had none.
        var recorded = [String: MixUndoEntry?]()
        /// Clips whose volume could not be set, with the steps that are missing.
        var unreached = [ClipTarget]()
        /// Those of clips with nothing of this run: it never got to them, or a later reading found them as they were, because what
        /// was meant for them went to another clip or nowhere. A clip that carries something of its plan all the same stays on
        /// record.
        func untouched() -> [String: MixUndoEntry?] {
            let unseen = Set(sent.begun(by: driver).map(\.id))
            return recorded.filter { id, _ in
                guard !strays.contains(id), !unseen.contains(id) else { return false }
                guard let clip = standing[id], let entry = undo.entries.first(where: { $0.id == id }) else { return !driver.begun.contains(id) }
                return driver.begun.contains(id) ? entry.unchanged(clip) : !entry.given(to: clip, volume: !unreached.contains { $0.id == id })
            }
        }
        func remember(_ id: String, gain: Double? = nil) {
            guard let clip = original[id] else { return }
            if recorded[id] == nil { recorded.updateValue(undo.entries.first { $0.id == id }, forKey: id) }
            // What the clip has and what it is about to get, for a piece that is cut from it later. A run can be stopped
            // at any moment, and until it has ended the clip may carry either.
            defer {
                if let index = undo.entries.firstIndex(where: { $0.id == id }), let decision = decisions.first(where: { $0.clip.id == id }) {
                    undo.entries[index].mark(clip, frameSeconds: frameSeconds, [MixState(clip), MixState(decision, gain: gain)])
                }
            }
            // An entry Reduce Project Echo made holds the clip's volume and Loudness only in passing. The balance
            // records them afresh, as they are now, and keeps what the entry says about Voice Isolation.
            var echo: MixUndoEntry?
            if let index = undo.entries.firstIndex(where: { $0.id == id }) {
                // The editor's own keyframes are gone since the first run. No balance has set a volume here yet, so the one
                // there is now is the editor's, and is what Undo has to give back.
                if undo.entries[index].keyed == true, !clip.keyframed { (undo.entries[index].volume, undo.entries[index].keyed) = (clip.volume, nil) }
                guard undo.entries[index].echoOnly == true else { return }
                echo = undo.entries.remove(at: index)
            }
            defer {
                if let echo, let index = undo.entries.firstIndex(where: { $0.id == id }) {
                    undo.entries[index].takeIsolation(from: echo)
                }
            }
            // A piece cut from a clip the balancer evened out carries that clip's keyframes. What Undo must give it
            // back is what the clip had before any of this, which the clip's own entry holds.
            if clip.keyframed, let parent = undo.ride(for: id, media: clip.mediaKey, sourceStart: clip.sourceStart, seconds: Double(clip.frames) * frameSeconds, curve: clip.curve) {
                undo.entries.append(MixUndoEntry(id: id, name: clip.name, volume: parent.volume, gain: parent.gain, loudness: parent.loudness))
            } else {
                var entry = MixUndoEntry(id: id, name: clip.name, volume: clip.volume, gain: clip.gain, loudness: clip.loudness,
                                         amount: clip.loudnessAmount, uniformity: clip.loudnessUniformity)
                if clip.keyframed { entry.keyed = true }
                undo.entries.append(entry)
            }
        }
        /// Notes that the balancer is about to give a clip volume keyframes, so Undo knows to take them off again.
        /// `fresh` collects the clips noted here for the first time, to take the note back if the line never arrives.
        var fresh = Set<String>()
        func rememberRide(_ id: String) {
            remember(id)
            guard let clip = original[id], let index = undo.entries.firstIndex(where: { $0.id == id }) else { return }
            if undo.entries[index].rides != true { fresh.insert(id) }
            undo.entries[index].rides = true
            undo.entries[index].media = clip.mediaKey
            undo.entries[index].sourceStart = clip.sourceStart
            undo.entries[index].sourceSeconds = Double(clip.frames) * frameSeconds
        }
        /// A volume line as the record holds it: time and level in turn.
        func points(_ line: VolumeCurve) -> [Double] { line.points.flatMap { [$0.time, $0.level] } }
        /// The clip has one flat volume again and no keyframes of the balancer's: any it gets from now on are the editor's.
        func forgetRide(_ id: String) {
            guard let index = undo.entries.firstIndex(where: { $0.id == id }) else { return }
            undo.entries[index].rides = nil
            undo.entries[index].media = nil
            undo.entries[index].sourceStart = nil
            undo.entries[index].sourceSeconds = nil
            undo.entries[index].line = nil
        }
        // Without a saved record there is no Undo, so a record that cannot be written stops the run before it changes anything more.
        func save() throws {
            guard undo.save() else { throw CaptionError("Could not save the undo record, so the run stopped. Changes made so far are kept.") }
        }
        var ready = false
        func look() async throws {
            let last = timeline.clips
            timeline = try await Self.reading(fcp, had: Set(standing.keys)).timeline
            standing = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            driver.known = timeline.clips.map { target($0, 0) }
            driver.totalFrames = max(timeline.totalFrames, 1)
            // Clips that are on record only because the plan names them have had nothing from this run yet, and so has a piece
            // that is cut from one now: it gets no entry from there.
            let idle = Set(recorded.filter { id, was in was == nil && !driver.begun.contains(id) && !strays.contains(id) }.keys)
            let aside = undo.entries.filter { idle.contains($0.id) }
            undo.entries.removeAll { idle.contains($0.id) }
            strays.formUnion(undo.adopt(timeline.clips, frameSeconds: frameSeconds, underway: ready, sent: sent.begun(by: driver), since: last))
            let there = Set(undo.entries.map(\.id))
            undo.entries += aside.filter { !there.contains($0.id) }
            sent.clear(driver)
            // A clip that was deleted meanwhile is no longer part of the plan, and nothing that failed.
            decisions.removeAll { standing[$0.clip.id] == nil }
        }
        func aim(_ id: String, _ value: Int = 0) -> ClipTarget? { standing[id].map { target($0, value) } }
        /// Goes before the first change, whichever that is. Measuring took a while: the plan stands only if the editor is
        /// still on this project and the clips it changes are as they were.
        func begin() async throws {
            guard !ready else { return }
            status("Balancing audio: reading “\(fcp.projectName)” again…")
            let plan = decisions.filter { $0.change != 0 || $0.loudnessOff || $0.rideIsNew || $0.loudnessNew || $0.gainOff || $0.shortfall > 1 || !$0.quiet.isEmpty }.map(\.clip)
            try await look()
            // A first copy that held only a part of the timeline (`reading`) shows now, by all the clips that are new.
            guard measuredIDs.count * 2 > standing.count, plan.allSatisfy({ clip in standing[clip.id].map { Self.same($0, clip) } ?? false }) else {
                throw CaptionError("The timeline was edited while the balance was reading it, so nothing was changed. Choose the command again.")
            }
            // A clip the plan does not change may have another volume by now, and keeps it.
            for index in decisions.indices {
                guard let clip = standing[decisions[index].clip.id] else { continue }
                (decisions[index].clip.start, decisions[index].clip.startPad, decisions[index].clip.volume) = (clip.start, clip.startPad, clip.volume)
            }
            original = standing
            undo.see(timeline.clips, frameSeconds: frameSeconds)
            try driver.checkProject()
            ready = true
        }
        /// Goes before every step that changes clips. The copy of the project and lining the view up come before it, and a
        /// run stopped there has changed nothing.
        var touched = false
        func touch() { if !touched { touched = true; began() } }

        var result = ""
        /// Clips that did not get everything they were to get.
        var unset = Set<String>()
        do {
            if !wanted.isEmpty {
                // Keep a copy of the project as it was, next to it in the same event.
                try await begin()
                if UserDefaults.standard.object(forKey: "balanceSnapshot") == nil || UserDefaults.standard.bool(forKey: "balanceSnapshot") {
                    await driver.closeInspector()
                    _ = fcp.area.set("AXFocused", kCFBooleanTrue)
                    if (try? await fcp.choose(["Edit", "Snapshot Project"])) != nil {
                        notes.append("A snapshot of the project as it was is in the same event.")
                        try await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                }
                try await driver.zoom(toPointsPerFrame: 0.5)
                try await driver.calibrate(with: wanted.compactMap { aim($0.clip.id) })

                let loud = decisions.filter(\.loudnessOff)
                if !loud.isEmpty {
                    for decision in loud { remember(decision.clip.id) }
                    try save()
                    touch()
                    let there = loud.compactMap { aim($0.clip.id) }
                    sent.send(there.map { MixErrand($0, loudness: -1) }, by: driver)
                    // `testLoudnessFails` stands in for a Loudness check box that cannot be reached, to test what follows.
                    let off = UserDefaults.standard.bool(forKey: "testLoudnessFails") ? [] : try await driver.switchLoudness(there, on: false)
                    if off.count < loud.count {
                        // With Loudness still on, the clip plays louder than it measured. Raising it on top of that would overshoot.
                        let stuck = loud.filter { !off.contains($0.clip.id) }
                        unset.formUnion(stuck.map(\.clip.id))
                        let names = stuck.prefix(5).map(\.clip.name).joined(separator: ", ") + (stuck.count > 5 ? " and \(stuck.count - 5) more" : "")
                        notes.append("Loudness could not be switched off on \(MixReport.count(stuck.count, "clip")), so \(stuck.count == 1 ? "its" : "their") volume was left alone: \(names). Switch Loudness off in the Audio inspector and balance again.")
                        for index in decisions.indices where decisions[index].loudnessOff && !off.contains(decisions[index].clip.id) {
                            decisions[index].change = 0
                            decisions[index].shortfall = 0
                            decisions[index].loudnessOff = false
                            decisions[index].rides = []
                            decisions[index].rideIsNew = false
                            decisions[index].stretchOffsets = []
                            decisions[index].quiet = []
                            decisions[index].note = "Loudness could not be switched off, left as it is"
                        }
                    }
                }

                // Volume: a sweep for most clips, then one at a time for any it missed, checking against a fresh reading each round.
                var remaining = decisions.compactMap { $0.change != 0 ? aim($0.clip.id, $0.change) : nil }
                for target in remaining { remember(target.id) }
                try save()
                let planned = Set(remaining.map(\.id))
                for round in 0..<3 where !remaining.isEmpty {
                    let tried = remaining, before = standing
                    touch()
                    sent.send(remaining.map { MixErrand($0, steps: $0.value) }, by: driver)
                    if round == 0 {
                        _ = try await driver.sweepVolume(remaining)
                    } else {
                        // A clip found off its goal here may be one the plan never meant to touch. It goes on record first.
                        for target in remaining { remember(target.id) }
                        try save()
                        // Closer in each round, so even clips a few frames long can be picked out.
                        try await driver.zoom(toPointsPerFrame: round == 1 ? 2 : 4)
                        _ = try await driver.visitVolume(remaining)
                    }
                    status("Balancing audio: checking…")
                    try await look()
                    remaining = []
                    for index in decisions.indices {
                        guard let clip = standing[decisions[index].clip.id], !clip.keyframed else { continue }
                        // A clip that is not in the plan and has another volume now has it from the editor, unless it can have
                        // been hit by mistake. Until 3.4.2 it was put back either way: music that was turned down by hand
                        // during a voices balance came up again.
                        if !planned.contains(clip.id), let was = before[clip.id]?.volume, abs(clip.volume - was) > 0.05, !Self.hit(clip, was: was, by: tried) {
                            decisions[index].clip.volume = clip.volume
                        }
                        let left = Int((decisions[index].volumeAfter - clip.volume).rounded())
                        if left != 0 { remaining.append(target(clip, left)) }
                    }
                }
                unreached = remaining
                if !remaining.isEmpty { notes.append("\(remaining.count) clips could not be reached and did not get their full change: " + remaining.prefix(6).map(\.name).joined(separator: ", ")) }
            }
            unset.formUnion(unreached.map(\.id))
            // The report says what happened, so a change a clip did not get is taken off its line.
            for missed in unreached {
                guard let index = decisions.firstIndex(where: { $0.clip.id == missed.id }) else { continue }
                decisions[index].change -= missed.value
                if decisions[index].note.isEmpty { decisions[index].note = "could not be selected in the timeline" }
            }

            // Quiet clips already at Final Cut's limit: add gain where speech recognition hears real words.
            var gains = [String: Int]()
            let quiet = decisions.filter { $0.shortfall > 1 }
            for (index, decision) in quiet.enumerated() {
                try Task.checkCancellation()
                status("Balancing audio: listening for words, clip \(index + 1) of \(quiet.count)…")
                guard let url = decision.clip.media?.url(editor: editor), let recorded = decision.clip.recorded(timeline.frameSeconds) else { continue }
                let seconds = Double(decision.clip.frames) * timeline.frameSeconds
                let from = recorded.start, to = from + recorded.seconds
                guard let heard = try? await Transcriber.words(in: url, from: from, to: to, language: language) else { continue }
                let inside = CaptionBuilder.words(heard, from: from, to: to)
                let confidence = inside.isEmpty ? 0 : inside.map(\.confidence).reduce(0, +) / Double(inside.count)
                let amount = MixPlanner.gain(for: decision, words: inside.count, confidence: confidence, seconds: seconds, targets: targets)
                if amount > 0 { gains[decision.clip.id] = amount }
            }
            // Quiet stretches inside clips that are evened out. Clip volume stops at +12 dB, so one Gain effect lifts
            // the whole clip, and its volume line comes down by as much everywhere else.
            var baseline = [String: MixDecision]()
            for index in decisions.indices where !decisions[index].quiet.isEmpty {
                let decision = decisions[index]
                guard let url = decision.clip.media?.url(editor: editor), let recorded = decision.clip.recorded(timeline.frameSeconds) else { continue }
                let pace = decision.clip.fitted.pace
                var extra = [Int: Int]()
                for item in decision.quiet {
                    try Task.checkCancellation()
                    status("Balancing audio: listening for words in “\(decision.clip.name)”…")
                    let from = recorded.start + item.stretch.start * pace, to = from + item.stretch.seconds * pace
                    guard let heard = try? await Transcriber.words(in: url, from: from, to: to, language: language) else { continue }
                    let inside = CaptionBuilder.words(heard, from: from, to: to)
                    let confidence = inside.isEmpty ? 0 : inside.map(\.confidence).reduce(0, +) / Double(inside.count)
                    let amount = MixPlanner.gain(for: item, in: decision.clip, words: inside.count, confidence: confidence, targets: targets)
                    // A decibel is not worth an effect on the clip.
                    if amount >= 2 { extra[item.index] = amount }
                }
                guard !extra.isEmpty, let lifted = MixPlanner.ride(decision, stretches: decision.stretches, levels: decision.stretchLevels, targets: targets, extra: extra),
                      lifted.gain > 0 else { continue }
                baseline[decision.clip.id] = decision
                decisions[index] = lifted
                gains[decision.clip.id] = lifted.gain
            }
            // The volumes are set by now, and stay. Nothing was heard of the rest, and that is not the same as hearing no words.
            if SoundReader.isStuck, !quiet.isEmpty || decisions.contains(where: { !$0.quiet.isEmpty }) {
                notes.append("macOS stopped handing out sound, so not every quiet clip could be listened to and lifted with a Gain effect. Choose the command again.")
            }
            /// Puts a clip's plan back to the one without a Gain effect.
            func withoutLift(_ id: String) {
                guard let plain = baseline[id], let index = decisions.firstIndex(where: { $0.clip.id == id }) else { return }
                decisions[index] = plain
                baseline[id] = nil
            }
            // A Gain effect from an earlier version, on a clip that Loudness now levels, is set to zero.
            for decision in decisions where decision.gainOff { gains[decision.clip.id] = -Int((decision.clip.gain ?? 0).rounded()) }
            // The older way can have nothing to change up to here.
            if !gains.isEmpty { try await begin() }
            // Without the Gain effect to hand, nothing is lifted: better a quiet stretch than a line lowered for a lift that never comes.
            if gains.keys.contains(where: { original[$0]?.gain == nil }) {
                try await driver.zoom(toPointsPerFrame: 0.5)
                if !(try await driver.hasGainEffect()) {
                    for id in Array(baseline.keys) { withoutLift(id) }
                    unset.formUnion(gains.keys)
                    gains = [:]
                    notes.append("The Gain effect was not listed in the Effects browser, so no extra gain was added. Show All Video & Audio in the Effects browser and run it again.")
                }
            }

            // Clips with quiet parts and loud parts: each gets one volume line that moves between its parts.
            let riding = decisions.filter(\.rideIsNew)
            if !riding.isEmpty {
                for decision in riding { rememberRide(decision.clip.id) }
                try save()
                try await driver.zoom(toPointsPerFrame: 0.5)
                try await driver.calibrate(with: riding.compactMap { aim($0.clip.id) })
                let lines = riding.compactMap { decision in aim(decision.clip.id).map { ($0, RidePlanner.curve(decision.rides, origin: decision.clip.curveOrigin)) } }
                // The line itself goes on record: later, a clip that still carries it has the balancer's keyframes. Until the
                // new line is seen on the clip, the one it may still carry stays on record with it. Until 3.4.2 a run stopped
                // here left the old line on the clip and nothing on record that knew it.
                for (clip, line) in lines {
                    guard let index = undo.entries.firstIndex(where: { $0.id == clip.id }) else { continue }
                    // An entry of version 2.5.0 holds no line, and takes any on the clip for its own. That stays so.
                    if undo.entries[index].line != nil || fresh.contains(clip.id) { undo.entries[index].line = (undo.entries[index].line ?? []) + points(line) }
                }
                try save()
                touch()
                sent.send(lines.map(MixErrand.init(line:)), by: driver)
                var applied = try await driver.applyVolumes(lines)
                // Closer in for any clip that could not be picked out.
                let missed = lines.filter { !applied.contains($0.0.id) }
                if !missed.isEmpty {
                    try await driver.zoom(toPointsPerFrame: 2)
                    applied.formUnion(try await driver.applyVolumes(missed))
                }
                // Read the timeline again and keep only the lines that are really there.
                status("Balancing audio: checking…")
                try await look()
                let now = standing
                var failed = [String]()
                for index in decisions.indices where decisions[index].rideIsNew {
                    let decision = decisions[index]
                    // Checked just inside both ends of every run as well as in its middle, so a line that arrived shifted cannot pass.
                    let arrived = now[decision.clip.id].map { clip in
                        clip.keyframed == (decision.rides.count > 1) && decision.rides.allSatisfy { ride in
                            let inset = min(0.05, (ride.end - ride.start) / 4)
                            return [ride.start + inset, (ride.start + ride.end) / 2, ride.end - inset].allSatisfy { abs(clip.volume(at: $0) - ride.volume) <= 0.3 }
                        }
                    } ?? false
                    // One flat volume that arrived: the clip is no longer the balancer's to treat as evened out.
                    if arrived, decision.rides.count == 1 { forgetRide(decision.clip.id) }
                    else if arrived, let entry = undo.entries.firstIndex(where: { $0.id == decision.clip.id }) {
                        undo.entries[entry].line = points(RidePlanner.curve(decision.rides, origin: decision.clip.curveOrigin))
                    }
                    if !arrived {
                        if fresh.contains(decision.clip.id) { forgetRide(decision.clip.id) }
                        failed.append(decision.clip.name)
                        unset.insert(decision.clip.id)
                        decisions[index].rides = []
                        decisions[index].rideIsNew = false
                        decisions[index].stretchOffsets = []
                        decisions[index].note = "has a quiet part and a loud part, but its volume line could not be set"
                    }
                }
                // A clip whose lowered line did not arrive must not get the Gain effect meant to go with it.
                for decision in decisions where decision.rides.isEmpty && baseline[decision.clip.id] != nil {
                    gains[decision.clip.id] = nil
                    baseline[decision.clip.id] = nil
                }
                if !failed.isEmpty {
                    notes.append("\(MixReport.count(failed.count, "clip")) could not be evened out inside and \(failed.count == 1 ? "keeps" : "keep") one volume: " + failed.prefix(6).joined(separator: ", "))
                    // A line that arrived wrong must not stay, and neither must the one step up that gives an untouched
                    // clip its volume line. Such a clip gets the one volume it had back.
                    let spoiled = decisions.filter { decision in
                        guard decision.note.hasSuffix("its volume line could not be set"), let before = original[decision.clip.id], !before.keyframed,
                              let clip = now[decision.clip.id] else { return false }
                        return clip.keyframed || abs(clip.volume - before.volume) > 0.3
                    }
                    if !spoiled.isEmpty {
                        let lines = spoiled.compactMap { decision in aim(decision.clip.id).map { ($0, VolumeCurve(level: decision.clip.volume)) } }
                        sent.send(lines.map(MixErrand.init(line:)), by: driver)
                        _ = try await driver.applyVolumes(lines)
                        try await look()
                    }
                }
            }
            // Loudness, clip by clip through the Audio inspector, then read back from the timeline. What did not arrive
            // is tried again closer in.
            var dial = decisions.filter { $0.loudnessNew && $0.loudness != nil }
            if !dial.isEmpty {
                for decision in dial {
                    remember(decision.clip.id)
                    guard let index = undo.entries.firstIndex(where: { $0.id == decision.clip.id }) else { continue }
                    // A 2.x balance only switched Loudness off, and its entry says no more than that it was on. The Amount
                    // and Uniformity are still on the clip then, and this is the last moment to note them down.
                    if undo.entries[index].dialled != true, undo.entries[index].loudness, undo.entries[index].amount == nil {
                        undo.entries[index].amount = decision.clip.loudnessAmount
                        undo.entries[index].uniformity = decision.clip.loudnessUniformity
                    }
                    undo.entries[index].dialled = true
                }
                try save()
                for round in 0..<3 where !dial.isEmpty {
                    try await driver.zoom(toPointsPerFrame: round == 0 ? 0.5 : round == 1 ? 2 : 4)
                    if round == 0 { try await driver.calibrate(with: dial.compactMap { aim($0.clip.id) }) }
                    touch()
                    let targets = dial.compactMap { decision in
                        aim(decision.clip.id).map { MixDriver.LoudnessTarget(clip: $0, on: true, amount: Double(decision.loudness!.amount), uniformity: Double(decision.loudness!.uniformity),
                                                                             shows: standing[decision.clip.id]?.loudnessAmount) }
                    }.sorted { $0.clip.start < $1.clip.start }
                    sent.send(targets.map { MixErrand($0.clip, loudness: $0.amount, uniformity: $0.uniformity) }, by: driver)
                    _ = try await driver.setLoudness(targets)
                    status("Balancing audio: checking…")
                    try await look()
                    dial = dial.filter { decision in
                        // Deleted meanwhile: there is nothing left to set.
                        guard let clip = standing[decision.clip.id] else { return false }
                        guard let setting = decision.loudness, clip.loudness, let amount = clip.loudnessAmount, let uniformity = clip.loudnessUniformity else { return true }
                        return abs(amount - Double(setting.amount)) > 1 || uniformity < 99
                    }
                }
                if !dial.isEmpty {
                    notes.append("Loudness could not be set on \(MixReport.count(dial.count, "clip")): " + dial.prefix(6).map(\.clip.name).joined(separator: ", ") + ". Run the balance again to try \(dial.count == 1 ? "it" : "them").")
                    unset.formUnion(dial.map(\.clip.id))
                    for missed in dial {
                        guard let index = decisions.firstIndex(where: { $0.clip.id == missed.clip.id }) else { continue }
                        decisions[index].loudnessNew = false
                        decisions[index].note = "Loudness could not be set"
                    }
                }
            }
            if !gains.isEmpty {
                // The effect's amount is set as a whole, so add what a clip's Gain effect already holds.
                let list = gains.compactMap { id, amount in standing[id].map { target($0, amount + Int(($0.gain ?? 0).rounded())) } }.sorted { $0.start < $1.start }
                let alreadyThere = Set(standing.values.filter { $0.gain != nil }.map(\.id))
                for item in list { remember(item.id, gain: Double(item.value)) }
                try save()
                try await driver.zoom(toPointsPerFrame: 0.5)
                try await driver.calibrate(with: list)
                touch()
                sent.send(list.map { MixErrand($0, gain: Double($0.value)) }, by: driver)
                if let applied = try await driver.applyGain(list, existing: alreadyThere) {
                    for id in gains.keys where !applied.contains(id) { gains[id] = nil; unset.insert(id) }
                    if applied.count < list.count { notes.append("Gain could not be added to \(list.count - applied.count) clips.") }
                } else {
                    unset.formUnion(gains.keys)
                    gains = [:]
                    notes.append("The Gain effect was not listed in the Effects browser, so no extra gain was added. Show All Video & Audio in the Effects browser and run it again.")
                }
            }
            if !gains.isEmpty {
                // Read the timeline once more and keep only the gain that is really there.
                status("Balancing audio: checking…")
                try await look()
                gains = gains.filter { standing[$0.key] != nil }
                var missing = 0
                for (id, amount) in gains {
                    let wantedTotal = Double(amount) + (original[id]?.gain ?? 0)
                    if let clip = standing[id], abs((clip.gain ?? 0) - wantedTotal) > 0.6 { gains[id] = nil; unset.insert(id); missing += 1 }
                }
                if missing > 0 { notes.append("Gain did not take on \(missing) clips.") }
            }
            // A clip whose line was lowered for a Gain effect that then did not take: back to the line without it.
            let stranded = baseline.keys.filter { gains[$0] == nil }
            if !stranded.isEmpty {
                var lines = [(ClipTarget, VolumeCurve)]()
                for id in stranded {
                    guard let plain = baseline[id], let index = decisions.firstIndex(where: { $0.clip.id == id }) else { continue }
                    decisions[index] = plain
                    decisions[index].rideIsNew = true
                    let line = RidePlanner.curve(plain.rides, origin: plain.clip.curveOrigin)
                    if let there = aim(id) { lines.append((there, line)) }
                    if let entry = undo.entries.firstIndex(where: { $0.id == id }) { undo.entries[entry].line = (undo.entries[entry].line ?? []) + points(line) }
                }
                try save()
                sent.send(lines.map(MixErrand.init(line:)), by: driver)
                _ = try await driver.applyVolumes(lines)
                try await look()
            }
            // With nothing to change nothing was read a second time either. In a project with no record yet, a first copy that
            // held only the clip the editor clicked at that moment would then pass for the whole timeline.
            if !ready, earlier == nil {
                let all = try await Self.reading(fcp, had: []).timeline.clips
                guard measuredIDs.count * 2 > all.count else { throw CaptionError("The timeline was edited while the balance was reading it, so nothing was changed. Choose the command again.") }
            }
            for index in decisions.indices { decisions[index].gain = gains[decisions[index].clip.id] ?? 0 }
            undo.close(untouched: untouched())
            undo.settle(timeline.clips, frameSeconds: frameSeconds, balanced: true)
            undo.store()

            // Clips changed by this run. The undo record can hold more, from earlier runs.
            let changed = decisions.filter { $0.change != 0 || $0.gain != 0 || $0.loudnessOff || $0.rideIsNew || $0.loudnessNew }.count
            // Clips the editor put in meanwhile. A piece cut from a clip that had everything by then has it too. Talk counts for
            // the music as well: its level is taken from all the talk there is.
            let done = timeline.clips.filter { measuredIDs.contains($0.id) }
            let added = timeline.clips.filter { clip in !measuredIDs.contains(clip.id) && clip.hasAudio && !clip.muted && !done.contains { Self.alike(clip, $0) } }
            if !added.isEmpty { notes.append("\(MixReport.count(added.count, "clip")) came in while the balance was at work and \(added.count == 1 ? "was" : "were") not looked at: " + added.prefix(6).map(\.name).joined(separator: ", ") + ". Choose the command again.") }
            let text = MixReport.text(project: fcp.projectName, timeline: MixTimeline.keepingOrder(timeline), decisions: decisions, gains: gains, offline: measured.offline, unreadable: measured.unreadable, notes: notes, targets: targets,
                                      origin: driver.origin ?? 0, dropFrame: driver.dropFrame, scope: scope, wanted: levels)
            let report = MixReport.save(text, project: fcp.projectName, kind: scope == .music ? "music" : "")
            Self.open(report)
            let songs = Set(decisions.filter { $0.kind == .music }.compactMap(\.clip.mediaKey))
            let alone = decisions.compactMap { Self.leftAlone($0, scope: scope, seconds: Double($0.clip.frames) * frameSeconds, songs: songs, offline: measured.offline, unreadable: measured.unreadable) }
            // A clip that got only part of its change is counted with the ones that could not be reached.
            let partly = decisions.filter { unset.contains($0.clip.id) && ($0.change != 0 || $0.gain != 0 || $0.loudnessOff || $0.rideIsNew || $0.loudnessNew) }.count
            result = Self.closing(scope, changed: changed - partly, missed: decisions.filter { unset.contains($0.clip.id) }.count, alone: alone, added: added.count, reported: report != nil)
        } catch {
            undo.close(untouched: untouched(), inHand: driver.inHand)
            if ready { undo.leave(sent.begun(by: driver), clips: timeline.clips, frameSeconds: frameSeconds) }
            undo.store()
            await driver.restoreView(selecting: selection)
            throw error
        }
        await driver.restoreView(selecting: selection)
        return result
    }

    // MARK: Undoing

    /// Puts back the volume, Gain amount and Loudness setting of every clip the last run changed.
    func undo() async throws -> String {
        let fcp = try openProject()
        guard var record = MixUndoRecord.load(project: fcp.projectName), !record.entries.isEmpty else {
            let others = MixUndoRecord.projects()
            throw CaptionError(others.isEmpty ? "There is no audio balance to undo."
                                              : "“\(fcp.projectName)” has no audio balance to undo. Open the balanced project first: \(others.joined(separator: ", ")).")
        }
        let loan = ClipboardLoan.shared.begin()
        defer { ClipboardLoan.shared.end(loan) }
        let selection = fcp.selected
        status("Undoing audio balance: reading “\(fcp.projectName)”…")
        var timeline = try await Self.reading(fcp, had: record.known).timeline
        let driver = try MixDriver(fcp: fcp, rate: timeline.rate, totalFrames: timeline.totalFrames)
        driver.known = timeline.clips.map { target($0, 0) }
        driver.progress = { status($0.replacingOccurrences(of: "Balancing audio", with: "Undoing audio balance").replacingOccurrences(of: "Reducing echo", with: "Undoing audio balance")) }
        // A clip may have been cut since it was changed. The pieces go on record too, and each goes back to what the clip
        // had. That is written down before anything is changed: put back in part, a piece could not be told any more.
        record.adopt(timeline.clips, frameSeconds: timeline.frameSeconds)
        // Any other clip that is here now is none, whatever it looks like while the clips around it are being put back.
        record.see(timeline.clips, frameSeconds: timeline.frameSeconds)
        var before = Dictionary(record.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        /// What the driver was sent to do since the last reading (`MixErrand`).
        var sent = MixErrands()
        /// Takes in a new reading. The editor may work on while Undo is under way: see `look` in `run`. A clip that got what was
        /// meant for another one goes on record, and is put back with the rest.
        func look() async throws {
            let last = timeline.clips
            timeline = try await Self.reading(fcp, had: Set(last.map(\.id))).timeline
            driver.known = timeline.clips.map { target($0, 0) }
            driver.totalFrames = max(timeline.totalFrames, 1)
            record.adopt(timeline.clips, frameSeconds: timeline.frameSeconds, underway: true, sent: sent.begun(by: driver), since: last)
            sent.clear(driver)
            before = Dictionary(record.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        var ready = false
        func begin() { if !ready { ready = true; began() } }
        // Volume keyframes the balancer made are its own to take off, and the clip gets the flat volume it had.
        func flatVolume(_ clip: MixClip) -> Double? {
            guard clip.keyframed else { return nil }
            let seconds = Double(clip.frames) * timeline.frameSeconds
            // An entry Reduce Project Echo made says nothing about volume: such a clip counts as having none.
            guard let entry = before[clip.id] else { return nil }
            guard entry.echoOnly != true else {
                // A piece of a clip that was evened out, if it lies inside that clip and still carries its line.
                return record.covering(media: clip.mediaKey, sourceStart: clip.sourceStart, seconds: seconds, curve: clip.curve, besides: clip.id)?.volume
            }
            if entry.rides == true { return entry.wrote(clip.curve) ? entry.volume : nil }
            // An entry without the mark is either a piece that a later run put on record, with the volume of the clip it
            // was cut from, or a clip the editor gave keyframes after it was balanced. Only the first is the balancer's.
            return record.covering(media: clip.mediaKey, sourceStart: clip.sourceStart, seconds: seconds, curve: clip.curve, besides: clip.id) != nil ? entry.volume : nil
        }
        var restored = 0
        var pending = [MixUndoEntry]()
        do {
            /// What the record says about a clip's Voice Isolation, when Reduce Project Echo set it.
            func isolationEntry(_ clip: MixClip) -> MixUndoEntry? { before[clip.id].flatMap { $0.isolated == true ? $0 : nil } }
            let affected = timeline.clips.filter { before[$0.id] != nil }
            guard !affected.isEmpty else { throw CaptionError("None of the balanced clips are in this timeline any more.") }
            try await driver.zoom(toPointsPerFrame: 0.5)
            try await driver.calibrate(with: affected.map { target($0, 0) })

            // What is not as it was before the balance. A volume line of anyone else's is beyond what Undo can restore, but
            // Loudness and Gain are not: until 3.4.2 a clip with one was dropped from the record whatever else was still off.
            func off(_ clip: MixClip) -> Bool {
                if isolationOff(clip) || loudnessOff(clip) || flatVolume(clip) != nil { return true }
                guard let entry = before[clip.id], entry.echoOnly != true else { return false }
                return (!clip.keyframed && entry.keyed != true && abs(clip.volume - entry.volume) > 0.15) || abs((clip.gain ?? 0) - (entry.gain ?? 0)) > 0.6 || (entry.loudness && !clip.loudness)
            }
            /// Voice Isolation that Reduce Project Echo set and that is not as it was before.
            func isolationOff(_ clip: MixClip) -> Bool {
                guard let entry = isolationEntry(clip) else { return false }
                let was = entry.isolation ?? false
                if clip.voiceIsolation != was { return true }
                guard was, let amount = entry.isolationAmount else { return false }
                return abs((clip.isolationAmount ?? -9) - amount) > 1
            }
            /// Loudness that a balance set and that is not as it was before.
            func loudnessOff(_ clip: MixClip) -> Bool {
                guard let entry = before[clip.id], entry.dialled == true else { return false }
                if clip.loudness != entry.loudness { return true }
                guard entry.loudness, let amount = entry.amount, let uniformity = entry.uniformity else { return false }
                return abs((clip.loudnessAmount ?? -9) - amount) > 1 || abs((clip.loudnessUniformity ?? -9) - uniformity) > 1.5
            }
            var needed = Set(affected.filter(off).map(\.id))
            // What a clip may carry from here on, should Undo be stopped on the way and the clip be cut then.
            for clip in affected {
                guard let index = record.entries.firstIndex(where: { $0.id == clip.id }), record.entries[index].echoOnly != true else { continue }
                record.entries[index].mark(clip, frameSeconds: timeline.frameSeconds, [MixState(clip), MixState(record.entries[index], on: clip)])
            }
            _ = record.save()

            let steps = affected.compactMap { clip -> ClipTarget? in
                guard !clip.keyframed, let entry = before[clip.id], entry.echoOnly != true, entry.keyed != true else { return nil }
                let change = Int((entry.volume - clip.volume).rounded())
                return change == 0 ? nil : target(clip, change)
            }
            // Lining the view up took a while. Make sure this is still the project, and that nobody has stopped the Undo.
            try driver.checkProject()
            if !steps.isEmpty { begin() }
            sent.send(steps.map { MixErrand($0, steps: $0.value) }, by: driver)
            _ = try await driver.sweepVolume(steps)
            status("Undoing audio balance: checking…")
            try await look()
            needed.formUnion(timeline.clips.filter(off).map(\.id))
            // Then one clip at a time, closer in on the second try, so even a clip a few frames long can be picked out.
            for points in [2.0, 4.0] {
                // A clip the balancer gave volume keyframes gets its one flat volume back, which takes the keyframes off.
                let flattened = timeline.clips.compactMap { clip -> (ClipTarget, VolumeCurve)? in
                    flatVolume(clip).map { (target(clip, 0), VolumeCurve(level: $0)) }
                }
                // Whole steps cannot restore a value like -23.2, or one that was stopped at +12. Set those exactly.
                let exact = timeline.clips.compactMap { clip -> (ClipTarget, Double)? in
                    guard let entry = before[clip.id], entry.echoOnly != true, entry.keyed != true, !clip.keyframed, abs(entry.volume - clip.volume) > 0.05 else { return nil }
                    return (target(clip, 0), entry.volume)
                }
                let gains = timeline.clips.compactMap { clip -> ClipTarget? in
                    guard let entry = before[clip.id], entry.echoOnly != true, let now = clip.gain, abs(now - (entry.gain ?? 0)) > 0.3 else { return nil }
                    return target(clip, Int((entry.gain ?? 0).rounded()))
                }
                let loud = timeline.clips.filter { before[$0.id]?.loudness == true && !$0.loudness && before[$0.id]?.dialled != true && before[$0.id]?.echoOnly != true }
                // Loudness a balance set goes back to what it was: off, or on with the Amount and Uniformity it had.
                let dialled = timeline.clips.filter(loudnessOff).map { clip -> MixDriver.LoudnessTarget in
                    let entry = before[clip.id]!
                    return MixDriver.LoudnessTarget(clip: target(clip, 0), on: entry.loudness, amount: entry.loudness ? entry.amount : nil, uniformity: entry.loudness ? entry.uniformity : nil, shows: clip.loudnessAmount)
                }
                let isolated = timeline.clips.filter(isolationOff).map { clip -> MixDriver.IsolationTarget in
                    let entry = isolationEntry(clip)!
                    return MixDriver.IsolationTarget(clip: target(clip, 0), on: entry.isolation ?? false, amount: entry.isolation == true ? entry.isolationAmount : nil, shows: clip.isolationAmount)
                }
                if exact.isEmpty && gains.isEmpty && loud.isEmpty && flattened.isEmpty && dialled.isEmpty && isolated.isEmpty { break }
                begin()
                try await driver.zoom(toPointsPerFrame: points)
                if !flattened.isEmpty {
                    sent.send(flattened.map(MixErrand.init(line:)), by: driver)
                    _ = try await driver.applyVolumes(flattened)
                }
                if !exact.isEmpty {
                    sent.send(exact.map { MixErrand($0.0, volume: $0.1) }, by: driver)
                    _ = try await driver.setVolume(exact)
                }
                if !gains.isEmpty {
                    sent.send(gains.map { MixErrand($0, gain: Double($0.value)) }, by: driver)
                    _ = try await driver.applyGain(gains, existing: Set(gains.map(\.id)))
                }
                if !loud.isEmpty {
                    // This ticks the box, and Loudness is what it was when it was switched off.
                    sent.send(loud.map { MixErrand(target($0, 0), loudness: $0.loudnessAmount ?? 0, uniformity: $0.loudnessUniformity) }, by: driver)
                    _ = try await driver.switchLoudness(loud.map { target($0, 0) }, on: true)
                }
                if !dialled.isEmpty {
                    sent.send(dialled.map { MixErrand($0.clip, loudness: $0.on ? $0.amount ?? 0 : -1, uniformity: $0.uniformity) }, by: driver)
                    _ = try await driver.setLoudness(dialled)
                }
                if !isolated.isEmpty {
                    sent.send(isolated.map { MixErrand($0.clip, isolation: $0.on ? $0.amount ?? 0 : -1) }, by: driver)
                    _ = try await driver.setIsolation(isolated)
                }
                // Read the timeline again. Only clips that are really back count.
                status("Undoing audio balance: checking…")
                try await look()
                needed.formUnion(timeline.clips.filter(off).map(\.id))
            }
            // What is still off stays on record for another try.
            let still = timeline.clips.filter(off)
            let stillIDs = Set(still.map(\.id))
            pending = record.entries.filter { stillIDs.contains($0.id) }
            restored = timeline.clips.filter { needed.contains($0.id) && !stillIDs.contains($0.id) }.count
        } catch {
            // Every clip on record was changed by a run, so all of them stay on it for the next try.
            if ready {
                record.close(inHand: driver.inHand)
                record.leave(sent.begun(by: driver), clips: timeline.clips, frameSeconds: timeline.frameSeconds)
                record.store()
            }
            await driver.restoreView(selecting: selection)
            throw error
        }
        await driver.restoreView(selecting: selection)
        // Entries for clips that are not in this timeline are kept: they may belong to another project of the same name.
        let present = Set(timeline.clips.map(\.id))
        var rest = record
        rest.entries = pending + record.entries.filter { entry in !present.contains(entry.id) && !pending.contains { $0.id == entry.id } }
        rest.settle(timeline.clips, frameSeconds: timeline.frameSeconds)
        rest.store()
        guard !pending.isEmpty else { return restored == 0 ? "Every clip was already as it was before the balance." : "Put back \(MixReport.count(restored, "clip"))" }
        let names = pending.map(\.name)
        return "Put back \(MixReport.count(restored, "clip")). \(names.count) could not be reached: \(names.prefix(4).joined(separator: ", ")). Choose Undo Audio Balance again to try those."
    }
}

/// What the driver has been sent to do since the last reading (`MixErrand`), as far as it began on it.
@MainActor
struct MixErrands {
    private var earlier = [MixErrand](), latest = [MixErrand]()

    /// Goes before every call of the driver that changes clips.
    mutating func send(_ errands: [MixErrand], by driver: MixDriver) {
        (earlier, latest) = (begun(by: driver), errands)
        driver.lately = []
    }

    /// The one it has in hand may have got only a part.
    func begun(by driver: MixDriver) -> [MixErrand] {
        earlier + latest.filter { driver.lately.contains($0.id) }.map { errand in
            var errand = errand
            if driver.inHand.contains(errand.id) { errand.halfway = true }
            return errand
        }
    }

    /// Goes after every reading.
    mutating func clear(_ driver: MixDriver) {
        (earlier, latest) = ([], [])
        driver.lately = []
    }
}

extension MixErrand {
    init(_ target: ClipTarget, steps: Int? = nil, volume: Double? = nil, loudness: Double? = nil, uniformity: Double? = nil, isolation: Double? = nil, gain: Double? = nil) {
        self.init(id: target.id, name: target.name, start: target.start, end: target.start + target.frames, steps: steps, volume: volume, loudness: loudness, uniformity: uniformity, isolation: isolation, gain: gain)
    }

    /// A volume line. One with no points is a flat volume.
    init(line: (ClipTarget, VolumeCurve)) { self.init(line.0, volume: line.1.points.isEmpty ? line.1.level : nil) }
}
