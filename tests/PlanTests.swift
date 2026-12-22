import AppKit

/// Checks for what a balance plans and what its report says, on made-up clips and measurements.
/// Build and run it with the command for tests/MixTests.swift in AGENTS.md, under "Checks", with this file in its place.
@main struct PlanTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message)") }
    }

    static let frame = 1.0 / 30
    static let targets = MixTargets(defaults: UserDefaults(suiteName: "fcp-audio-master-tests-\(UUID().uuidString)")!)

    /// A clip of ten seconds unless told otherwise. `sound` makes it a sound file with no picture.
    static func clip(_ name: String, _ file: String, at start: Int = 0, frames: Int = 300, volume: Double = 0, sound: Bool = false) -> MixClip {
        var clip = MixClip(id: name, name: name, row: sound ? .connected : .main, start: start, frames: frames)
        clip.volume = volume
        clip.audioOnly = sound
        clip.media = MediaReference(relativePath: file, fileSize: 1)
        return clip
    }

    /// Ten seconds of phrases with pauses between them, as measured.
    static func measured(_ loud: Double, floor: Double, peak: Double, oneChannel: Bool = false) -> ClipLevels {
        var levels = ClipLevels(peak: peak, trimmedPeak: peak - 2, loud: loud, floor: floor, count: 200, spread: 0, voice: loud - 4.5)
        levels.windows = (0..<200).map { ($0 / 20) % 4 == 0 ? Float(floor) : Float(loud - 1) }
        levels.oneChannel = oneChannel
        return levels
    }

    /// The plan Balance Project Audio makes.
    static func voices(_ clips: [MixClip], _ levels: [String: ClipLevels], _ wanted: BalanceLevels = BalanceLevels()) -> [MixDecision] {
        MixPlanner.limit(LoudnessPlanner.plan(MixPlanner.decideAll(clips, levels: levels, frameSeconds: frame, targets: targets), frameSeconds: frame, wanted: wanted), to: .voices)
    }

    /// The plan Balance Project Music makes, and the targets it worked to: set under the speech when a level is found for it.
    static func music(_ clips: [MixClip], _ levels: [String: ClipLevels]) -> (decisions: [MixDecision], targets: MixTargets) {
        var aimed = targets
        if let played = LoudnessPlanner.speechLevel(clips, levels: levels, frameSeconds: frame) {
            aimed.speech = played
            aimed.music = played - (targets.speech - targets.music)
        }
        return (MixPlanner.limit(MixPlanner.decideAll(clips, levels: levels, frameSeconds: frame, targets: aimed), to: .music), aimed)
    }

    static func report(_ decisions: [MixDecision], _ aimed: MixTargets = targets, scope: BalanceScope, offline: [String] = []) -> String {
        var timeline = MixTimeline(frame: RationalTime(1, 30))
        timeline.clips = decisions.map(\.clip)
        timeline.totalFrames = 99_999
        return MixReport.text(project: "Test", timeline: timeline, decisions: decisions, gains: [:], offline: offline, notes: [], targets: aimed, scope: scope)
    }

    static func main() async {
        speedChanges()
        print(failures == 0 ? "All plan checks passed." : "\(failures) plan checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    /// Clips with a speed change: what they are planned from, and when the speech level counts them.
    static func speedChanges() {
        // Dialogue recorded on one channel and on two, and a shot from a recording that is nowhere at normal speed.
        var clips = [MixClip](), levels = [String: ClipLevels]()
        for index in 0..<4 {
            clips += [clip("mono\(index)", "mono.mov", at: index * 300), clip("cam\(index)", "cam.mov", at: 1200 + index * 300)]
            levels["mono\(index)"] = measured(-25, floor: -60, peak: -10, oneChannel: true)
            levels["cam\(index)"] = measured(-22, floor: -55, peak: -8)
        }
        var fast = clip("fast", "broll.mov", at: 2400)
        fast.retimed = true
        levels["fast"] = measured(-45, floor: -47, peak: -30)
        let shot = voices(clips + [fast], levels).last!
        expect(shot.loudness == nil && !shot.loudnessNew && shot.change == 0, "a sped-up shot with only room noise is left alone: Amount \(shot.loudness?.amount ?? -1), change \(shot.change)")
        expect(report(voices(clips + [fast], levels), scope: .voices).contains("Left alone: 1 clip with no speech"), "and the report counts it with the clips without speech")

        // One with speech in it is planned as the same clip at normal speed would be, on one channel as on two.
        for oneChannel in [false, true] {
            levels["fast"] = measured(-30, floor: -62, peak: -14, oneChannel: oneChannel)
            var plain = fast
            plain.retimed = false
            let own = voices(clips + [fast], levels).last!, same = voices(clips + [plain], levels).last!
            expect(own.loudness != nil && own.loudness == same.loudness && own.volumeAfter == same.volumeAfter, "a sped-up clip of talk is planned from its own sound: \(String(describing: own.loudness)) against \(String(describing: same.loudness))")
            expect(own.volumeAfter == (oneChannel ? 1 : -4), "its volume follows its own channels: \(own.volumeAfter)")
        }

        // From a recording that is used at normal speed too it takes the middle Amount there, as before, whatever it measures.
        for (file, oneChannel) in [("mono.mov", true), ("cam.mov", false)] {
            fast.media = MediaReference(relativePath: file, fileSize: 1)
            for heard in [measured(-45, floor: -47, peak: -30, oneChannel: oneChannel), nil] {
                levels["fast"] = heard
                let plan = voices(clips + [fast], levels), beside = plan.first { $0.clip.mediaKey == fast.mediaKey }!
                expect(plan.last!.loudness?.amount == beside.loudness?.amount && plan.last!.loudness?.amount != nil && plan.last!.volumeAfter == (oneChannel ? 1 : -4), "a sped-up clip goes with its own recording: \(String(describing: plan.last!.loudness))")
            }
        }

        // The whole talk sped up, on clips 4 dB apart from one to the next: planned as at normal speed, and the music is set under it.
        var talk = [MixClip]()
        levels = ["song": measured(-12, floor: -18, peak: -1)]
        for index in 0..<5 {
            talk.append(clip("talk\(index)", "talk.mov", at: index * 300))
            levels["talk\(index)"] = measured(-22 - Double(index) * 4, floor: -60, peak: -8)
        }
        // The last has no pause in it, so no floor of its own: the recording's counts, as for any other clip.
        levels["talk4"]?.floor = -47
        var sped = talk
        for index in sped.indices { sped[index].retimed = true }
        let atSpeed = voices(sped, levels), normal = voices(talk, levels)
        expect(atSpeed.allSatisfy { $0.loudnessNew } && atSpeed.map(\.loudness) == normal.map(\.loudness), "talk that is all sped up is balanced: \(atSpeed.map { $0.loudness?.amount ?? -1 }) against \(normal.map { $0.loudness?.amount ?? -1 })")
        let level = LoudnessPlanner.speechLevel(sped, levels: levels, frameSeconds: frame)
        expect(level != nil && level == LoudnessPlanner.speechLevel(talk, levels: levels, frameSeconds: frame), "and has a speech level: \(level ?? 0)")
        // With talk at normal speed beside it, only that counts.
        sped[0].retimed = false
        expect(LoudnessPlanner.speechLevel(sped, levels: levels, frameSeconds: frame) == LoudnessPlanner.speechLevel([talk[0]], levels: levels, frameSeconds: frame), "sped-up clips do not count beside others")
    }
}
