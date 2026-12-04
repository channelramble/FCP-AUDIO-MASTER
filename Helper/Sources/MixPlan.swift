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

    var volumeAfter: Double { min(12, max(-96, clip.volume + Double(change))) }
    /// Level of the louder moments after the change.
    var levelAfter: Double? { levels.map { $0.loud + volumeAfter + Double(gain) + (clip.gain ?? 0) } }
}

enum MixPlanner {
    /// Sound files shorter than this are treated as effects, not music.
    static let shortestMusic = 8.0
    /// Changes smaller than this are not worth making.
    static let smallest = 1.5

    static func decide(_ clip: MixClip, levels: ClipLevels?, seconds: Double, targets: MixTargets) -> MixDecision {
        var decision = MixDecision(clip: clip, kind: .skipped, levels: levels)
        guard clip.hasAudio, let levels else { decision.kind = .silent; return decision }
        if clip.volume <= -90 { decision.kind = .muted; return decision }
        if clip.keyframed { decision.note = "has volume keyframes, left as it is"; return decision }
        if clip.retimed { decision.note = "has a speed change, left as it is"; return decision }
        if clip.loudness && targets.keepLoudness { decision.note = "has Loudness on, left as it is"; return decision }

        let existing = clip.gain ?? 0
        let level = levels.loud + clip.volume + existing
        var wanted = 0.0

        if (clip.audioOnly && !clip.narration) || clip.role == "music" {
            guard seconds >= shortestMusic || clip.role == "music" || clip.partOfMusic else { decision.kind = .effect; return decision }
            decision.kind = .music
            // The same overall level does not sound equally loud under talking: a track busy in the voice range gets in the way more.
            let lean = levels.presence.map { max(-3, min(1.5, targets.musicPresence - $0)) } ?? 0
            wanted = targets.music + lean - level
            if abs(lean) >= 1 { decision.note = lean < 0 ? "busy in the voice range, set \(Int((-lean).rounded())) dB lower" : "little in the voice range, set \(Int(lean.rounded())) dB higher" }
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

        let reachable = min(12, max(-96, clip.volume + wanted))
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
            for index in indices where index != longest {
                let piece = decisions[index].clip
                let reachable = min(12, max(-96, total - (piece.gain ?? 0)))
                let change = Int((reachable - piece.volume).rounded())
                if change != decisions[index].change || decisions[index].note != decisions[longest].note {
                    decisions[index].change = change
                    decisions[index].note = "set to match the rest of this track"
                }
            }
        }
        return decisions
    }

    /// A sound file with no picture is taken for music. One that rises and falls the way talking does is worth
    /// checking with speech recognition first, because it may be a voice-over. A clip given the Music role is never checked.
    static func mightBeNarration(_ clip: MixClip, levels: ClipLevels, seconds: Double) -> Bool {
        clip.audioOnly && clip.role != "music" && seconds >= 3 && levels.loud > -48 && levels.loud - levels.floor >= 18
    }

    /// Whether speech recognition heard steady, confident talking: at least 1.2 words a second.
    static func isNarration(words: Int, confidence: Double, seconds: Double) -> Bool {
        seconds > 0 && Double(words) / seconds >= 1.2 && confidence >= 0.6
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
