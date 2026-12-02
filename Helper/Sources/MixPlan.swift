import Foundation

/// The levels the balancer aims for. Each can be changed with `defaults write`.
struct MixTargets {
    /// Level of speech's louder moments. Speech set here peaks around -6 to -3 on Final Cut's meters.
    var speech = -15.5
    /// Highest trimmed peak allowed for speech.
    var peak = -3.0
    /// Highest single sample allowed. Above this an export can clip.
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

        if clip.audioOnly || clip.role == "music" {
            guard seconds >= shortestMusic || clip.role == "music" else { decision.kind = .effect; return decision }
            decision.kind = .music
            // The same overall level does not sound equally loud under talking: a track busy in the voice range gets in the way more.
            let lean = levels.presence.map { max(-3, min(1.5, targets.musicPresence - $0)) } ?? 0
            wanted = targets.music + lean - level
            if abs(lean) >= 1 { decision.note = lean < 0 ? "busy in the voice range, set \(Int((-lean).rounded())) dB lower" : "little in the voice range, set \(Int(lean.rounded())) dB higher" }
        } else if levels.soundsLikeSpeech {
            decision.kind = .speech
            decision.loudnessOff = clip.loudness
            wanted = targets.speech - level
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
        // Never let the loudest sample pass the ceiling, whatever the rounding did.
        if decision.kind != .music {
            while levels.peak + clip.volume + existing + Double(change) > targets.ceiling && clip.volume + Double(change) > -96 { change -= 1 }
        }
        decision.change = change
        if decision.kind == .speech {
            let short = targets.speech - (levels.loud + clip.volume + Double(change) + existing)
            if clip.volume + Double(change) >= 11.5 && short > 1 { decision.shortfall = short }
        }
        return decision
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
                         targets.ceiling - (levels.peak + volume))
        // Voice Isolation already removes the background, so noise is no reason to hold back.
        if !decision.clip.voiceIsolation { amount = min(amount, targets.noise - (levels.floor + volume)) }
        return amount >= 1 ? Int(amount.rounded(.down)) : 0
    }
}
