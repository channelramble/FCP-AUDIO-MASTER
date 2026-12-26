import AppKit

/// What listening to a project's dialogue recordings found.
struct EchoFinding {
    /// The middle fall 0.15 s after a phrase, in dB. Nil when too few phrase endings were found to say.
    var fall: Double?
    /// Phrase endings the figure rests on.
    var endings = 0
    /// The Voice Isolation Amount that would bring the fall to a dry recording's. Zero when none is needed.
    var suggested = 0
    /// Clips of dialogue the Amount would go on.
    var clips = 0
    /// Recordings that measure dry on their own and are left alone.
    var dry = [String]()

    /// What the recordings were judged to be.
    var verdict = EchoPlanner.Verdict.unknown

    /// One line for the screen.
    var summary: String {
        guard let fall else { return "Too few pauses in the dialogue to measure the room. Pick by ear." }
        let measured = String(format: "Just after a phrase ends the sound is %.0f dB down. In a dry room it is %.0f down.", -fall, -EchoPlanner.dry)
        switch verdict {
        case .background: return String(format: "After a phrase the sound stays %.0f dB down. That is steady background sound, not echo, and Voice Isolation would take the background away with it. Type an Amount only if you want that.", -fall)
        case .dry: return measured + " These recordings do not sound echoey."
        default: return measured
        }
    }
}

/// Takes the room's echo off the dialogue of the open project, with Final Cut's Voice Isolation on every clip of dialogue.
///
/// The user moved (2026-12-19): "it sounds echoy compared to my older setup". Voice Isolation is Apple's Sound
/// Isolation audio unit, a mix of the treated and the untreated sound. How much a recording needs is measured from
/// the way its sound dies away after a phrase (`EchoMeter`), over all the dialogue recordings of the project together.
@MainActor
struct EchoReduction {
    var status: (String) -> Void = { _ in }
    /// Called once, just before the first change to the project. A run stopped before that has changed nothing.
    var began: () -> Void = {}
    /// When set, only measures and plans, writes its report here and changes nothing.
    var rehearsal: URL?
    var onlyProject: String?
    var language = UserDefaults.standard.string(forKey: "language") ?? "en-US"
    /// The Amount to use without asking. Nil asks, with the measured suggestion filled in.
    var amount: Int?
    /// Shows the screen that asks for the Amount. Nil from it means the user cancelled.
    var ask: @MainActor (EchoFinding) async -> Int? = { EchoDialog.ask($0) }

    /// One clip's part in the plan.
    struct Line {
        var clip: MixClip
        /// Why the clip is left alone. Empty when it gets the Amount.
        var note = ""
        var change = false
    }

    /// What the screen says when there was nothing to change. When clips were left alone it says so and why, in a few
    /// words: until 3.4.2 it said that every clip had the Amount already, also when none had.
    nonisolated static func unchanged(_ lines: [Line], amount: Int) -> String {
        if amount == 0 { return "No clip has Voice Isolation from this command. Nothing changed." }
        let left = lines.filter { !$0.note.isEmpty }, there = lines.count - left.count
        if left.isEmpty { return "Every dialogue clip already has Voice Isolation \(amount). Nothing changed." }
        return "Nothing changed. " + (there > 0 ? "\(MixReport.count(there, "clip")) already at \(amount), " : "") + alone(left) + "."
    }

    /// How many clips were left alone, and why: the reason most of them have, without what is particular to one clip.
    private nonisolated static func alone(_ lines: [Line]) -> String {
        let reasons = lines.map { $0.note.replacingOccurrences(of: " (to|at) -?[0-9]+( dB)?|, left .*$", with: "", options: .regularExpression) }
        let most = Dictionary(grouping: reasons, by: { $0 }).values.max { ($0.count, $1[0]) < ($1.count, $0[0]) } ?? [""]
        return "\(MixReport.count(reasons.count, "clip")) left alone\(most.count < reasons.count ? ", most of them" : ""): \(most[0])"
    }

    /// The clips that can be someone talking and that nothing could be heard of, with the reason in the words the balance
    /// uses. They are in no plan. Until 3.4.2 the screen said "every dialogue clip" and "no dialogue" without a word on them.
    nonisolated static func unread(_ clips: [MixClip], levels: [String: ClipLevels], offline: [String], unreadable: [String], frameSeconds: Double) -> [Line] {
        clips.filter { levels[$0.id] == nil && $0.unheard == nil }.compactMap { clip in
            var decision = MixDecision(clip: clip, kind: .skipped)
            if clip.stretch(frameSeconds) == nil { decision.note = MixPlanner.unfollowed }
            return AudioBalance.leftAlone(decision, scope: .voices, seconds: Double(clip.frames) * frameSeconds, songs: [], offline: offline, unreadable: unreadable).map { Line(clip: clip, note: $0) }
        }
    }

    func run() async throws -> String {
        var balance = AudioBalance()
        balance.status = { status($0.replacingOccurrences(of: "Balancing audio", with: "Reducing echo")) }
        balance.onlyProject = onlyProject
        balance.language = language
        let fcp = try balance.openProject()
        let loan = ClipboardLoan.shared.begin()
        defer { ClipboardLoan.shared.end(loan) }
        let editor = fcp.process.processIdentifier
        let selection = fcp.selected

        status("Reducing echo: reading “\(fcp.projectName)”…")
        let focused = rehearsal == nil ? nil : fcp.application.element("AXFocusedUIElement")
        let (first, copied) = try await AudioBalance.reading(fcp, had: MixUndoRecord.load(project: fcp.projectName)?.known ?? [])
        if let focused { _ = focused.set("AXFocused", kCFBooleanTrue) }
        var timeline = first
        guard !timeline.clips.isEmpty else { throw CaptionError("This timeline has no clips with sound.") }
        let measured = try await balance.measure(timeline, editor: editor)
        try await balance.findNarration(in: &timeline, levels: measured.levels, editor: editor)
        let frameSeconds = timeline.frameSeconds
        let dialogue = timeline.clips.filter { LoudnessPlanner.isDialogue($0, levels: measured.levels[$0.id], seconds: Double($0.frames) * frameSeconds) }
        // Sound files that could be a voice-over, had they been listened to (`AudioBalance.findNarration`).
        let unheard = timeline.clips.filter { $0.unheard != nil && !$0.muted }
        let unread = Self.unread(timeline.clips, levels: measured.levels, offline: measured.offline, unreadable: measured.unreadable, frameSeconds: frameSeconds)
        guard !dialogue.isEmpty else {
            throw CaptionError("This timeline has no dialogue to work on." + (unheard.isEmpty ? "" : " \(MixReport.count(unheard.count, "sound clip")) could not be listened to: \(unheard[0].unheard ?? "")")
                + (unread.isEmpty ? "" : " " + Self.alone(unread) + "."))
        }

        // Each recording is listened to once, whole: the pauses that show the room are mostly cut out of the timeline.
        var urls = [String: URL]()
        for clip in dialogue {
            let key = clip.mediaKey ?? clip.id
            if urls[key] == nil, let url = clip.media?.url(editor: editor) { urls[key] = url }
        }
        var readings = [String: EchoReading]()
        var heard = 0
        try await withThrowingTaskGroup(of: (String, EchoReading).self) { group in
            var waiting = Array(urls)
            func add() {
                let (key, url) = waiting.removeLast()
                group.addTask {
                    try Task.checkCancellation()
                    return (key, await EchoMeter.reading(of: url))
                }
            }
            for _ in 0..<min(4, waiting.count) { add() }
            for try await (key, reading) in group {
                readings[key] = reading
                heard += 1
                if heard % 5 == 0 { status("Reducing echo: listening to the room, \(heard) of \(urls.count) recordings…") }
                if !waiting.isEmpty { add() }
            }
        }
        // A recording that was not read counts as one in which nobody talks.
        try Task.checkCancellation()
        try SoundReader.check()

        // Which clips are talk. A recording that is mostly speech is. One with little or none may be a product shot
        // with its own sounds, which Voice Isolation would take away: there the words decide.
        var lines = [Line]()
        var listened = 0
        for clip in dialogue {
            var line = Line(clip: clip)
            let reading = readings[clip.mediaKey ?? clip.id] ?? EchoReading()
            // A clip the editor has turned well down plays as background under something else: the sound of a
            // product shot kept low under the talk. That is not the voice to clean up.
            if clip.volume <= EchoPlanner.background {
                line.note = String(format: "turned down to %.0f dB as background, left alone", clip.volume)
            } else if !clip.narration, !EchoPlanner.isTalk(reading) {
                try Task.checkCancellation()
                listened += 1
                if listened % 5 == 1 { status("Reducing echo: listening for words…") }
                let stretch = clip.recorded(frameSeconds) ?? (0, 0), seconds = min(stretch.seconds, 30), from = stretch.start
                line.note = "no speech heard, left alone"
                if seconds > 0, let url = urls[clip.mediaKey ?? clip.id] {
                    do {
                        let inside = CaptionBuilder.words(try await Transcriber.words(in: url, from: from, to: from + seconds, language: language), from: from, to: from + seconds)
                        let confidence = inside.isEmpty ? 0 : inside.map(\.confidence).reduce(0, +) / Double(inside.count)
                        if MixPlanner.isNarration(words: inside.count, confidence: confidence, seconds: seconds) { line.note = "" }
                    } catch {
                        // A run that was stopped stops here. A clip that cannot be listened to is not one without speech.
                        try Task.checkCancellation()
                        try SoundReader.check()
                        line.note = "could not be listened to, left alone (\(error.localizedDescription))"
                    }
                }
            }
            lines.append(line)
        }
        lines += unheard.map { Line(clip: $0, note: "could be someone talking, but could not be listened to, left alone (\($0.unheard ?? ""))") }
        // A recording that on its own measures dry is left alone: another room, or another microphone. So is one whose
        // level is held up by steady background sound: a street scene in a project of room talk keeps its street.
        var apart = [String: EchoPlanner.Verdict]()
        for (key, reading) in readings where reading.endings.count >= EchoPlanner.fewest * 2 {
            let verdict = EchoPlanner.verdict(reading)
            if verdict == .dry || verdict == .background { apart[key] = verdict }
        }
        var pooled = EchoReading()
        let talking = Set(lines.filter { $0.note.isEmpty }.map { $0.clip.mediaKey ?? $0.clip.id })
        for key in talking where apart[key] == nil { pooled = pooled + (readings[key] ?? EchoReading()) }
        var everything = EchoReading()
        for key in talking { everything = everything + (readings[key] ?? EchoReading()) }
        // With every recording set apart there is nothing to pool, and the figure shown is that of them all.
        let basis = pooled.endings.isEmpty ? everything : pooled
        if !pooled.endings.isEmpty {
            for index in lines.indices where lines[index].note.isEmpty {
                switch apart[lines[index].clip.mediaKey ?? lines[index].clip.id] {
                case .dry: lines[index].note = "this recording is dry already, left alone"
                case .background: lines[index].note = "this recording has background sound, not echo, left alone"
                default: break
                }
            }
        }

        // Voice Isolation the editor set by hand is theirs. What this command set earlier is its own to change, and
        // so is a piece cut since from a clip it set, which still carries the Amount it was given. Such a piece goes on
        // record here, also when this run leaves it alone: the clip it came from may get another Amount now, and
        // the piece could then not be told any more.
        var earlier = MixUndoRecord.load(project: fcp.projectName)
        earlier?.adopt(timeline.clips, frameSeconds: frameSeconds)
        func ours(_ clip: MixClip) -> MixUndoEntry? { earlier?.entries.first { $0.id == clip.id && $0.isolated == true } }
        for index in lines.indices where lines[index].note.isEmpty {
            let clip = lines[index].clip
            if clip.voiceIsolation, ours(clip) == nil { lines[index].note = String(format: "Voice Isolation already on at %.0f, left as set", clip.isolationAmount ?? 0) }
        }

        var finding = EchoFinding(fall: basis.fall, endings: basis.endings.count)
        finding.verdict = EchoPlanner.verdict(basis)
        if case .echo(let amount) = finding.verdict { finding.suggested = amount }
        finding.clips = lines.filter { $0.note.isEmpty }.count
        finding.dry = lines.filter { $0.note.hasPrefix("this recording is dry") }.map(\.clip.name)

        let chosen: Int
        if let amount { chosen = amount }
        else if rehearsal != nil { chosen = finding.suggested }
        else {
            status("Reducing echo: choose the Amount…")
            guard let answer = await ask(finding) else { return "Cancelled. Nothing was changed." }
            chosen = answer
        }
        if rehearsal == nil {
            // Listening took a while, and the screen may have been up for longer. The plan stands only if the clips it
            // names are as they were.
            status("Reducing echo: reading “\(fcp.projectName)” again…")
            let fresh = try await AudioBalance.reading(fcp, had: Set(timeline.clips.map(\.id))).timeline
            let now = Dictionary(fresh.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let same = fresh.clips.count == timeline.clips.count && lines.allSatisfy { line in
                guard let clip = now[line.clip.id] else { return false }
                return clip.start == line.clip.start && clip.frames == line.clip.frames && clip.voiceIsolation == line.clip.voiceIsolation
            }
            guard same else { throw CaptionError("The timeline was edited while \(amount == nil ? "the screen was up" : "the recordings were listened to"), so nothing was changed. Choose Reduce Project Echo again.") }
            timeline = fresh
        }
        let wanted = max(0, min(100, chosen))
        if wanted == 0 {
            // Amount 0 takes Voice Isolation off again wherever this command put it on, whatever the clip is now:
            // turned down since, muted, or no longer counted as dialogue.
            for index in lines.indices { lines[index].change = lines[index].clip.voiceIsolation && ours(lines[index].clip) != nil }
            let listed = Set(lines.map(\.clip.id))
            for clip in timeline.clips where !listed.contains(clip.id) && clip.voiceIsolation && ours(clip) != nil { lines.append(Line(clip: clip, change: true)) }
        } else {
            for index in lines.indices where lines[index].note.isEmpty {
                let clip = lines[index].clip
                // The same distance the check after the run allows. It was 2 until 3.4.2, and an Amount typed close to the
                // one there was not set.
                lines[index].change = !clip.voiceIsolation || abs((clip.isolationAmount ?? -9) - Double(wanted)) > 1
            }
        }
        let changes = lines.filter(\.change)

        // The report names files that were missing or could not be read, and clips inside a clip, in lines of their own. A clip
        // whose speed change hides what it plays is among the clips left alone.
        let hidden = wanted == 0 ? [] : unread.filter { $0.note == "speed change" }.map { Line(clip: $0.clip, note: MixPlanner.unfollowed) }
        func report(_ notes: [String], failed: Set<String>, origin: Int, dropFrame: Bool) -> String {
            EchoReport.text(project: fcp.projectName, finding: finding, amount: wanted, lines: lines + hidden, failed: failed, notes: notes, offline: measured.offline, unreadable: measured.unreadable,
                            nested: timeline.clips.filter(\.nested), rate: timeline.rate, origin: origin, dropFrame: dropFrame)
        }
        if let rehearsal {
            let viewer = try? MixDriver(fcp: fcp, rate: timeline.rate, totalFrames: timeline.totalFrames)
            viewer?.known = timeline.clips.map { balance.target($0, 0) }
            viewer?.peekOrigin(with: timeline.clips.map { balance.target($0, 0) })
            try FileManager.default.createDirectory(at: rehearsal, withIntermediateDirectories: true)
            try report(["Rehearsal only. Nothing in the project was changed."], failed: [], origin: viewer?.origin ?? 0, dropFrame: viewer?.dropFrame ?? false)
                .write(to: rehearsal.appendingPathComponent("echo-plan.txt"), atomically: true, encoding: .utf8)
            try copied.write(to: rehearsal.appendingPathComponent("timeline.archive"))
            return "Rehearsed: \(changes.count) of \(MixReport.count(lines.count, "dialogue clip")) would get Voice Isolation \(wanted)"
        }
        guard !changes.isEmpty else { return Self.unchanged(lines + unread, amount: wanted) }

        var notes = [String]()
        let driver = try MixDriver(fcp: fcp, rate: timeline.rate, totalFrames: timeline.totalFrames)
        driver.progress = status
        driver.known = timeline.clips.map { balance.target($0, 0) }
        driver.totalFrames = max(timeline.totalFrames, 1)
        var undo = MixUndoRecord(project: fcp.projectName, date: Date(), entries: earlier?.entries ?? [])
        undo.seen = earlier?.seen
        // Another reading was taken since the clips were traced. This goes before the entries for this run are made: they
        // already name the Amount that is to come, and a clip that has just that from the editor would pass for a piece.
        undo.adopt(timeline.clips, frameSeconds: frameSeconds)
        var left = changes.map(\.clip)
        let planned = Set(left.map(\.id)), listed = Set(timeline.clips.map(\.id))
        /// What the driver was sent to do since the last reading, and the clips that got what was meant for others (`MixErrand`).
        var sent = MixErrands(), strays = Set<String>()
        do {
            // Listening took a while. Make sure the editor is still on this project before anything is changed.
            try driver.checkProject()
            if UserDefaults.standard.object(forKey: "balanceSnapshot") == nil || UserDefaults.standard.bool(forKey: "balanceSnapshot") {
                await driver.closeInspector()
                _ = fcp.area.set("AXFocused", kCFBooleanTrue)
                if (try? await fcp.choose(["Edit", "Snapshot Project"])) != nil {
                    notes.append("A snapshot of the project as it was is in the same event.")
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
            // How each clip was goes on record before it is touched, so Undo Audio Balance can put it back.
            for clip in left {
                if !undo.entries.contains(where: { $0.id == clip.id }) {
                    var entry = MixUndoEntry(id: clip.id, name: clip.name, volume: clip.volume, gain: clip.gain, loudness: clip.loudness,
                                             amount: clip.loudnessAmount, uniformity: clip.loudnessUniformity)
                    entry.echoOnly = true
                    undo.entries.append(entry)
                }
                guard let index = undo.entries.firstIndex(where: { $0.id == clip.id }) else { continue }
                if undo.entries[index].isolated != true {
                    undo.entries[index].isolation = clip.voiceIsolation
                    undo.entries[index].isolationAmount = clip.isolationAmount
                    undo.entries[index].isolated = true
                }
                undo.entries[index].isolationEarlier = clip.voiceIsolation ? clip.isolationAmount : nil
                undo.entries[index].isolationSet = wanted > 0 ? Double(wanted) : nil
                undo.entries[index].isolationMedia = clip.mediaKey
                undo.entries[index].isolationStart = clip.sourceStart
                undo.entries[index].isolationSeconds = Double(clip.frames) * frameSeconds
            }
            undo.see(timeline.clips, frameSeconds: frameSeconds)
            guard undo.save() else { throw CaptionError("Could not save the undo record, so nothing was changed.") }

            for round in 0..<3 where !left.isEmpty {
                try await driver.zoom(toPointsPerFrame: round == 0 ? 0.5 : round == 1 ? 2 : 4)
                if round == 0 {
                    try await driver.calibrate(with: left.map { balance.target($0, 0) })
                    began()
                }
                let current = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                sent.send(left.map { MixErrand(balance.target($0, 0), isolation: wanted > 0 ? Double(wanted) : -1) }, by: driver)
                _ = try await driver.setIsolation(left.sorted { $0.start < $1.start }.map { clip in
                    MixDriver.IsolationTarget(clip: balance.target(clip, 0), on: wanted > 0, amount: wanted > 0 ? Double(wanted) : nil, shows: current[clip.id]?.isolationAmount)
                })
                status("Reducing echo: checking…")
                let last = timeline.clips
                timeline = try await AudioBalance.reading(fcp, had: Set(last.map(\.id))).timeline
                strays.formUnion(undo.adopt(timeline.clips, frameSeconds: frameSeconds, sent: sent.begun(by: driver), since: last))
                sent.clear(driver)
                let now = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                // The editor may work on while the run is under way. Each clip is looked for where it stands now, and one
                // that was deleted is no longer part of the plan, nor something that failed.
                driver.known = timeline.clips.map { balance.target($0, 0) }
                driver.totalFrames = max(timeline.totalFrames, 1)
                lines.removeAll { now[$0.clip.id] == nil }
                left = left.compactMap { now[$0.id] }.filter { after in
                    if wanted == 0 { return after.voiceIsolation }
                    return !after.voiceIsolation || abs((after.isolationAmount ?? -9) - Double(wanted)) > 1
                }
            }
            // A clip whose Voice Isolation is as it was before this command ever touched it is no longer this command's:
            // taken off again with Amount 0, or never reached. What the editor does with it from here on is theirs.
            let final = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            undo.adopt(timeline.clips, frameSeconds: frameSeconds)
            undo.see(timeline.clips, frameSeconds: frameSeconds)
            undo.entries = undo.entries.compactMap { entry in
                guard entry.isolated == true, let clip = final[entry.id] else { return entry }
                let was = entry.isolation ?? false
                let back = clip.voiceIsolation == was && (!was || abs((clip.isolationAmount ?? -9) - (entry.isolationAmount ?? -9)) <= 1)
                if back, entry.echoOnly == true { return nil }
                var entry = entry
                if back { (entry.isolation, entry.isolationAmount, entry.isolated) = (nil, nil, nil) }
                // The Amount the clip really has, which is not the one asked for when it could not be reached. A piece cut
                // from the clip later is known by it.
                (entry.isolationSet, entry.isolationEarlier) = (back ? nil : clip.isolationAmount, nil)
                (entry.isolationMedia, entry.isolationStart, entry.isolationSeconds) = back ? (nil, nil, nil) : (clip.mediaKey, clip.sourceStart, Double(clip.frames) * frameSeconds)
                return entry
            }
            undo.store()
            if !left.isEmpty {
                notes.append("Voice Isolation could not be set on \(MixReport.count(left.count, "clip")): " + left.prefix(6).map(\.name).joined(separator: ", ") + ". Run the command again to try \(left.count == 1 ? "it" : "them").")
            }
        } catch {
            // Every clip of the plan went on record before the first one was touched. The ones the run never got to are as
            // they were, and so is their entry: Voice Isolation the editor sets on them from here on is theirs. The same goes
            // for one that a later reading found as it was, because what was meant for it went to another clip.
            let was = Dictionary((earlier?.entries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let now = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), unseen = Set(sent.begun(by: driver).map(\.id))
            undo.entries = undo.entries.compactMap { entry in
                func unchanged(_ clip: MixClip) -> Bool { abs((clip.voiceIsolation ? clip.isolationAmount ?? 0 : -9) - (entry.isolationEarlier ?? -9)) <= 1 }
                let untouched = !driver.begun.contains(entry.id) || (!unseen.contains(entry.id) && now[entry.id].map(unchanged) == true)
                return planned.contains(entry.id) && !strays.contains(entry.id) && untouched ? was[entry.id] : entry
            }
            undo.leave(sent.begun(by: driver), clips: timeline.clips, frameSeconds: frameSeconds)
            undo.store()
            await driver.restoreView(selecting: selection)
            throw error
        }
        // Clips the editor put in meanwhile, and pieces that were cut before their clip had its turn.
        let added = wanted == 0 ? [] : timeline.clips.filter { !listed.contains($0.id) && $0.hasAudio && !$0.muted && !$0.audioOnly && $0.role != "music" && !$0.voiceIsolation }
        if !added.isEmpty { notes.append("\(MixReport.count(added.count, "clip")) came in while the command was at work and \(added.count == 1 ? "was" : "were") not looked at: " + added.prefix(6).map(\.name).joined(separator: ", ") + ". Choose the command again.") }
        let failed = Set(left.map(\.id))
        let text = report(notes, failed: failed, origin: driver.origin ?? 0, dropFrame: driver.dropFrame)
        let file = MixReport.save(text, project: fcp.projectName, kind: "echo")
        AudioBalance.open(file)
        await driver.restoreView(selecting: selection)
        // What somebody could still do something about. The report also names the clips that were left alone on purpose.
        let silent = lines.filter { $0.note.contains("could not be listened to") }.map { _ in "could not be listened to" }
        return Self.closing(done: lines.filter(\.change).count - left.count, missed: left.count, alone: unread.map(\.note) + silent, added: added.count, amount: wanted, reported: file != nil)
    }

    /// What the screen says at the end of a run that changed something or tried to: how many clips were set, how many could
    /// not be, how many nothing could be heard of, with the reasons, and how many came in meanwhile.
    nonisolated static func closing(done: Int, missed: Int, alone: [String] = [], added: Int = 0, amount: Int, reported: Bool) -> String {
        let see = reported ? ", see the report." : ". " + MixReport.unsaved
        // Taking Voice Isolation off is about the clips that have it, and about no others.
        let silent = alone.isEmpty || amount == 0 ? [] : ["\(alone.count) left alone (\(Set(alone).sorted().joined(separator: ", ")))"]
        if done == 0, missed > 0 { return (["Voice Isolation could not be \(amount == 0 ? "taken off" : "set on") \(MixReport.count(missed, "clip"))"] + silent).joined(separator: ", ") + see }
        let first = amount == 0 ? "Took Voice Isolation off \(MixReport.count(done, "clip"))." : "Reduced echo on \(MixReport.count(done, "clip")) with Voice Isolation \(amount)."
        let rest = (missed == 0 ? [] : ["\(missed) could not be reached"]) + silent + (added == 0 ? [] : ["\(added) came in meanwhile (choose the command again)"])
        if !rest.isEmpty { return first + " " + rest.joined(separator: ", ") + see }
        return first + (amount == 0 ? "" : reported ? " Report is in Movies › Audio Balance Reports" : " " + MixReport.unsaved)
    }
}

extension EchoPlanner {
    /// A clip at or under this volume is background, not the dialogue. The balance sets dialogue to -4 or +1.
    static let background = -12.0

    /// Whether a recording is mostly someone talking, going by its levels alone: speech for a quarter of its length
    /// and three seconds or more. A product shot with a few noises in it is not, and then the words decide.
    static func isTalk(_ reading: EchoReading) -> Bool {
        reading.talk >= 3 && reading.seconds > 0 && reading.talk / reading.seconds >= 0.25
    }
}

/// The report of an echo run.
enum EchoReport {
    static func text(project: String, finding: EchoFinding, amount: Int, lines: [EchoReduction.Line], failed: Set<String>, notes: [String], offline: [String], unreadable: [String] = [],
                     nested: [MixClip] = [], rate: Int, origin: Int, dropFrame: Bool) -> String {
        var out = ["REDUCE PROJECT ECHO: \(project)", ""]
        out += notes
        if !notes.isEmpty { out.append("") }
        if let fall = finding.fall {
            out.append(String(format: "The room: 0.15 s after a phrase ends, the sound is %.0f dB down (from %d phrase endings).", -fall, finding.endings))
            out.append(String(format: "A recording that does not sound echoey is about %.0f dB down by then.", -EchoPlanner.dry))
            switch finding.verdict {
            case .echo: out.append(String(format: "That is %.0f dB short. Voice Isolation takes about %.0f dB off at 25, %.0f at 45 and %.0f at 70.", fall - EchoPlanner.dry, EchoPlanner.gain(amount: 25), EchoPlanner.gain(amount: 45), EchoPlanner.gain(amount: 70)))
            case .background: out.append("But the level does not go on falling after that: steady background sound holds it up, not a room's echo. No Amount was suggested.")
            default: out.append("So these recordings need no Voice Isolation.")
            }
        } else {
            out.append("The room could not be measured: the dialogue recordings hold too few pauses after a phrase (\(finding.endings) found).")
        }
        out.append("")
        let changed = lines.filter { $0.change && !failed.contains($0.clip.id) }
        if amount == 0 {
            out.append("Voice Isolation taken off: \(MixReport.count(changed.count, "clip")).")
        } else {
            out.append("Voice Isolation \(amount): set on \(MixReport.count(changed.count, "clip")) of dialogue.")
            let already = lines.filter { $0.note.isEmpty && !$0.change }.count
            if already > 0 { out.append("Already there: \(MixReport.count(already, "clip")).") }
            if let fall = finding.fall { out.append(String(format: "Expect the sound about %.0f dB down 0.15 s after a phrase.", -EchoPlanner.expected(fall, amount: amount))) }
            out.append("Voice Isolation is in each clip's Audio inspector, under Audio Enhancements. Lower the Amount there if a voice sounds thin or clipped.")
        }
        if !failed.isEmpty { out.append("NOT SET: \(MixReport.count(failed.count, "clip")). Run the command again.") }
        var reasons = [String: [EchoReduction.Line]]()
        for line in lines where !line.note.isEmpty { reasons[line.note, default: []].append(line) }
        if !reasons.isEmpty {
            out += ["", "LEFT ALONE"]
            for (reason, group) in reasons.sorted(by: { $0.value.count > $1.value.count }) {
                out.append("\(MixReport.count(group.count, "clip")): \(reason)")
                for line in group.prefix(40) { out.append("  \(MixReport.timecode(frame: line.clip.start, rate: rate, origin: origin, dropFrame: dropFrame))  \(line.clip.name)") }
                if group.count > 40 { out.append("  and \(group.count - 40) more") }
            }
        }
        if !offline.isEmpty { out += ["", "Media not found for: " + offline.joined(separator: ", ")] }
        let unheard = MixReport.unheard(nested: nested, unreadable: unreadable, done: "changed", does: "run Reduce Project Echo on") { MixReport.timecode(frame: $0, rate: rate, origin: origin, dropFrame: dropFrame) }
        if !unheard.isEmpty { out += [""] + unheard }
        out += ["", "Services › Undo Audio Balance puts every clip back as it was. Reduce Project Echo with Amount 0 takes only the Voice Isolation off again.", ""]
        if !changed.isEmpty {
            out.append("EVERY CHANGE")
            for line in changed.sorted(by: { $0.clip.start < $1.clip.start }) {
                let was = line.clip.voiceIsolation ? String(format: "was %.0f", line.clip.isolationAmount ?? 0) : "was off"
                out.append("  \(MixReport.timecode(frame: line.clip.start, rate: rate, origin: origin, dropFrame: dropFrame))  \(line.clip.name): Voice Isolation \(amount == 0 ? "off" : String(amount)) (\(was))")
            }
        }
        return out.joined(separator: "\n") + "\n"
    }
}

/// The screen an echo run asks its Amount on, after it has measured the room: three presets and a field for any
/// other Amount. The user asked for the presets on 2026-12-19, after listening to copies of a project at 25, 45 and 70
/// ("45 is good … include those 3 values as presets, with a custom value input available").
@MainActor
enum EchoDialog {
    /// The presets, as the screen names them.
    static let presets: [(name: String, amount: Int)] = [("Light", 25), ("Medium", 45), ("Strong", 70)]

    /// A typed Amount: a whole number from 0 to 100.
    static func parse(_ text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value.isFinite, value >= 0, value <= 100 else { return nil }
        return Int(value.rounded())
    }

    /// The choice the screen opens on: the suggested preset. With nothing suggested it opens on an empty Custom field,
    /// so that Return alone does nothing: a 0 there would take off Voice Isolation set on an earlier run.
    static func opening(_ suggested: Int) -> (preset: Int?, typed: String) {
        if let index = presets.firstIndex(where: { $0.amount == suggested }) { return (index, "") }
        return (nil, suggested > 0 ? String(suggested) : "")
    }

    static func ask(_ finding: EchoFinding) -> Int? {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.setActivationPolicy(.accessory)
        defer {
            NSApp.setActivationPolicy(.prohibited)
            _ = previous?.activate(options: [])
        }
        var message: String?
        var (preset, typed) = opening(finding.suggested)
        while true {
            let (alert, choice) = screen(finding, preset: preset, typed: typed, message: message)
            NSApp.activate(ignoringOtherApps: true)
            guard alert.answer() == .alertFirstButtonReturn else { return nil }
            if let chosen = choice.preset { return presets[chosen].amount }
            preset = nil
            typed = choice.field.stringValue
            if let amount = parse(typed) { return amount }
            message = "Choose a strength, or type an Amount from 0 to 100 beside Custom. 0 takes Voice Isolation off again."
        }
    }

    /// The radio buttons and the field of the screen. Choosing a preset greys the field out, and typing in the field chooses "Custom".
    @MainActor final class Choice: NSObject, NSTextFieldDelegate {
        var buttons = [NSButton]()
        let custom = NSButton(radioButtonWithTitle: "Custom:", target: nil, action: nil)
        let field = NSTextField(string: "")

        /// The preset chosen. Nil when "Custom" is.
        var preset: Int? { buttons.firstIndex { $0.state == .on } }

        @objc func pick(_ sender: NSButton) {
            choose(sender)
            // Clicking "Custom" puts the cursor in its field. Not while the field is being typed in: taking the
            // keyboard again there would select what is typed, and the next digit would replace it.
            if sender === custom, field.currentEditor() == nil { field.window?.makeFirstResponder(field) }
        }

        private func choose(_ chosen: NSButton) {
            for button in buttons + [custom] { button.state = button === chosen ? .on : .off }
        }

        func controlTextDidChange(_ notification: Notification) { choose(custom) }
    }

    private static func screen(_ finding: EchoFinding, preset: Int?, typed: String, message: String?) -> (NSAlert, Choice) {
        let alert = NSAlert()
        alert.messageText = "Reduce Project Echo"
        alert.informativeText = message ?? (finding.summary + "\n\nVoice Isolation goes on \(MixReport.count(finding.clips, "clip")) of dialogue. Custom 0 takes it off again.")
        alert.addButton(withTitle: "Reduce Echo")
        alert.addButton(withTitle: "Cancel")
        let choice = Choice()
        var rows = [[NSView]]()
        for (index, item) in presets.enumerated() {
            let button = NSButton(radioButtonWithTitle: "\(item.name): \(item.amount)", target: choice, action: #selector(Choice.pick(_:)))
            button.state = index == preset ? .on : .off
            choice.buttons.append(button)
            rows.append([button, NSGridCell.emptyContentView])
        }
        choice.custom.target = choice
        choice.custom.action = #selector(Choice.pick(_:))
        choice.custom.state = preset == nil ? .on : .off
        choice.field.stringValue = typed
        choice.field.alignment = .right
        choice.field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        choice.field.widthAnchor.constraint(equalToConstant: 56).isActive = true
        choice.field.delegate = choice
        rows.append([choice.custom, choice.field])
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 6
        grid.columnSpacing = 6
        grid.setFrameSize(grid.fittingSize)
        alert.accessoryView = grid
        // The alert keeps the choice alive for as long as it is up.
        objc_setAssociatedObject(alert, "choice", choice, .OBJC_ASSOCIATION_RETAIN)
        if preset == nil { alert.window.initialFirstResponder = choice.field }
        return (alert, choice)
    }

    /// Saves a picture of the screen without showing it.
    static func picture(to url: URL) -> Bool {
        let (alert, _) = screen(EchoFinding(fall: -34, endings: 17, suggested: 45, clips: 15, verdict: .echo(45)), preset: 1, typed: "", message: nil)
        alert.window.appearance = NSAppearance(named: .aqua)
        alert.layout()
        guard let view = alert.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
