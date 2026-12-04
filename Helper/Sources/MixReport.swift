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

    /// A number with its noun: "1 clip", "3 clips".
    static func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }

    /// One line per clip with what was measured and what was decided, tab-separated. For checking the balancer's work.
    static func table(_ decisions: [MixDecision]) -> String {
        func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "" }
        var lines = ["id\tstart\tframes\tname\trow\trole\tkind\tvolume\tgain\tloud\tfloor\tpeak\ttrimmed\tsustained\tspread\tpresence\tstereo\tchange\tshortfall\tnote\trides\tstretches"]
        for decision in decisions.sorted(by: { $0.clip.start < $1.clip.start }) {
            let clip = decision.clip, measured = decision.levels
            let stereo = measured?.side.map { "\($0.rawValue) only" } ?? (measured?.outOfPhase == true ? "out of phase" : "")
            lines.append([
                clip.id, String(clip.start), String(clip.frames), clip.name, clip.row.rawValue, clip.role ?? "", decision.kind.rawValue,
                number(clip.volume), number(clip.gain), number(measured?.loud), number(measured?.floor), number(measured?.peak),
                number(measured?.trimmedPeak), number(measured?.sustainedPeak), number(measured?.spread), number(measured?.presence), stereo,
                String(decision.change), number(decision.shortfall), decision.note,
                decision.rides.map { String(format: "%.1f-%.1f:%+.0f", $0.start, $0.end, $0.volume) }.joined(separator: " "),
                decision.stretchNotes.joined(separator: " | "),
            ].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `origin` and `dropFrame` describe the project's timecode, when known, so the times match Final Cut's display.
    static func text(project: String, timeline: MixTimeline, decisions: [MixDecision], gains: [String: Int], offline: [String], notes: [String], targets: MixTargets,
                     origin: Int = 0, dropFrame: Bool = false, scope: BalanceScope = .voices) -> String {
        let rate = max(timeline.rate, 1)
        func time(_ frame: Int) -> String { timecode(frame: frame, rate: rate, origin: origin, dropFrame: dropFrame) }
        func seconds(_ frames: Int) -> Double { Double(frames) * timeline.frameSeconds }
        var lines = ["\(scope == .music ? "MUSIC" : "AUDIO") BALANCE: \(project)", DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short), ""]
        lines += notes.map { "• " + $0 }
        if !notes.isEmpty { lines.append("") }

        // What changed.
        let speech = decisions.filter { $0.kind == .speech }
        let music = decisions.filter { $0.kind == .music }
        let raised = speech.filter { $0.change > 0 }.count, lowered = speech.filter { $0.change < 0 }.count
        let level = speech.compactMap(\.levelAfter)
        // A clip evened out inside counts as on the level when most of its stretches of speech are.
        let ridden = speech.filter { $0.rides.count > 1 }
        // With evening out switched off, clips evened out earlier are put back on one volume.
        let flattened = decisions.filter { $0.rideIsNew && $0.rides.count == 1 }
        let riddenOnTarget = ridden.filter { decision in decision.stretchOffsets.filter { abs($0) <= 3 }.count * 2 >= max(1, decision.stretchOffsets.count) }.count
        let onTarget = level.filter { abs($0 - targets.speech) <= 3 }.count + riddenOnTarget
        lines.append("WHAT CHANGED")
        if scope == .voices { lines.append("Speech: \(count(speech.count, "clip")). \(raised) raised, \(lowered) lowered. \(onTarget) \(onTarget == 1 ? "is" : "are") within 3 dB of the same level.") }
        let leaned = music.filter { $0.note.contains("voice range") }.count
        let matched = music.filter { $0.note.contains("match the rest") }.count
        let musicLine = "Music: \(count(music.count, "clip")), \(music.filter { $0.change != 0 }.count) changed, set about \(Int((targets.speech - targets.music).rounded())) dB under the speech\(leaned > 0 ? ", with \(leaned) adjusted for how much \(leaned == 1 ? "it sits" : "they sit") in the voice range" : "")\(matched > 0 ? ", and \(count(matched, "piece")) set to match the rest of \(matched == 1 ? "its track" : "their tracks")" : "")."
        if scope == .music {
            // The music command's report: what it set, and that it touched nothing else.
            lines.append(musicLine)
            lines.append("Voices and every other clip were left exactly as they are. Balance Project Audio sets those.")
            let spoken = decisions.filter { $0.clip.narration }
            if !spoken.isEmpty { lines.append("\(count(spoken.count, "sound file")) \(spoken.count == 1 ? "is" : "are") someone talking, not music, and \(spoken.count == 1 ? "was" : "were") left alone too: " + spoken.prefix(6).map(\.clip.name).joined(separator: ", ") + ".") }
            lines.append("")
            let moved = music.filter { $0.change != 0 }.sorted { $0.clip.start < $1.clip.start }
            lines.append("EVERY CHANGE (\(moved.count))")
            for decision in moved {
                lines.append("\(time(decision.clip.start))  music  \(decision.clip.name): " + String(format: "volume %+.1f → %+.1f dB", decision.clip.volume, decision.volumeAfter) + (decision.note.isEmpty ? "" : ", \(decision.note)"))
            }
            lines.append("")
            lines.append("To put everything back: Final Cut Pro › Services › Undo Audio Balance.")
            return lines.joined(separator: "\n") + "\n"
        }
        // The audio command leaves music alone, and says so.
        if !music.isEmpty { lines.append("Music: \(count(music.count, "clip")), left exactly as \(music.count == 1 ? "it is" : "they are"). Balance Project Music sets \(music.count == 1 ? "it" : "them").") }
        if !ridden.isEmpty {
            let stretches = ridden.flatMap(\.stretchOffsets)
            let near = stretches.filter { abs($0) <= 3 }.count
            lines.append("Evened out inside: \(count(ridden.count, "clip")) had quiet parts and loud parts. \(ridden.count == 1 ? "Its" : "Their") \(count(stretches.count, "stretch").replacingOccurrences(of: "stretchs", with: "stretches")) of speech were each given their own volume, and \(near) \(near == 1 ? "is" : "are") within 3 dB of the same level. The volume moves between them in the pauses, as keyframes on the clip.")
        }
        if !flattened.isEmpty {
            lines.append("One volume again: \(count(flattened.count, "clip")) evened out inside on an earlier run \(flattened.count == 1 ? "was" : "were") put back on one volume, because evening out is switched off.")
        }
        let narration = speech.filter(\.clip.narration)
        if !narration.isEmpty {
            lines.append("Narration: \(count(narration.count, "sound file")) \(narration.count == 1 ? "is" : "are") someone talking, balanced as speech, not as music: " + narration.prefix(6).map { "\($0.clip.name) at \(time($0.clip.start))" }.joined(separator: ", ") + ".")
        }
        let ambience = decisions.filter { $0.kind == .ambience }
        lines.append("Clips without speech: \(ambience.count), \(ambience.filter { $0.change != 0 }.count) lowered, none raised.")
        if !gains.isEmpty { lines.append("Extra gain: \(count(gains.count, "quiet clip")) already at +12 dB got a Gain effect, because speech was recognized there.") }
        // Clips whose very loudest instants now pass full level. Said plainly, because Final Cut's meters will show it.
        let clicks = decisions.filter { decision in
            guard decision.kind == .speech || decision.kind == .ambience, let measured = decision.levels else { return false }
            // A clip evened out inside: its highest volume is the one that could carry a click over.
            if decision.rideIsNew, let highest = decision.rides.map(\.volume).max() { return measured.peak + highest + (decision.clip.gain ?? 0) > 0 }
            guard decision.change > 0 || decision.gain > 0 else { return false }
            return measured.peak + decision.volumeAfter + Double(decision.gain) + (decision.clip.gain ?? 0) > 0
        }.count
        if clicks > 0 {
            lines.append("Brief clicks: in \(count(clicks, "clip")) the sharpest instants (taps, bumps, hard consonants: a hundredth of a second in a whole clip) now pass full level and will be clipped. That is too brief to hear. Holding the whole clip down for them left the speech too quiet.")
        }
        let loud = decisions.filter(\.loudnessOff).count
        if loud > 0 { lines.append("Loudness: switched off on \(count(loud, "clip")), to measure and match \(loud == 1 ? "it" : "them") to the rest.") }
        lines.append("")

        // What the balancer could not fix.
        var limits = [String]()
        let short = speech.filter { decision in
            guard let after = decision.levelAfter else { return false }
            return targets.speech - after > 3
        }
        if !short.isEmpty {
            limits.append("\(count(short.count, "speech clip")) \(short.count == 1 ? "is" : "are") still more than 3 dB quiet (peaks, noise, or no clear words held \(short.count == 1 ? "it" : "them") back):")
            limits += short.sorted { ($0.levelAfter ?? 0) < ($1.levelAfter ?? 0) }.prefix(15).map {
                "    \(time($0.clip.start))  \($0.clip.name)  \(String(format: "%.0f", targets.speech - ($0.levelAfter ?? 0))) dB under\($0.note.isEmpty ? "" : " (\($0.note))")"
            }
        }
        let distorted = decisions.filter { ($0.kind == .speech || $0.kind == .ambience) && ($0.levels?.peak ?? -99) >= -0.2 }
        if !distorted.isEmpty {
            let total = distorted.reduce(0.0) { $0 + seconds($1.clip.frames) }
            limits.append("\(count(distorted.count, "clip")) (\(Int(total / 60)) min \(Int(total) % 60) s) hit full level in the recording itself. Lowering \(distorted.count == 1 ? "it" : "them") does not remove that distortion.")
        }
        let uneven = speech.filter { $0.rides.isEmpty && ($0.levels?.spread ?? 0) >= 8 && seconds($0.clip.frames) >= 3 }
        // Stretches the evening out could not bring up: at Final Cut's +12 dB limit, or held by their own peaks or noise.
        let faint = ridden.map { ($0, $0.stretchOffsets.filter { $0 < -3 }.count) }.filter { $0.1 > 0 }
        if !faint.isEmpty {
            let total = faint.reduce(0) { $0 + $1.1 }
            limits.append("\(count(total, "stretch").replacingOccurrences(of: "stretchs", with: "stretches")) of speech in \(count(faint.count, "clip")) evened out inside \(total == 1 ? "is" : "are") still more than 3 dB quiet (Final Cut's +12 dB limit, peaks or noise held \(total == 1 ? "it" : "them") back):")
            limits += faint.prefix(10).map { "    \(time($0.0.clip.start))  \($0.0.clip.name)  \($0.1) of \($0.0.stretchOffsets.count)" }
        }
        if !uneven.isEmpty {
            limits.append("\(count(uneven.count, "clip")) \(uneven.count == 1 ? "has" : "have") a quiet part and a loud part. A range adjustment or a cut would even \(uneven.count == 1 ? "it" : "them") out:")
            limits += uneven.prefix(10).map { "    \(time($0.clip.start))  \($0.clip.name)  \(String(format: "%.0f", $0.levels?.spread ?? 0)) dB apart" }
        }
        let untouched = decisions.filter { !$0.note.isEmpty && $0.kind == .skipped }
        if !untouched.isEmpty { limits += untouched.prefix(10).map { "\(time($0.clip.start))  \($0.clip.name): \($0.note)" } }
        if !offline.isEmpty { limits.append("Media not found for: " + offline.prefix(10).joined(separator: ", ")) }
        if !limits.isEmpty { lines.append("NOT FIXED BY THIS"); lines += limits; lines.append("") }

        // Review of the edit.
        var review = [String]()
        let main = timeline.clips.filter { $0.row == .main }
        if timeline.gaps > 0 { review.append("\(count(timeline.gaps, "gap clip")) in the main storyline.") }
        let flashes = main.filter { $0.frames <= 10 }
        if !flashes.isEmpty { review.append("\(count(flashes.count, "clip")) of 10 frames or fewer: " + flashes.prefix(14).map { "\(time($0.start)) (\($0.frames)f)" }.joined(separator: ", ")) }
        let auditions = main.filter(\.audition)
        if !auditions.isEmpty { review.append("\(count(auditions.count, "audition")) not finalized: " + auditions.map { time($0.start) }.joined(separator: ", ")) }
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
        if !repeats.isEmpty { review.append("\(count(repeats.count, "place")) \(repeats.count == 1 ? "reuses" : "reuse") the same footage:"); review += repeats.sorted().prefix(15) }
        let titles = timeline.titles.sorted { $0.start < $1.start }
        var collisions = [String]()
        for (index, first) in titles.enumerated() {
            for second in titles[(index + 1)...] {
                if second.start >= first.start + first.frames { break }
                collisions.append("    \(time(second.start))  \(first.text.prefix(36)) / \(second.text.prefix(36))")
            }
        }
        if !collisions.isEmpty { review.append("\(collisions.count) \(collisions.count == 1 ? "pair of titles is" : "pairs of titles are") on screen at the same time:"); review += collisions.prefix(12) }
        let past = timeline.titles.filter { $0.start + $0.frames > timeline.totalFrames + 1 }
        if !past.isEmpty { review.append("\(count(past.count, "title")) \(past.count == 1 ? "runs" : "run") past the end of the project.") }
        // Stereo trouble a level change cannot fix.
        let heard = decisions.filter { $0.kind == .speech || $0.kind == .ambience || $0.kind == .music }
        let oneSided = heard.filter { $0.levels?.side != nil }.sorted { $0.clip.start < $1.clip.start }
        if !oneSided.isEmpty {
            review.append("\(count(oneSided.count, "clip")) \(oneSided.count == 1 ? "has" : "have") sound on one side only. Set the channels to Dual Mono in the Audio inspector to hear \(oneSided.count == 1 ? "it" : "them") on both sides:")
            review += oneSided.prefix(12).map { "    \(time($0.clip.start))  \($0.clip.name)  \($0.levels?.side?.rawValue ?? "") only" }
        }
        let cancelling = heard.filter { $0.levels?.outOfPhase == true }.sorted { $0.clip.start < $1.clip.start }
        if !cancelling.isEmpty {
            review.append("\(count(cancelling.count, "clip")) \(cancelling.count == 1 ? "has" : "have") left and right out of phase, and nearly \(cancelling.count == 1 ? "vanishes" : "vanish") on a phone speaker:")
            review += cancelling.prefix(12).map { "    \(time($0.clip.start))  \($0.clip.name)" }
        }
        lines.append("REVIEW OF THE EDIT")
        lines += review.isEmpty ? ["Nothing found: no gaps, flash clips, reused footage, overlapping titles, or one-sided sound."] : review
        lines.append("")

        // Every change, for reference.
        let changed = decisions.filter { $0.change != 0 || $0.gain != 0 || $0.loudnessOff || $0.rideIsNew }.sorted { $0.clip.start < $1.clip.start }
        func within(_ seconds: Double) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
        lines.append("EVERY CHANGE (\(changed.count))")
        for decision in changed {
            var parts = [String]()
            if decision.change != 0 { parts.append(String(format: "volume %+.1f → %+.1f dB", decision.clip.volume, decision.volumeAfter)) }
            if decision.rideIsNew, decision.rides.count == 1 {
                parts.append(String(format: "one volume again, %+.1f dB", decision.rides[0].volume))
            } else if decision.rideIsNew {
                // Times are counted from the start of the clip.
                let steps = decision.rides.prefix(8).map { "\(within($0.start)) \(String(format: "%+.0f", $0.volume))" }.joined(separator: ", ")
                parts.append("volume by part, in dB from \(String(format: "%+.1f", decision.clip.volume)): \(steps)\(decision.rides.count > 8 ? ", and \(decision.rides.count - 8) more" : "")")
            }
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
