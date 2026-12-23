import Foundation

/// Plans an audio balance from a saved copy of a timeline, without contacting Final Cut Pro.
///
/// Save the copy once with the probe (`copyall <file> <project>`), then run this as often as you like while
/// working on the meter or the planner. It needs the media files, so run it on the Mac that has them.
///
/// Build: swiftc -parse-as-library -O Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,SoundReader,MixLevels,MixPlan,MixReport,MixCurve,MixRides,MixLoudness,MixUndo,LevelsDialog,Speech,SecondOpinion}.swift Tools/Plan.swift -o /tmp/plan
/// Usage: plan <timeline.archive> <output folder> [Final Cut's process id, or 0] [voices | music] [language]
/// Writes `audio-balance-plan.txt`, the report a balance would produce, and `clips.tsv`, one line per clip with
/// what was measured and what would change.
@main struct Plan {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 2 else { print("Usage: plan <timeline.archive> <output folder> [Final Cut pid]"); exit(2) }
        let editor = arguments.count > 2 ? pid_t(arguments[2]) ?? 0 : 0
        do {
            var timeline = try MixTimeline(clipboard: try Data(contentsOf: URL(fileURLWithPath: arguments[0])))
            var targets = MixTargets()
            var urls = [String: URL?]()
            var jobs = [(id: String, url: URL, start: Double, duration: Double)]()
            var offline = Set<String>()
            for clip in timeline.clips where clip.hasAudio {
                guard let media = clip.media, let stretch = clip.recorded(timeline.frameSeconds) else { continue }
                let key = clip.mediaKey ?? clip.id
                if urls[key] == nil { urls[key] = .some(media.url(editor: editor)) }
                guard let url = urls[key] ?? nil else { offline.insert(clip.name); continue }
                jobs.append((clip.id, url, stretch.start, stretch.seconds))
            }
            let tracks = try await LevelMeter.tracks(in: jobs.map { ($0.url, $0.start, $0.duration) })
            var levels = [String: ClipLevels]()
            await withTaskGroup(of: (String, ClipLevels?).self) { group in
                var next = 0
                func add() {
                    let job = jobs[next], which = tracks[job.url]
                    next += 1
                    group.addTask {
                        return (job.id, await LevelMeter.levels(of: job.url, from: job.start, duration: job.duration, tracks: which))
                    }
                }
                for _ in 0..<min(8, jobs.count) { add() }
                for await (id, measured) in group {
                    levels[id] = measured
                    if next < jobs.count { add() }
                }
            }
            // With "voices" or "music" as a fourth argument the plan is the one that command would make: sound files that
            // are someone talking are found by listening, as the helper does, voices are planned with Loudness, and music
            // is set against the speech as it plays. Without it, the older plan with no listening.
            let scope: BalanceScope? = arguments.count > 3 ? (arguments[3] == "music" ? .music : .voices) : nil
            var decisions: [MixDecision]
            if let scope {
                let language = arguments.count > 4 ? arguments[4] : "en-US"
                for index in timeline.clips.indices {
                    let clip = timeline.clips[index]
                    let seconds = Double(clip.frames) * timeline.frameSeconds
                    if MixPlanner.markedAsVoice(clip) { timeline.clips[index].narration = true; continue }
                    guard let measured = levels[clip.id], MixPlanner.mightBeNarration(clip, levels: measured, seconds: seconds),
                          let url = urls[clip.mediaKey ?? clip.id] ?? nil else { continue }
                    let from = clip.inFile(clip.sourceStart), length = min(seconds, 30)
                    guard let heard = try? await Transcriber.words(in: url, from: from, to: from + length, language: language) else { continue }
                    let inside = CaptionBuilder.words(heard, from: from, to: from + length)
                    let confidence = inside.isEmpty ? 0 : inside.map(\.confidence).reduce(0, +) / Double(inside.count)
                    timeline.clips[index].narration = MixPlanner.isNarration(words: inside.count, confidence: confidence, seconds: length)
                }
                let spoken = Set(timeline.clips.filter(\.narration).compactMap(\.mediaKey))
                for index in timeline.clips.indices where timeline.clips[index].audioOnly && timeline.clips[index].role != "music" {
                    if let key = timeline.clips[index].mediaKey, spoken.contains(key) { timeline.clips[index].narration = true }
                }
                targets.keepLoudness = false
                if scope == .music, let played = LoudnessPlanner.speechLevel(timeline.clips, levels: levels, frameSeconds: timeline.frameSeconds) {
                    let under = targets.speech - targets.music
                    targets.speech = played
                    targets.music = played - under
                    print(String(format: "speech plays at %.1f, music aimed at %.1f", played, played - under))
                }
                decisions = MixPlanner.decideAll(timeline.clips, levels: levels, frameSeconds: timeline.frameSeconds, targets: targets)
                if scope == .voices { decisions = LoudnessPlanner.plan(decisions, frameSeconds: timeline.frameSeconds, wanted: BalanceLevels()) }
                decisions = MixPlanner.limit(decisions, to: scope)
                print("talking sound files: " + timeline.clips.filter(\.narration).map(\.name).joined(separator: ", "))
            } else {
                decisions = MixPlanner.decideAll(timeline.clips, levels: levels, frameSeconds: timeline.frameSeconds, targets: targets)
            }
            let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let report = MixReport.text(project: URL(fileURLWithPath: arguments[0]).deletingPathExtension().lastPathComponent, timeline: MixTimeline.keepingOrder(timeline),
                                        decisions: decisions, gains: [:], offline: offline.sorted(), notes: ["Planned from a saved copy of the timeline. Nothing was changed."], targets: targets,
                                        scope: scope ?? .voices, wanted: BalanceLevels())
            try report.write(to: folder.appendingPathComponent("audio-balance-plan.txt"), atomically: true, encoding: .utf8)

            try MixReport.table(decisions).write(to: folder.appendingPathComponent("clips.tsv"), atomically: true, encoding: .utf8)
            print("\(timeline.clips.count) clips, \(decisions.filter { $0.change != 0 }.count) would change, \(offline.count) without media")
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
