import Foundation

/// What a voices balance sets on one clip: Final Cut's Loudness enhancement, and the clip's volume to go with it.
struct LoudnessSetting: Equatable {
    /// Loudness Amount, 0 to 100.
    var amount: Int
    /// Loudness Uniformity. Always 100: Uniformity is what makes every part of the clip come out alike.
    var uniformity = 100
    /// Clip volume in decibels. It only places the result under the limiter level, and is the same for every clip
    /// with the same number of channels.
    var volume: Double
    /// The Amount the clip's speech asked for, before it was held back for the clip's background.
    var wanted: Int
    /// Where the clip's speech peaks are expected on Final Cut's meters.
    var expectedPeak: Double
    var heldBack: Bool { amount < wanted }
}

/// What Final Cut's Loudness enhancement does to a sound, measured.
///
/// Loudness is a compressor. Amount sets the level above which it works (minus half the Amount, in dB), Uniformity how
/// hard. With Uniformity at 100, sound under that level gets a flat gain that grows with the Amount, and sound above it
/// tops out: at -6.2 on the meters for a one-channel clip at volume 0, 6 dB higher for a two-channel clip, which is not
/// played 6 dB down afterwards. So with enough Amount every voice ends at the same level, however it was recorded.
/// With Amount 0 nothing happens at all, whatever the Uniformity.
///
/// The table is an export of a tone in 3 dB steps played through Loudness at five Amounts (`Tools/qa/loudness-curve.tsv`,
/// Final Cut Pro 13.0). A voice's peaks come out where a tone of that level does: within half a dB on 295 real clips.
enum LoudnessCurve {
    /// Level in, in the file: -60 to 0 dBFS in steps of 3.
    static let first = -60.0, step = 3.0
    /// Level out on the meters, for a one-channel clip at volume 0, by Amount.
    static let out: [Int: [Double]] = [
        0: [-63.6, -60.6, -57.6, -54.6, -51.6, -48.6, -45.6, -42.6, -39.6, -36.6, -33.6, -30.6, -27.6, -24.6, -21.6, -18.6, -15.6, -12.6, -9.6, -7.6, -6.4],
        25: [-53.5, -50.4, -47.4, -44.5, -41.5, -38.4, -35.4, -32.4, -29.4, -26.4, -23.4, -20.4, -17.4, -14.4, -11.5, -9.6, -8.3, -7.5, -6.9, -6.5, -6.2],
        50: [-41.8, -38.8, -35.8, -32.8, -29.8, -26.8, -23.8, -20.8, -17.8, -14.8, -11.9, -10.1, -9.0, -8.2, -7.7, -7.3, -6.9, -6.7, -6.5, -6.3, -6.2],
        75: [-29.8, -26.8, -23.8, -20.8, -17.8, -14.8, -12.1, -10.4, -9.4, -8.6, -8.1, -7.7, -7.4, -7.2, -7.0, -6.8, -6.6, -6.5, -6.4, -6.3, -6.2],
        100: [-17.8, -14.9, -12.2, -10.6, -9.7, -8.9, -8.5, -8.0, -7.8, -7.6, -7.4, -7.2, -7.1, -6.9, -6.8, -6.7, -6.6, -6.5, -6.4, -6.3, -6.2],
    ]
    static let amounts = [0, 25, 50, 75, 100]
    /// The highest a steady sound comes out, on that scale.
    static let top = -6.2
    /// How far over the top a hard click gets (measured: -5.1 for one channel).
    static let overshoot = 1.1

    private static func at(_ amount: Int, _ level: Double) -> Double {
        let table = out[amount]!
        let position = (level - first) / step
        // Under the table everything gets the same flat gain. Over it, the top.
        if position <= 0 { return table[0] + (level - first) }
        if position >= Double(table.count - 1) { return table[table.count - 1] }
        let index = Int(position)
        return table[index] + (table[index + 1] - table[index]) * (position - Double(index))
    }

    /// The level out for a level in, at any Amount, with Uniformity at 100.
    static func level(_ level: Double, amount: Double) -> Double {
        let amount = max(0, min(100, amount))
        for (low, high) in zip(amounts, amounts.dropFirst()) where amount <= Double(high) {
            let share = (amount - Double(low)) / Double(high - low)
            return at(low, level) + (at(high, level) - at(low, level)) * share
        }
        return at(100, level)
    }

    /// The smallest Amount that brings a level in up to a level out. 100 when none does.
    static func amount(for level: Double, reaching target: Double) -> Int {
        (0...100).first { self.level(level, amount: Double($0)) >= target } ?? 100
    }
}

/// Plans a voices balance: for each clip of dialogue, the Loudness Amount that brings its speech up to where Loudness
/// tops out, and the volume that puts that top at the limiter level.
///
/// This is what was done by hand, and liked, on one of the user's projects in December 2026: clip-to-clip loudness went
/// from 24 dB apart to under 5, speech peaks to a median of -5.7 on the meters, with nothing above -4.0.
enum LoudnessPlanner {
    /// How far a voice's peaks stand above its louder moments, per channel.
    static let crest = 11.5
    /// A clip's background is not brought up past this, measured like the louder moments, as it plays.
    static let background = -24.0
    /// The quietest stretch of speech in a clip decides its Amount, so the lows come up too, but never one more than
    /// this far under the clip's own level.
    static let reach = 8.0
    /// With the default levels, speech peaks 1.5 dB under the limiter, the Amount brings a voice to this on the curve's scale.
    static let usual = -7.2
    /// An Amount this close to the planned one is left as it is.
    static let near = 2.0

    /// The volume that puts the top of Loudness at the limiter level. Whole decibels, never over the limit.
    static func volume(oneChannel: Bool, limit: Double) -> Double {
        // On the meters a click tops out at -5.1 for one channel and 0.0 for two (measured: the highest peak of 295
        // two-channel clips at volume -4 was -4.0).
        let top = oneChannel ? LoudnessCurve.top + LoudnessCurve.overshoot : 0.0
        return max(-24, min(12, (limit - top + 0.05).rounded(.down)))
    }

    /// The level on the curve's scale that the Amount should bring speech peaks to, for the two levels asked for.
    static func target(_ levels: BalanceLevels) -> Double {
        // The nearer the speech level is to the limiter, the further into the top the voice is pushed. It cannot be
        // pushed all the way: the last few tenths cost a great deal of Amount, and of background with it.
        max(-14, min(LoudnessCurve.top - 0.7, usual + (levels.speech - levels.limit + 1.5)))
    }

    /// Whether a clip is dialogue that Loudness should level. Music, sound effects, muted and silent clips are not,
    /// and neither is steady sound with no speech in it.
    static func isDialogue(_ clip: MixClip, levels: ClipLevels?, seconds: Double) -> Bool {
        guard clip.hasAudio, !clip.muted, clip.role != "music", !(clip.audioOnly && !clip.narration), let levels else { return false }
        guard levels.loud >= -50 else { return false }
        if clip.narration { return true }
        // A short clip has no pause to show a floor. Longer sound that never rises clear of its floor is not speech.
        let clear = clip.row == .main ? 6.0 : 9.0
        return levels.loud - levels.floor >= clear || (clip.row == .main && seconds <= 1.0)
    }

    /// The settings for every clip of dialogue, by clip identifier.
    static func settings(for clips: [MixClip], levels: [String: ClipLevels], frameSeconds: Double, wanted: BalanceLevels) -> [String: LoudnessSetting] {
        let target = self.target(wanted)
        // The recordings with dialogue at normal speed. A clip with a speed change goes by those clips, and only by those.
        let spoken = Set(clips.filter { !$0.retimed && isDialogue($0, levels: levels[$0.id], seconds: Double($0.frames) * frameSeconds) }.compactMap(\.mediaKey))
        // A recording's own background: the middle floor of the clips cut from it. A clip with no pause in it has no
        // floor of its own, only the quietest part of its speech.
        var floors = [String: [Double]]()
        for clip in clips {
            guard let key = clip.mediaKey, let measured = levels[clip.id], measured.loud > -50, !clip.retimed || !spoken.contains(key) else { continue }
            floors[key, default: []].append(measured.floor)
        }
        func middle(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        var result = [String: LoudnessSetting]()
        var late = [MixClip]()
        for clip in clips {
            let seconds = Double(clip.frames) * frameSeconds
            // A clip with a speed change starts somewhere else in its media than the timeline says, so what was measured
            // is not what it plays. It gets the Amount of its neighbours from the same recording, below. With none at
            // normal speed it is planned like any other clip: what was measured is still a stretch of its own recording.
            // Until 3.4.2 it then got the middle Amount of the whole timeline and the volume of any clip that came to
            // hand, also when it held no speech, and a talk that was sped up throughout was not balanced at all.
            if clip.retimed, clip.hasAudio, !clip.muted, clip.role != "music", !clip.audioOnly, let key = clip.mediaKey, spoken.contains(key) { late.append(clip); continue }
            guard let measured = levels[clip.id], isDialogue(clip, levels: measured, seconds: seconds) else { continue }
            // The quietest real stretch of speech, a second or longer.
            var lowest = measured.loud
            for stretch in RidePlanner.stretches(windows: measured.windows, loud: measured.loud, floor: measured.floor) where stretch.seconds >= 1 {
                let from = Int(stretch.start / ClipLevels.window), to = min(measured.windows.count, Int(stretch.end / ClipLevels.window))
                guard to > from else { continue }
                let inside = measured.windows[from..<to].sorted()
                lowest = min(lowest, Double(inside[min(inside.count - 1, Int(Double(inside.count) * 0.9))]))
            }
            let used = max(lowest, measured.loud - reach)
            // Per channel, as it is in the file: a two-channel clip's loudness adds both sides, and a one-channel clip
            // is measured as it plays, 3 dB under its file.
            let perChannel = measured.oneChannel ? used + 3.01 : used - 3.01
            let volume = self.volume(oneChannel: measured.oneChannel, limit: wanted.limit)
            let played = (measured.oneChannel ? 0 : 6.02) + volume
            var amount = LoudnessCurve.amount(for: perChannel + crest, reaching: target)
            let asked = amount
            // The background, as a steady sound per channel.
            let floor = min(measured.floor, clip.mediaKey.flatMap { middle(floors[$0] ?? []) } ?? measured.floor) + (measured.oneChannel ? 6.02 : 0)
            while amount > 0, LoudnessCurve.level(floor, amount: Double(amount)) + played > background { amount -= 1 }
            // Speech came out 0.3 dB under the curve on real clips.
            let expected = LoudnessCurve.level(perChannel + crest, amount: Double(amount)) + played - 0.3
            result[clip.id] = LoudnessSetting(amount: amount, volume: volume, wanted: asked, expectedPeak: expected)
        }
        for clip in late {
            let siblings = clips.filter { $0.mediaKey == clip.mediaKey && !$0.retimed }.compactMap { result[$0.id] }
            guard let model = siblings.first, let amount = middle(siblings.map { Double($0.amount) }) else { continue }
            // Slowed down, a clip can seem to lie past the end of its file. Then nothing was measured, and the channels are its neighbours'.
            let volume = levels[clip.id].map { self.volume(oneChannel: $0.oneChannel, limit: wanted.limit) } ?? model.volume
            result[clip.id] = LoudnessSetting(amount: Int(amount.rounded()), volume: volume, wanted: Int(amount.rounded()), expectedPeak: model.expectedPeak)
        }
        return result
    }

    /// Whether a clip already has its setting, near enough.
    static func has(_ clip: MixClip, _ setting: LoudnessSetting) -> Bool {
        guard clip.loudness, let amount = clip.loudnessAmount, let uniformity = clip.loudnessUniformity else { return false }
        return abs(amount - Double(setting.amount)) <= near && uniformity >= 99
    }

    /// Turns the old plan into the Loudness plan: dialogue gets its setting, and nothing else is changed except sound
    /// without speech that is too loud, which is still turned down when it has no Loudness of its own.
    static func plan(_ decisions: [MixDecision], frameSeconds: Double, wanted: BalanceLevels) -> [MixDecision] {
        var levels = [String: ClipLevels]()
        for decision in decisions { if let measured = decision.levels { levels[decision.clip.id] = measured } }
        let settings = self.settings(for: decisions.map(\.clip), levels: levels, frameSeconds: frameSeconds, wanted: wanted)
        return decisions.map { old in
            var decision = old
            let clip = old.clip
            decision.shortfall = 0
            decision.gain = 0
            decision.loudnessOff = false
            decision.rides = []
            decision.rideIsNew = false
            decision.stretchOffsets = []
            decision.stretchNotes = []
            decision.quiet = []
            guard let setting = settings[clip.id] else {
                // Not dialogue. Only sound that is too loud and has no Loudness on it is still turned down.
                if !(old.kind == .ambience && !clip.loudness && old.change < 0) { decision.change = 0 }
                // What the old plan took for speech and this one does not is sound too faint or too steady to level.
                // The old plan passes over a clip with a speed change. Measured and found to be no dialogue, it is the same.
                if old.kind == .speech || (old.kind == .skipped && clip.retimed && !clip.keyframed && !clip.audioOnly && clip.role != "music") { decision.kind = .ambience; decision.note = "" }
                return decision
            }
            decision.kind = .speech
            decision.loudness = setting
            decision.loudnessNew = !has(clip, setting)
            decision.note = clip.narration ? "narration" : ""
            decision.change = 0
            if clip.ridden {
                // Volume keyframes an earlier version made: one flat volume takes them off.
                decision.rides = [Ride(start: 0, end: Double(clip.frames) * frameSeconds, volume: setting.volume)]
                decision.rideIsNew = true
            } else if clip.keyframed {
                decision.note = "has volume keyframes of yours: Loudness set, volume left as it is"
            } else {
                decision.change = Int((setting.volume - clip.volume).rounded())
            }
            // A Gain effect from an earlier version comes after Loudness and would push the clip over the limit.
            decision.gainOff = abs(clip.gain ?? 0) > 0.3
            return decision
        }
    }

    /// How loud a clip's louder moments play with whatever Loudness it has now. `after` is what its volume and Gain effect
    /// add, in decibels. Worked out on voices, and used for music too, so that both are weighed on the same scales.
    static func level(of clip: MixClip, _ measured: ClipLevels, after: Double) -> Double {
        var level = measured.loud + after
        if clip.loudness, let amount = clip.loudnessAmount, let uniformity = clip.loudnessUniformity {
            let perChannel = measured.oneChannel ? measured.loud + 3.01 : measured.loud - 3.01
            let peak = LoudnessCurve.level(perChannel + crest, amount: amount) + (measured.oneChannel ? 0 : 6.02) - 0.3
            // Louder moments sat 6.4 dB under the peaks on the clips balanced by hand.
            let full = peak - 6.4 + after
            // Under a Uniformity of 50 Loudness does less, and at 0 nothing. Taken as a straight line between.
            level += (full - level) * min(1, uniformity / 50)
        }
        return level
    }

    /// How loud the dialogue of a timeline plays, with whatever Loudness and volume each clip has now: the level of the
    /// louder moments, the measure the music level is set against. Nil when the timeline has no dialogue.
    static func speechLevel(_ clips: [MixClip], levels: [String: ClipLevels], frameSeconds: Double) -> Double? {
        var found = [(level: Double, seconds: Double)](), sped = [(level: Double, seconds: Double)]()
        for clip in clips {
            let seconds = Double(clip.frames) * frameSeconds
            guard let measured = levels[clip.id], isDialogue(clip, levels: measured, seconds: seconds), measured.soundsLikeSpeech || clip.narration else { continue }
            let level = self.level(of: clip, measured, after: clip.volume(at: seconds / 2) + (clip.gain ?? 0))
            if clip.retimed { sped.append((level, seconds)) } else { found.append((level, seconds)) }
        }
        // What was measured of a clip with a speed change may not be the part it plays, so those only count when there are no others.
        if found.isEmpty { found = sped }
        guard !found.isEmpty else { return nil }
        // The middle clip by running time, so a few odd clips do not move it.
        let sorted = found.sorted { $0.level < $1.level }
        let half = sorted.reduce(0) { $0 + $1.seconds } / 2
        var run = 0.0
        for item in sorted {
            run += item.seconds
            if run >= half { return item.level }
        }
        return sorted.last?.level
    }
}
