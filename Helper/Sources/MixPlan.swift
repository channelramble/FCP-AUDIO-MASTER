import Foundation

/// The levels the balancer aims for. Each can be changed with `defaults write`.
struct MixTargets {
    /// Level of speech's louder moments. Speech set here peaks around -6 to -3 on Final Cut's meters.
    var speech = -15.5
    /// Highest trimmed peak allowed for speech.
    var peak = -3.0
    /// Highest level allowed for anything that lasts. Above this an export clips. The crests of clicks and plosives,
    /// a hundredth of a second in a whole clip, are let through: see `ClipLevels.sustainedPeak`.
    var ceiling = -1.0
    /// Level of music under speech: audible, in the background.
    var music = -39.0
    /// How much of a typical track sits in the range of a voice, relative to its overall level.
    /// A track with more than this crowds speech and is set lower. One with less is set a little higher.
    var musicPresence = -4.5
    /// Clips without speech are never raised, and are lowered to this if louder.
    var ambience = -21.0
    /// Extra gain stops before a clip's background noise reaches this level.
    var noise = -31.5
    /// Leave clips with the Loudness enhancement exactly as they are, instead of switching it off and balancing them.
    var keepLoudness = false

    init(defaults: UserDefaults = .standard) {
        func value(_ key: String, _ fallback: Double) -> Double { defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key) }
        speech = value("speechLevel", speech)
        peak = value("speechPeak", peak)
        music = value("musicLevel", music)
        ambience = value("ambienceLevel", ambience)
        keepLoudness = defaults.bool(forKey: "keepLoudness")
    }
}

/// Which clips a balance is allowed to change. Voices and music are balanced by separate commands,
/// so that setting one never moves the other.
enum BalanceScope: String {
    /// Speech, narration and clips without speech. Music is left exactly as it is.
    case voices
    /// Music only. Every other clip is left exactly as it is.
    case music

    func covers(_ kind: MixDecision.Kind) -> Bool {
        switch self {
        case .voices: return kind == .speech || kind == .ambience
        case .music: return kind == .music
        }
    }
}

/// A stretch of speech inside a clip that is still short of the speech level with the clip's volume at +12 dB.
struct QuietStretch {
    /// Its place among the clip's stretches.
    var index: Int
    var stretch: Stretch
    var levels: ClipLevels
    /// Decibels it is short by at +12 dB.
    var shortfall: Double
}

/// What the balancer decided for one clip.
struct MixDecision {
    enum Kind: String { case speech, ambience, music, effect, muted, silent, skipped }

    var clip: MixClip
    var kind: Kind
    var levels: ClipLevels?
    /// Whole decibels to add to the clip's volume. Negative lowers it.
    var change = 0
    /// Decibels the clip is still short of its target after Final Cut's +12 limit.
    var shortfall = 0.0
    /// Amount for a Gain effect, in whole decibels, when volume alone is not enough.
    var gain = 0
    /// Switch off the Loudness enhancement so the measured level is the real one.
    var loudnessOff = false
    var note = ""
    /// When the clip has quiet parts and loud parts: the volume each run of it gets. Empty for a clip on one volume.
    var rides = [Ride]()
    /// What the rides were planned from, kept so that they can be planned again with a Gain effect on the clip.
    var stretches = [Stretch]()
    var stretchLevels = [ClipLevels?]()
    /// Stretches of speech that need more than Final Cut's +12 dB of volume.
    var quiet = [QuietStretch]()
    /// For checking the work: each stretch as "start-end loud wanted", in seconds, dBFS and dB of volume.
    var stretchNotes = [String]()
    /// True when the rides are to be written to the clip. False when the clip already has them from an earlier run.
    var rideIsNew = false
    /// How far each stretch of a clip with rides ends from the speech level, loud moments against target. Negative is quiet.
    var stretchOffsets = [Double]()
    /// The Loudness setting planned for a clip of dialogue. Nil for every other clip, and under the older method.
    var loudness: LoudnessSetting?
    /// True when the clip's Loudness has to be set. False when it already has its setting.
    var loudnessNew = false
    /// True when a Gain effect the clip carries is to be set to zero.
    var gainOff = false

    var volumeAfter: Double { min(12, max(-96, clip.volume + Double(change))) }
    /// Level of the louder moments after the change.
    /// Nil for a clip whose parts each have their own volume: see `stretchOffsets`.
    var levelAfter: Double? { rides.isEmpty ? levels.map { $0.loud + volumeAfter + Double(gain) + (clip.gain ?? 0) } : nil }
}

extension MixClip {
    /// A clip at this volume or lower counts as muted, in every place that asks: nothing in it can be heard. Until 3.4.2
    /// only -90 and lower did, and a cough pulled down to -77 came back as loud as the speech around it.
    static let mutedVolume = -50.0
    var muted: Bool { volume <= Self.mutedVolume }
}

enum MixPlanner {
    /// Sound files shorter than this are treated as effects, not music.
    static let shortestMusic = 8.0
    /// The note on a clip whose place in its recording a speed change hides (`MixClip.played`).
    static let unfollowed = "has a speed change that could not be followed into its recording, left as it is"

    /// Music is never set lower than this. At `MixClip.mutedVolume` the next run would take it for muted and leave it there,
    /// also when the speech has come up since. With speech at the usual levels music ends far above this, around -25.
    static let lowestMusic = -49.0
    private static let lowest = "as low as music is set"
    /// Whether a piece of music could not be set as far under the speech as it should be.
    static func atLowest(_ decision: MixDecision) -> Bool { decision.kind == .music && decision.note.contains(lowest) }
    /// Changes smaller than this are not worth making.
    static let smallest = 1.5

    static func decide(_ clip: MixClip, levels: ClipLevels?, seconds: Double, targets: MixTargets) -> MixDecision {
        var decision = MixDecision(clip: clip, kind: .skipped, levels: levels)
        guard clip.hasAudio, let levels else {
            decision.kind = .silent
            // Nothing was measured, because nobody can say what the clip plays. That is not silence.
            if clip.hasAudio, clip.retimed, clip.played == nil, !clip.muted { (decision.kind, decision.note) = (.skipped, unfollowed) }
            return decision
        }
        if clip.muted { decision.kind = .muted; return decision }
        // Neither command may guess here: taken for music a voice-over is turned far down, taken for a voice a song gets Loudness.
        if let why = clip.unheard { decision.note = "could be someone talking, but could not be listened to, left as it is (\(why))"; return decision }
        if clip.keyframed {
            // Keyframes the balancer made itself are replaced by `ride`. Anyone else's are left alone.
            decision.note = clip.ridden ? "" : "has volume keyframes, left as it is"
            if clip.ridden { decision.kind = .speech }
            return decision
        }
        if clip.retimed { decision.note = "has a speed change, left as it is"; return decision }
        if clip.loudness && targets.keepLoudness { decision.note = "has Loudness on, left as it is"; return decision }

        let existing = clip.gain ?? 0
        let level = levels.loud + clip.volume + existing
        var wanted = 0.0

        if (clip.audioOnly && !clip.narration) || clip.role == "music" {
            guard seconds >= shortestMusic || clip.role == "music" || clip.partOfMusic else { decision.kind = .effect; return decision }
            decision.kind = .music
            // Loudness on the music plays on top of its volume, so it counts here as it does for the speech. Until 3.4.2 it
            // was left out, and a song with Loudness on ended up to 19 dB too loud.
            let played = clip.loudness ? LoudnessPlanner.level(of: clip, levels, after: clip.volume + existing) : level
            // The same overall level does not sound equally loud under talking: a track busy in the voice range gets in the way more.
            let lean = levels.presence.map { max(-3, min(1.5, targets.musicPresence - $0)) } ?? 0
            wanted = targets.music + lean - played
            if abs(lean) >= 1 { decision.note = lean < 0 ? "busy in the voice range, set \(Int((-lean).rounded())) dB lower" : "little in the voice range, set \(Int(lean.rounded())) dB higher" }
            if played - level >= 1 { decision.note += (decision.note.isEmpty ? "" : ", ") + "its Loudness adds \(Int((played - level).rounded())) dB" }
            let over = lowestMusic - (clip.volume + wanted)
            if over >= 1 { decision.note += (decision.note.isEmpty ? "" : ", ") + "\(lowest) and still \(Int(over.rounded())) dB louder than aimed for: the speech is very quiet. Balance the voices first, then the music again" }
        } else if levels.soundsLikeSpeech || clip.narration {
            decision.kind = .speech
            if clip.narration { decision.note = "narration" }
            decision.loudnessOff = clip.loudness
            wanted = targets.speech - level
            // A piece of a voice-over that holds no talking, such as a breath or room tone between sentences, is never raised.
            if clip.narration && !levels.soundsLikeSpeech { wanted = min(0, wanted) }
            // A very short, very quiet clip is usually a stray word. Raising it mostly raises noise.
            if seconds < 1.5 && levels.loud < -28 && wanted > 0 {
                decision.note = "short and very quiet, not raised"
                wanted = 0
            }
            wanted = min(wanted, targets.peak - (levels.trimmedPeak + clip.volume + existing))
        } else {
            decision.kind = .ambience
            decision.loudnessOff = clip.loudness
            wanted = min(0, targets.ambience - level)
        }

        let reachable = min(12, max(decision.kind == .music ? lowestMusic : -96, clip.volume + wanted))
        // A change too small to hear is not made. One that Final Cut's +12 dB limit cuts short still is:
        // the clip needs it, and only a clip at the limit can go on to get a Gain effect.
        var change = abs(wanted) < smallest ? 0 : Int((reachable - clip.volume).rounded())
        // Never let anything that lasts pass the ceiling, whatever the rounding did.
        if decision.kind != .music {
            while levels.guardedPeak + clip.volume + existing + Double(change) > targets.ceiling && clip.volume + Double(change) > -96 { change -= 1 }
        }
        decision.change = change
        if decision.kind == .speech {
            let short = targets.speech - (levels.loud + clip.volume + Double(change) + existing)
            if clip.volume + Double(change) >= 11.5 && short > 1 { decision.shortfall = short }
        }
        return decision
    }

    /// Decides every clip of a timeline. A short piece cut from a sound file that plays as music elsewhere
    /// in the timeline is music too, not a sound effect.
    static func decideAll(_ clips: [MixClip], levels: [String: ClipLevels], frameSeconds: Double, targets: MixTargets) -> [MixDecision] {
        func decide(_ clip: MixClip) -> MixDecision { self.decide(clip, levels: levels[clip.id], seconds: Double(clip.frames) * frameSeconds, targets: targets) }
        var decisions = clips.map(decide)
        let music = Set(decisions.filter { $0.kind == .music }.compactMap(\.clip.mediaKey))
        for index in decisions.indices where decisions[index].kind == .effect {
            guard let key = decisions[index].clip.mediaKey, music.contains(key) else { continue }
            var clip = decisions[index].clip
            clip.partOfMusic = true
            decisions[index] = decide(clip)
        }
        // One track cut into pieces is still one track. Each piece measured alone would get its own volume: a quiet
        // ending raised, a loud chorus lowered, and a jump at every cut. So the longest piece sets the volume for all.
        let pieces = Dictionary(grouping: decisions.indices.filter { decisions[$0].kind == .music && decisions[$0].clip.mediaKey != nil }, by: { decisions[$0].clip.mediaKey! })
        for (_, indices) in pieces where indices.count > 1 {
            guard let longest = indices.max(by: { decisions[$0].clip.frames < decisions[$1].clip.frames }) else { continue }
            // What counts is volume and Gain effect together: a piece with a Gain effect of its own needs less volume.
            let total = decisions[longest].volumeAfter + (decisions[longest].clip.gain ?? 0)
            // So does a piece with more Loudness than the longest one. What each one's Loudness adds is taken at the same
            // level, the longest piece's, because at a cut the track is equally loud on both sides.
            func lift(_ clip: MixClip) -> Double {
                guard clip.loudness, let measured = decisions[longest].levels else { return 0 }
                return LoudnessPlanner.level(of: clip, measured, after: 0) - measured.loud
            }
            let own = lift(decisions[longest].clip)
            for index in indices where index != longest {
                let piece = decisions[index].clip
                let reachable = min(12, max(lowestMusic, total - (piece.gain ?? 0) + (own - lift(piece))))
                let change = Int((reachable - piece.volume).rounded())
                if change != decisions[index].change || decisions[index].note != decisions[longest].note {
                    decisions[index].change = change
                    decisions[index].note = "set to match the rest of this track"
                }
            }
        }
        return decisions
    }

    /// Gives the parts of an uneven clip their own volumes. `levels` holds one measurement per stretch, taken as if
    /// the stretch were a clip cut out on its own, and each stretch is decided by the same rules as a clip.
    /// Returns the decision with its rides filled in, or nil when one volume serves the whole clip.
    ///
    /// `extra` gives, by stretch, decibels wanted beyond the +12 dB that clip volume allows. The largest becomes a Gain
    /// effect on the whole clip, and every stretch's volume comes down by that much, so only the quiet ones gain.
    static func ride(_ decision: MixDecision, stretches: [Stretch], levels: [ClipLevels?], targets: MixTargets, extra: [Int: Int] = [:]) -> MixDecision? {
        let clip = decision.clip
        guard decision.kind == .speech, !clip.retimed, !clip.muted, !clip.keyframed || clip.ridden, stretches.count == levels.count, stretches.count > 1 else { return nil }
        var volumes = [Double](), current = [Double]()
        var decisions = [MixDecision?]()
        let lift = extra.values.max() ?? 0
        // Sound that is not speech, the room between two sentences, has no level to reach. It only has a limit.
        var limits = [Double?]()
        for (stretch, measured) in zip(stretches, levels) {
            // The stretch as a clip of its own, at the volume it plays at now.
            // Decided from zero, not from the volume it has: the answer must not depend on what an earlier run left,
            // or a second run would keep finding something to move.
            let now = clip.volume(at: (stretch.start + stretch.end) / 2)
            var piece = clip
            piece.keyframed = false
            piece.curve = nil
            piece.volume = 0
            current.append(now)
            guard let measured else { volumes.append(now); limits.append(nil); decisions.append(nil); continue }
            let decided = self.decide(piece, levels: measured, seconds: stretch.seconds, targets: targets)
            decisions.append(decided)
            volumes.append(decided.volumeAfter)
            let existing = clip.gain ?? 0
            // What is in the stretch decides how loud it may get at most, when it has no level of its own to reach.
            var limit: Double?
            if decided.kind != .speech {
                limit = min(12, targets.ambience - measured.loud - existing, targets.ceiling - measured.guardedPeak - existing)
            } else if stretch.seconds < RidePlanner.brief {
                // A word or two, or the end of a sentence left over by a cut. Too short to measure like a clip: over so few
                // samples one hard consonant passes for the peak. It goes along with the speech around it, and is held
                // back only where that would make it clearly too loud.
                limit = min(12, targets.speech + 3 - measured.loud - existing, targets.ceiling - measured.guardedPeak - existing)
            }
            // In a clip evened out before, a short stretch has a volume that was right when it was part of something
            // longer. It is never pushed below that: a cut must not leave a step in the middle of a sentence.
            if clip.ridden, stretch.seconds < RidePlanner.brief, let own = limit {
                limit = max(own, now)
                volumes[volumes.count - 1] = now
            }
            limits.append(limit)
        }
        // With a Gain effect lifting the whole clip, every volume and every limit comes down by as much,
        // and a stretch that wanted more keeps what it was given beyond that.
        if lift > 0 {
            for index in stretches.indices {
                volumes[index] += Double((extra[index] ?? 0) - lift)
                if let limit = limits[index] { limits[index] = limit - Double(lift) }
            }
        }
        // Such a stretch goes along with the speech around it, so the room does not swell and sink between sentences.
        // It keeps a volume of its own only where going along would make it too loud.
        var kept = [Int]()
        for index in stretches.indices {
            guard let limit = limits[index] else { kept.append(index); continue }
            let before = stretches.indices[..<index].last { limits[$0] == nil }.map { volumes[$0] }
            let after = stretches.indices[(index + 1)...].first { limits[$0] == nil }.map { volumes[$0] }
            if let loudest = [before, after].compactMap({ $0 }).max(), loudest > limit {
                // Its own volume, then: as high as its limit allows, and no higher than the speech beside it.
                volumes[index] = levels[index]?.soundsLikeSpeech == true && stretches[index].seconds < RidePlanner.brief
                    ? min(limit.rounded(.down), loudest) : min(limit, volumes[index])
                kept.append(index)
            }
        }
        var rides = RidePlanner.rides(kept.map { stretches[$0] }, volumes: kept.map { volumes[$0] })
        // A clip already evened out is done again only when something would move. A clip on one volume, only when its parts differ enough.
        var fresh = true
        if clip.ridden {
            // The line is written again only when the new one would differ from the one the clip has. A decibel here or
            // there is not worth it, and after a cut it would put a step at the cut.
            fresh = lift > 0 || kept.contains { index in
                let planned = rides.first { $0.start <= stretches[index].start && stretches[index].end <= $0.end }?.volume ?? volumes[index]
                return abs(planned - current[index]) >= RidePlanner.together
            }
            // Nothing moves: the clip keeps the volumes it has, and is still reported as evened out.
            if !fresh { rides = RidePlanner.rides(kept.map { stretches[$0] }, volumes: kept.map { current[$0] }) }
        } else {
            guard RidePlanner.worthRiding(rides) else { return nil }
        }
        var result = decision
        result.rides = rides
        result.rideIsNew = fresh
        result.stretchNotes = zip(zip(stretches, levels), volumes).map { pair, volume in
            String(format: "%.1f-%.1f %.0f %+.0f", pair.0.start, pair.0.end, pair.1?.loud ?? -99, volume)
        }
        result.change = 0
        result.shortfall = 0
        result.note = ""
        result.gain = lift
        result.stretches = stretches
        result.stretchLevels = levels
        // Stretches of real speech still short of the level at +12 dB: candidates for a Gain effect on the clip.
        result.quiet = lift > 0 ? [] : stretches.indices.compactMap { index in
            guard limits[index] == nil, stretches[index].seconds >= RidePlanner.brief, let decided = decisions[index], decided.shortfall > 1,
                  let measured = levels[index] else { return nil }
            return QuietStretch(index: index, stretch: stretches[index], levels: measured, shortfall: decided.shortfall)
        }
        // Counted as speech here: what sounds like it and lasts longer than a word or two.
        result.stretchOffsets = zip(stretches, levels).compactMap { stretch, measured in
            guard let measured, measured.soundsLikeSpeech, stretch.seconds >= RidePlanner.brief, let ride = rides.first(where: { $0.start <= stretch.start && stretch.end <= $0.end }) else { return nil }
            return measured.loud + ride.volume + (clip.gain ?? 0) + Double(lift) - targets.speech
        }
        return result
    }

    /// Keeps the decisions for the clips a command covers, and takes every change off the others.
    /// The others are still measured and named, so the report can say what was left alone.
    static func limit(_ decisions: [MixDecision], to scope: BalanceScope) -> [MixDecision] {
        decisions.map { decision in
            guard !scope.covers(decision.kind) else { return decision }
            var untouched = decision
            untouched.change = 0
            untouched.shortfall = 0
            untouched.gain = 0
            untouched.loudnessOff = false
            untouched.rides = []
            untouched.rideIsNew = false
            untouched.stretchOffsets = []
            untouched.stretchNotes = []
            untouched.quiet = []
            untouched.loudnessNew = false
            untouched.gainOff = false
            return untouched
        }
    }

    /// A sound file with no picture is taken for music. One that rises and falls the way talking does is worth
    /// checking with speech recognition first, because it may be a voice-over. A clip given the Music role is never checked.
    /// A sound file the editor has already treated as a voice: Loudness or Voice Isolation is switched on for it.
    /// Those are voice enhancements, and nobody puts them on a music bed. Such a clip is talking whatever its length
    /// and whatever the recognizer makes of it, so it can never be taken for music and turned down
    /// (added 2026-12-20: the user's voice-overs all carry Loudness, and one of 4.5 s and one of 1.7 s were too
    /// short for the listening test to call).
    static func markedAsVoice(_ clip: MixClip) -> Bool {
        clip.audioOnly && clip.role != "music" && (clip.loudness || clip.voiceIsolation)
    }

    static func mightBeNarration(_ clip: MixClip, levels: ClipLevels, seconds: Double) -> Bool {
        clip.audioOnly && clip.role != "music" && seconds >= 3 && levels.loud > -48 && levels.loud - levels.floor >= 18
    }

    /// Whether speech recognition heard steady, confident talking: at least 1.2 words a second.
    static func isNarration(words: Int, confidence: Double, seconds: Double) -> Bool {
        seconds > 0 && Double(words) / seconds >= 1.2 && confidence >= 0.6
    }

    /// Extra gain for one quiet stretch of a clip, decided as for a clip of its own that sits at +12 dB.
    static func gain(for quiet: QuietStretch, in clip: MixClip, words: Int, confidence: Double, targets: MixTargets) -> Int {
        var piece = clip
        piece.keyframed = false
        piece.curve = nil
        piece.volume = 0
        var decision = MixDecision(clip: piece, kind: .speech, levels: quiet.levels)
        decision.change = 12
        decision.shortfall = quiet.shortfall
        return gain(for: decision, words: words, confidence: confidence, seconds: quiet.stretch.seconds, targets: targets)
    }

    /// Extra gain, in decibels on top of any Gain effect already there, for a quiet clip whose volume is at Final Cut's limit.
    /// `words` and `confidence` come from speech recognition: gain goes only where real words were heard.
    static func gain(for decision: MixDecision, words: Int, confidence: Double, seconds: Double, targets: MixTargets) -> Int {
        guard decision.kind == .speech, decision.shortfall > 1, let levels = decision.levels,
              seconds >= 1.5, words >= 3 || (words >= 1 && confidence >= 0.6) else { return 0 }
        // A Gain effect the clip already has counts toward its level, and toward the +12 dB this adds at most.
        let existing = decision.clip.gain ?? 0
        let volume = decision.volumeAfter + existing
        var amount = min(decision.shortfall, 12 - existing,
                         targets.peak - (levels.trimmedPeak + volume),
                         targets.ceiling - (levels.guardedPeak + volume))
        // Voice Isolation already removes the background, so noise is no reason to hold back.
        if !decision.clip.voiceIsolation { amount = min(amount, targets.noise - (levels.floor + volume)) }
        return amount >= 1 ? Int(amount.rounded(.down)) : 0
    }
}
