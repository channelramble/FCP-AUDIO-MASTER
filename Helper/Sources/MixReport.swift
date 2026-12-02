import Foundation

/// Writes the plain-text report of an audio balance, including a review of the timeline for likely mistakes.
enum MixReport {
    /// Timeline timecode for a frame counted from the start of the project, as Final Cut shows it.
    /// `origin` is the frame count of the timecode the project starts at. Drop-frame timecode is written with a semicolon.
    static func timecode(frame: Int, rate: Int, origin: Int = 0, dropFrame: Bool = false) -> String {
        let rate = max(rate, 1)
        var count = max(0, frame + origin)
        if dropFrame {
            // Drop-frame timecode skips two frame numbers per 30 at the start of each minute, except every tenth.
            let dropped = rate / 15
            let tenMinutes = rate * 600 - dropped * 9, minute = rate * 60 - dropped
            let tens = count / tenMinutes, within = count % tenMinutes
            count += dropped * 9 * tens + (within > dropped ? dropped * ((within - dropped) / minute) : 0)
        }
        let seconds = count / rate
        return String(format: dropFrame ? "%02d:%02d:%02d;%02d" : "%02d:%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60, count % rate)
    }

    /// One line per clip with what was measured and what was decided, tab-separated. For checking the balancer's work.
    static func table(_ decisions: [MixDecision]) -> String {
        func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "" }
        var lines = ["id\tstart\tframes\tname\trow\trole\tkind\tvolume\tgain\tloud\tfloor\tpeak\ttrimmed\tspread\tpresence\tstereo\tchange\tshortfall\tnote"]
        for decision in decisions.sorted(by: { $0.clip.start < $1.clip.start }) {
            let clip = decision.clip, measured = decision.levels
            let stereo = measured?.side.map { "\($0.rawValue) only" } ?? (measured?.outOfPhase == true ? "out of phase" : "")
            lines.append([
                clip.id, String(clip.start), String(clip.frames), clip.name, clip.row.rawValue, clip.role ?? "", decision.kind.rawValue,
                number(clip.volume), number(clip.gain), number(measured?.loud), number(measured?.floor), number(measured?.peak),
                number(measured?.trimmedPeak), number(measured?.spread), number(measured?.presence), stereo,
                String(decision.change), number(decision.shortfall), decision.note,
            ].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `origin` and `dropFrame` describe the project's timecode, when known, so the times match Final Cut's display.
    static func text(project: String, timeline: MixTimeline, decisions: [MixDecision], gains: [String: Int], offline: [String], notes: [String], targets: MixTargets,
                     origin: Int = 0, dropFrame: Bool = false) -> String {
        let rate = max(timeline.rate, 1)
        func time(_ frame: Int) -> String { timecode(frame: frame, rate: rate, origin: origin, dropFrame: dropFrame) }
        func seconds(_ frames: Int) -> Double { Double(frames) * timeline.frameSeconds }
        var lines = ["AUDIO BALANCE: \(project)", DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short), ""]
        lines += notes.map { "• " + $0 }
        if !notes.isEmpty { lines.append("") }

        // What changed.
        let speech = decisions.filter { $0.kind == .speech }
        let music = decisions.filter { $0.kind == .music }
        let raised = speech.filter { $0.change > 0 }.count, lowered = speech.filter { $0.change < 0 }.count
        let level = speech.compactMap(\.levelAfter)
        let onTarget = level.filter { abs($0 - targets.speech) <= 3 }.count
        lines.append("WHAT CHANGED")
        lines.append("Speech: \(speech.count) clips. \(raised) raised, \(lowered) lowered. \(onTarget) are within 3 dB of the same level.")
        let leaned = music.filter { !$0.note.isEmpty }.count
        lines.append("Music: \(music.count) clips, \(music.filter { $0.change != 0 }.count) changed, set about \(Int((targets.speech - targets.music).rounded())) dB under the speech\(leaned > 0 ? ", with \(leaned) adjusted for how much they sit in the voice range" : "").")
        let narration = speech.filter(\.clip.narration)
        if !narration.isEmpty {
            lines.append("Narration: \(narration.count) sound files are someone talking, so they were balanced as speech, not as music: " + narration.prefix(6).map { "\($0.clip.name) at \(time($0.clip.start))" }.joined(separator: ", ") + ".")
        }
        let ambience = decisions.filter { $0.kind == .ambience }
        lines.append("Clips without speech: \(ambience.count), \(ambience.filter { $0.change != 0 }.count) lowered, none raised.")
        if !gains.isEmpty { lines.append("Extra gain: \(gains.count) quiet clips that were already at +12 dB got a Gain effect, because speech was recognized in them.") }
        let loud = decisions.filter(\.loudnessOff).count
        if loud > 0 { lines.append("Loudness: switched off on \(loud) clips so they could be measured and matched to the rest.") }
        lines.append("")

        // What the balancer could not fix.
        var limits = [String]()
        let short = speech.filter { decision in
            guard let after = decision.levelAfter else { return false }
            return targets.speech - after > 3
        }
        if !short.isEmpty {
            limits.append("\(short.count) speech clips are still more than 3 dB quiet (peaks, noise, or no clear words held them back):")
            limits += short.sorted { ($0.levelAfter ?? 0) < ($1.levelAfter ?? 0) }.prefix(15).map {
                "    \(time($0.clip.start))  \($0.clip.name)  \(String(format: "%.0f", targets.speech - ($0.levelAfter ?? 0))) dB under\($0.note.isEmpty ? "" : " (\($0.note))")"
            }
        }
        let distorted = decisions.filter { ($0.kind == .speech || $0.kind == .ambience) && ($0.levels?.peak ?? -99) >= -0.2 }
        if !distorted.isEmpty {
            let total = distorted.reduce(0.0) { $0 + seconds($1.clip.frames) }
            limits.append("\(distorted.count) clips (\(Int(total / 60)) min \(Int(total) % 60) s) hit full level in the recording itself. Lowering them does not remove that distortion.")
        }
        let uneven = speech.filter { ($0.levels?.spread ?? 0) >= 8 && seconds($0.clip.frames) >= 3 }
        if !uneven.isEmpty {
            limits.append("\(uneven.count) clips have a quiet part and a loud part inside one clip. A range adjustment or a cut would even them out:")
            limits += uneven.prefix(10).map { "    \(time($0.clip.start))  \($0.clip.name)  \(String(format: "%.0f", $0.levels?.spread ?? 0)) dB apart" }
        }
        let untouched = decisions.filter { !$0.note.isEmpty && $0.kind == .skipped }
        if !untouched.isEmpty { limits += untouched.prefix(10).map { "\(time($0.clip.start))  \($0.clip.name): \($0.note)" } }
        if !offline.isEmpty { limits.append("Media not found for: " + offline.prefix(10).joined(separator: ", ")) }
        if !limits.isEmpty { lines.append("NOT FIXED BY THIS"); lines += limits; lines.append("") }

        // Review of the edit.
        var review = [String]()
        let main = timeline.clips.filter { $0.row == .main }
        if timeline.gaps > 0 { review.append("\(timeline.gaps) gap clips in the main storyline.") }
        let flashes = main.filter { $0.frames <= 10 }
        if !flashes.isEmpty { review.append("\(flashes.count) clips of 10 frames or fewer: " + flashes.prefix(14).map { "\(time($0.start)) (\($0.frames)f)" }.joined(separator: ", ")) }
        let auditions = main.filter(\.audition)
        if !auditions.isEmpty { review.append("\(auditions.count) auditions not finalized: " + auditions.map { time($0.start) }.joined(separator: ", ")) }
        // The same stretch of a file used twice.
        var byFile = [String: [MixClip]]()
        let stills: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "tif", "tiff", "gif", "psd", "bmp"]
        for clip in timeline.clips where !clip.audioOnly && !clip.retimed {
            // A still image has no footage to repeat.
            guard let path = clip.media?.relativePath, !stills.contains((path as NSString).pathExtension.lowercased()) else { continue }
            byFile[path, default: []].append(clip)
        }
        var repeats = [String]()
        for (_, clips) in byFile {
            let sorted = clips.sorted { $0.sourceStart < $1.sourceStart }
            for (index, first) in sorted.enumerated() {
                for second in sorted[(index + 1)...] {
                    let overlap = min(first.sourceStart + seconds(first.frames), second.sourceStart + seconds(second.frames)) - max(first.sourceStart, second.sourceStart)
                    if overlap >= timeline.frameSeconds * 0.9 { repeats.append("    \(Int((overlap / timeline.frameSeconds).rounded())) frames of \(first.name) appear at both \(time(min(first.start, second.start))) and \(time(max(first.start, second.start)))") }
                }
            }
        }
        if !repeats.isEmpty { review.append("\(repeats.count) places reuse the same footage:"); review += repeats.sorted().prefix(15) }
        let titles = timeline.titles.sorted { $0.start < $1.start }
        var collisions = [String]()
        for (index, first) in titles.enumerated() {
            for second in titles[(index + 1)...] {
                if second.start >= first.start + first.frames { break }
                collisions.append("    \(time(second.start))  \(first.text.prefix(36)) / \(second.text.prefix(36))")
            }
        }
        if !collisions.isEmpty { review.append("\(collisions.count) pairs of titles are on screen at the same time:"); review += collisions.prefix(12) }
        let past = timeline.titles.filter { $0.start + $0.frames > timeline.totalFrames + 1 }
        if !past.isEmpty { review.append("\(past.count) titles run past the end of the project.") }
        // Stereo trouble a level change cannot fix.
        let heard = decisions.filter { $0.kind == .speech || $0.kind == .ambience || $0.kind == .music }
        let oneSided = heard.filter { $0.levels?.side != nil }.sorted { $0.clip.start < $1.clip.start }
        if !oneSided.isEmpty {
            review.append("\(oneSided.count) clips have sound on one side only. Set their channels to Dual Mono in the Audio inspector to hear them on both sides:")
            review += oneSided.prefix(12).map { "    \(time($0.clip.start))  \($0.clip.name)  \($0.levels?.side?.rawValue ?? "") only" }
        }
        let cancelling = heard.filter { $0.levels?.outOfPhase == true }.sorted { $0.clip.start < $1.clip.start }
        if !cancelling.isEmpty {
            review.append("\(cancelling.count) clips have left and right out of phase. They nearly vanish on a phone speaker:")
            review += cancelling.prefix(12).map { "    \(time($0.clip.start))  \($0.clip.name)" }
        }
        lines.append("REVIEW OF THE EDIT")
        lines += review.isEmpty ? ["Nothing found: no gaps, flash clips, reused footage, overlapping titles, or one-sided sound."] : review
        lines.append("")

        // Every change, for reference.
        let changed = decisions.filter { $0.change != 0 || $0.gain != 0 || $0.loudnessOff }.sorted { $0.clip.start < $1.clip.start }
        lines.append("EVERY CHANGE (\(changed.count))")
        for decision in changed {
            var parts = [String]()
            if decision.change != 0 { parts.append(String(format: "volume %+.1f → %+.1f dB", decision.clip.volume, decision.volumeAfter)) }
            if decision.gain != 0 { parts.append("Gain +\(decision.gain) dB") }
            if decision.loudnessOff { parts.append("Loudness off") }
            if decision.kind == .music, !decision.note.isEmpty { parts.append(decision.note) }
            lines.append("\(time(decision.clip.start))  \(decision.kind.rawValue)  \(decision.clip.name): " + parts.joined(separator: ", "))
        }
        lines.append("")
        lines.append("To put everything back: Final Cut Pro › Services › Undo Audio Balance.")
        return lines.joined(separator: "\n") + "\n"
    }
}
