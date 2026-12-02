import AppKit

/// What the balancer changed on one clip, kept so the run can be undone.
struct MixUndoEntry: Codable {
    var id: String
    var name: String
    var volume: Double
    var gain: Double?
    var loudness: Bool
}

struct MixUndoRecord: Codable {
    var project: String
    var date: Date
    var entries: [MixUndoEntry]

    static var file: URL {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("FCP Audio Master", isDirectory: true)
        // Versions before 2.2 kept this folder under the helper's old name. Carry it over once, record and all.
        let earlier = support.appendingPathComponent("SF Outline Captions", isDirectory: true)
        if !files.fileExists(atPath: folder.path), files.fileExists(atPath: earlier.path) {
            try? files.moveItem(at: earlier, to: folder)
        }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("last-audio-balance.json")
    }
}

/// Balances the audio of the open project: speech to one level, music under it, quiet clips lifted where there are real words.
@MainActor
struct AudioBalance {
    var status: (String) -> Void = { _ in }
    /// When set, the balancer only measures and plans. It writes its report here and changes nothing.
    var rehearsal: URL?
    var targets = MixTargets()
    var language = UserDefaults.standard.string(forKey: "language") ?? "en-US"
    /// When set, the balancer refuses to work on any project but this one. Used when testing.
    var onlyProject: String?

    /// The open timeline, checked against `onlyProject` in the same step that reads it.
    private func openProject() throws -> FinalCut {
        let fcp = try FinalCut()
        guard !fcp.projectName.isEmpty else { throw CaptionError("Open the project you want to balance, then try again.") }
        if let onlyProject, fcp.projectName != onlyProject {
            throw CaptionError("Final Cut is showing “\(fcp.projectName)”, not “\(onlyProject)”. Nothing was changed.")
        }
        return fcp
    }

    // MARK: Measuring

    private func measure(_ timeline: MixTimeline, editor: pid_t) async throws -> (levels: [String: ClipLevels], offline: [String]) {
        var urls = [String: URL?]()
        var jobs = [(id: String, url: URL, start: Double, duration: Double)]()
        var offline = Set<String>()
        for clip in timeline.clips where clip.hasAudio {
            guard let media = clip.media else { continue }
            let key = (media.relativePath ?? "") + "|" + String(media.fileSize ?? 0)
            if urls[key] == nil { urls[key] = .some(media.url(editor: editor)) }
            guard let url = urls[key] ?? nil else { offline.insert(clip.name); continue }
            jobs.append((clip.id, url, clip.sourceStart, Double(clip.frames) * timeline.frameSeconds))
        }
        var levels = [String: ClipLevels]()
        var finished = 0
        try await withThrowingTaskGroup(of: (String, ClipLevels?).self) { group in
            var next = 0
            func add() {
                let job = jobs[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    guard let samples = await LevelMeter.samples(of: job.url, from: job.start, duration: job.duration) else { return (job.id, nil) }
                    return (job.id, LevelMeter.measure(samples))
                }
            }
            for _ in 0..<min(8, jobs.count) { add() }
            for try await (id, measured) in group {
                levels[id] = measured
                finished += 1
                if finished % 25 == 0 { status("Balancing audio: measured \(finished) of \(jobs.count) clips…") }
                if next < jobs.count { add() }
            }
        }
        return (levels, offline.sorted())
    }

    private func decide(_ timeline: MixTimeline, _ levels: [String: ClipLevels]) -> [MixDecision] {
        timeline.clips.map { MixPlanner.decide($0, levels: levels[$0.id], seconds: Double($0.frames) * timeline.frameSeconds, targets: targets) }
    }

    private func target(_ clip: MixClip, _ value: Int) -> ClipTarget {
        ClipTarget(id: clip.id, name: clip.name, start: clip.start - clip.startPad, frames: clip.frames, value: value)
    }

    // MARK: Running

    func run() async throws -> String {
        let fcp = try openProject()
        let saved = ClipboardSnapshot()
        defer { saved.restore() }
        let editor = fcp.process.processIdentifier

        status("Balancing audio: reading “\(fcp.projectName)”…")
        var timeline = try MixTimeline(clipboard: try await MixDriver.copyTimeline(fcp))
        guard !timeline.clips.isEmpty else { throw CaptionError("This timeline has no clips with sound.") }
        let measured = try await measure(timeline, editor: editor)
        var decisions = decide(timeline, measured.levels)
        let original = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if let rehearsal {
            let text = MixReport.text(project: fcp.projectName, timeline: timeline, decisions: decisions, gains: [:], offline: measured.offline, notes: ["Rehearsal only. Nothing in the project was changed."], targets: targets)
            try FileManager.default.createDirectory(at: rehearsal, withIntermediateDirectories: true)
            try text.write(to: rehearsal.appendingPathComponent("audio-balance-plan.txt"), atomically: true, encoding: .utf8)
            let changes = decisions.filter { $0.change != 0 }.count
            return "Rehearsed: \(changes) of \(decisions.count) clips would change"
        }

        var notes = [String]()
        let wanted = decisions.filter { $0.change != 0 || $0.loudnessOff }
        let driver = try MixDriver(fcp: fcp, rate: timeline.rate, totalFrames: timeline.totalFrames)
        driver.progress = status
        var undo = MixUndoRecord(project: fcp.projectName, date: Date(), entries: [])
        // Balancing the same project again keeps the first run's record, so Undo still returns to how the project started.
        if let data = try? Data(contentsOf: MixUndoRecord.file), let earlier = try? JSONDecoder().decode(MixUndoRecord.self, from: data), earlier.project == fcp.projectName {
            undo.entries = earlier.entries
        }
        func remember(_ id: String) {
            guard let clip = original[id], !undo.entries.contains(where: { $0.id == id }) else { return }
            undo.entries.append(MixUndoEntry(id: id, name: clip.name, volume: clip.volume, gain: clip.gain, loudness: clip.loudness))
        }
        func save() { if let data = try? JSONEncoder().encode(undo) { try? data.write(to: MixUndoRecord.file) } }

        var result = ""
        do {
            if !wanted.isEmpty {
                // Keep a copy of the project as it was, next to it in the same event.
                if UserDefaults.standard.object(forKey: "balanceSnapshot") == nil || UserDefaults.standard.bool(forKey: "balanceSnapshot") {
                    _ = fcp.area.set("AXFocused", kCFBooleanTrue)
                    if (try? await fcp.choose(["Edit", "Snapshot Project"])) != nil {
                        notes.append("A snapshot of the project as it was is in the same event.")
                        try await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                }
                try await driver.zoom(toPointsPerFrame: 0.5)
                try await driver.calibrate(with: wanted.map { target($0.clip, 0) })

                let loud = decisions.filter(\.loudnessOff)
                if !loud.isEmpty {
                    for decision in loud { remember(decision.clip.id) }
                    save()
                    let off = try await driver.switchLoudness(loud.map { target($0.clip, 0) }, on: false)
                    if off.count < loud.count { notes.append("Loudness could not be switched off on \(loud.count - off.count) clips. Their levels may be off.") }
                }

                // Volume: a sweep for most clips, then one at a time for any it missed, checking against a fresh reading each round.
                var remaining = decisions.filter { $0.change != 0 }.map { target($0.clip, $0.change) }
                for target in remaining { remember(target.id) }
                save()
                let goal = Dictionary(decisions.map { ($0.clip.id, $0.volumeAfter) }, uniquingKeysWith: { first, _ in first })
                for round in 0..<3 where !remaining.isEmpty {
                    if round == 0 {
                        _ = try await driver.sweepVolume(remaining)
                    } else {
                        // Closer in each round, so even clips a few frames long can be picked out.
                        try await driver.zoom(toPointsPerFrame: round == 1 ? 2 : 4)
                        _ = try await driver.visitVolume(remaining)
                    }
                    status("Balancing audio: checking…")
                    timeline = try MixTimeline(clipboard: try await driver.snapshot())
                    remaining = timeline.clips.compactMap { clip in
                        guard let goal = goal[clip.id], !clip.keyframed else { return nil }
                        let left = Int((goal - clip.volume).rounded())
                        return left == 0 ? nil : target(clip, left)
                    }
                }
                if !remaining.isEmpty { notes.append("\(remaining.count) clips could not be reached and keep their old volume: " + remaining.prefix(6).map(\.name).joined(separator: ", ")) }
            }

            // Quiet clips already at Final Cut's limit: add gain where speech recognition hears real words.
            var gains = [String: Int]()
            let quiet = decisions.filter { $0.shortfall > 1 }
            for (index, decision) in quiet.enumerated() {
                status("Balancing audio: listening for words, clip \(index + 1) of \(quiet.count)…")
                guard let url = decision.clip.media?.url(editor: editor) else { continue }
                let seconds = Double(decision.clip.frames) * timeline.frameSeconds
                let from = decision.clip.sourceStart
                guard let heard = try? await Transcriber.words(in: url, from: from, to: from + seconds, language: language) else { continue }
                let inside = CaptionBuilder.words(heard, from: from, to: from + seconds)
                let confidence = inside.isEmpty ? 0 : inside.map(\.confidence).reduce(0, +) / Double(inside.count)
                let amount = MixPlanner.gain(for: decision, words: inside.count, confidence: confidence, seconds: seconds, targets: targets)
                if amount > 0 { gains[decision.clip.id] = amount }
            }
            if !gains.isEmpty {
                let current = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                // The effect's amount is set as a whole, so add what a clip's Gain effect already holds.
                let list = gains.compactMap { id, amount in current[id].map { target($0, amount + Int(($0.gain ?? 0).rounded())) } }.sorted { $0.start < $1.start }
                let alreadyThere = Set(current.values.filter { $0.gain != nil }.map(\.id))
                for item in list { remember(item.id) }
                save()
                try await driver.zoom(toPointsPerFrame: 0.5)
                try await driver.calibrate(with: list)
                if let applied = try await driver.applyGain(list, existing: alreadyThere) {
                    for id in gains.keys where !applied.contains(id) { gains[id] = nil }
                    if applied.count < list.count { notes.append("Gain could not be added to \(list.count - applied.count) clips.") }
                } else {
                    gains = [:]
                    notes.append("The Gain effect was not listed in the Effects browser, so no extra gain was added. Show All Video & Audio in the Effects browser and run it again.")
                }
            }
            if !gains.isEmpty {
                // Read the timeline once more and keep only the gain that is really there.
                status("Balancing audio: checking…")
                timeline = try MixTimeline(clipboard: try await driver.snapshot())
                let now = Dictionary(timeline.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var missing = 0
                for (id, amount) in gains {
                    let wantedTotal = Double(amount) + (original[id]?.gain ?? 0)
                    if let clip = now[id], abs((clip.gain ?? 0) - wantedTotal) > 0.6 { gains[id] = nil; missing += 1 }
                }
                if missing > 0 { notes.append("Gain did not take on \(missing) clips.") }
            }
            for index in decisions.indices { decisions[index].gain = gains[decisions[index].clip.id] ?? 0 }
            save()

            let changed = undo.entries.count
            let text = MixReport.text(project: fcp.projectName, timeline: MixTimeline.keepingOrder(timeline), decisions: decisions, gains: gains, offline: measured.offline, notes: notes, targets: targets)
            let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Audio Balance Reports", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy-MM-dd HHmm"
            let report = folder.appendingPathComponent("\(fcp.projectName.replacingOccurrences(of: "/", with: "-")) \(stamp.string(from: Date())).txt")
            try? text.write(to: report, atomically: true, encoding: .utf8)
            let open = NSWorkspace.OpenConfiguration()
            open.activates = false
            NSWorkspace.shared.open(report, configuration: open, completionHandler: nil)
            result = changed == 0 ? "Audio already balanced. Nothing changed." : "Balanced \(changed) clips. Report is in Movies › Audio Balance Reports"
        } catch {
            save()
            await driver.restoreView()
            throw error
        }
        await driver.restoreView()
        return result
    }

    // MARK: Undoing

    /// Puts back the volume, Gain amount and Loudness setting of every clip the last run changed.
    func undo() async throws -> String {
        guard let data = try? Data(contentsOf: MixUndoRecord.file), let record = try? JSONDecoder().decode(MixUndoRecord.self, from: data), !record.entries.isEmpty else {
            throw CaptionError("There is no audio balance to undo.")
        }
        let fcp = try openProject()
        guard fcp.projectName == record.project else {
            throw CaptionError("The last audio balance was on “\(record.project)”. Open that project to undo it.")
        }
        let saved = ClipboardSnapshot()
        defer { saved.restore() }
        status("Undoing audio balance: reading “\(fcp.projectName)”…")
        var timeline = try MixTimeline(clipboard: try await MixDriver.copyTimeline(fcp))
        let driver = try MixDriver(fcp: fcp, rate: timeline.rate, totalFrames: timeline.totalFrames)
        driver.progress = { status($0.replacingOccurrences(of: "Balancing audio", with: "Undoing audio balance")) }
        let before = Dictionary(record.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var restored = 0
        do {
            let affected = timeline.clips.filter { before[$0.id] != nil }
            guard !affected.isEmpty else { throw CaptionError("None of the balanced clips are in this timeline any more.") }
            try await driver.zoom(toPointsPerFrame: 0.5)
            try await driver.calibrate(with: affected.map { target($0, 0) })

            let steps = affected.compactMap { clip -> ClipTarget? in
                let change = Int((before[clip.id]!.volume - clip.volume).rounded())
                return change == 0 || clip.keyframed ? nil : target(clip, change)
            }
            _ = try await driver.sweepVolume(steps)
            timeline = try MixTimeline(clipboard: try await driver.snapshot())
            // Whole steps cannot restore a value like -23.2, or one that was stopped at +12. Set those exactly.
            let exact = timeline.clips.compactMap { clip -> (ClipTarget, Double)? in
                guard let entry = before[clip.id], !clip.keyframed, abs(entry.volume - clip.volume) > 0.05 else { return nil }
                return (target(clip, 0), entry.volume)
            }
            if !exact.isEmpty {
                try await driver.zoom(toPointsPerFrame: 2)
                _ = try await driver.setVolume(exact)
            }
            let gains = timeline.clips.compactMap { clip -> ClipTarget? in
                guard let entry = before[clip.id], let now = clip.gain, abs(now - (entry.gain ?? 0)) > 0.3 else { return nil }
                return target(clip, Int((entry.gain ?? 0).rounded()))
            }
            if !gains.isEmpty { _ = try await driver.applyGain(gains, existing: Set(gains.map(\.id))) }
            let loud = timeline.clips.filter { before[$0.id]?.loudness == true && !$0.loudness }
            if !loud.isEmpty { _ = try await driver.switchLoudness(loud.map { target($0, 0) }, on: true) }
            restored = affected.count
        } catch {
            await driver.restoreView()
            throw error
        }
        await driver.restoreView()
        try? FileManager.default.removeItem(at: MixUndoRecord.file)
        return "Put back \(restored) clips"
    }
}

extension MixTimeline {
    /// Clips sorted by where they start, for reports.
    static func keepingOrder(_ timeline: MixTimeline) -> MixTimeline {
        var copy = timeline
        copy.clips.sort { $0.start < $1.start }
        return copy
    }
}
