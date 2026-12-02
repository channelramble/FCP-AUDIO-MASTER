import Foundation

/// Plans an audio balance from a saved copy of a timeline, without contacting Final Cut Pro.
///
/// Save the copy once with the probe (`copyall <file> <project>`), then run this as often as you like while
/// working on the meter or the planner. It needs the media files, so run it on the Mac that has them.
///
/// Build: swiftc -parse-as-library -O Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,MixTimeline,MixLevels,MixPlan,MixReport}.swift Tools/Plan.swift -o /tmp/plan
/// Usage: plan <timeline.archive> <output folder> [Final Cut's process id, to find media kept inside a library]
/// Writes `audio-balance-plan.txt`, the report a balance would produce, and `clips.tsv`, one line per clip with
/// what was measured and what would change.
@main struct Plan {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 2 else { print("Usage: plan <timeline.archive> <output folder> [Final Cut pid]"); exit(2) }
        let editor = arguments.count > 2 ? pid_t(arguments[2]) ?? 0 : 0
        do {
            let timeline = try MixTimeline(clipboard: try Data(contentsOf: URL(fileURLWithPath: arguments[0])))
            let targets = MixTargets()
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
            await withTaskGroup(of: (String, ClipLevels?).self) { group in
                var next = 0
                func add() {
                    let job = jobs[next]
                    next += 1
                    group.addTask {
                        guard let channels = await LevelMeter.channels(of: job.url, from: job.start, duration: job.duration) else { return (job.id, nil) }
                        return (job.id, LevelMeter.measure(channels))
                    }
                }
                for _ in 0..<min(8, jobs.count) { add() }
                for await (id, measured) in group {
                    levels[id] = measured
                    if next < jobs.count { add() }
                }
            }
            let decisions = timeline.clips.map { MixPlanner.decide($0, levels: levels[$0.id], seconds: Double($0.frames) * timeline.frameSeconds, targets: targets) }
            let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let report = MixReport.text(project: URL(fileURLWithPath: arguments[0]).deletingPathExtension().lastPathComponent, timeline: MixTimeline.keepingOrder(timeline),
                                        decisions: decisions, gains: [:], offline: offline.sorted(), notes: ["Planned from a saved copy of the timeline. Nothing was changed."], targets: targets)
            try report.write(to: folder.appendingPathComponent("audio-balance-plan.txt"), atomically: true, encoding: .utf8)

            try MixReport.table(decisions).write(to: folder.appendingPathComponent("clips.tsv"), atomically: true, encoding: .utf8)
            print("\(timeline.clips.count) clips, \(decisions.filter { $0.change != 0 }.count) would change, \(offline.count) without media")
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
