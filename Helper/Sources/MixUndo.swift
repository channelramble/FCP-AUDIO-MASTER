import Foundation

/// What a clip carries of what a balance sets. A piece cut from the clip carries the same.
struct MixState: Codable {
    /// Nil when the clip has volume keyframes.
    var volume: Double?
    /// The amount of its Gain effect. Nil when it has none.
    var gain: Double?
    var loudness: Bool
    /// The settings of its Loudness, which stay on the clip when that is switched off. Nil when it never had any.
    var amount: Double?
    var uniformity: Double?

    /// What a clip carries now.
    init(_ clip: MixClip) {
        volume = clip.keyframed ? nil : clip.volume
        gain = clip.gain
        loudness = clip.loudness
        amount = clip.loudnessAmount
        uniformity = clip.loudnessUniformity
    }

    /// What a clip is to carry when Undo is done with it: what it had before its first run. A Gain effect and Loudness that
    /// came later are set to zero and switched off, and stay on it that way.
    init(_ entry: MixUndoEntry, on clip: MixClip) {
        volume = entry.keyed == true ? nil : entry.volume
        gain = entry.gain ?? clip.gain.map { _ in 0 }
        loudness = entry.loudness
        amount = entry.amount ?? clip.loudnessAmount
        uniformity = entry.uniformity ?? clip.loudnessUniformity
    }

    /// What a clip is to carry when a run is done with it. `gain` is the amount of its Gain effect, when that is set.
    init(_ decision: MixDecision, gain total: Double? = nil) {
        self.init(decision.clip)
        if decision.rideIsNew { volume = decision.rides.count == 1 ? decision.rides[0].volume : nil }
        else if !decision.clip.keyframed { volume = decision.volumeAfter }
        if decision.loudnessOff { loudness = false }
        if decision.loudnessNew, let setting = decision.loudness { (loudness, amount, uniformity) = (true, Double(setting.amount), Double(setting.uniformity)) }
        gain = total ?? (decision.gainOff ? 0 : gain)
    }

    /// Which of the values in a list of states a clip carries.
    struct Likeness {
        var volume = false, gain = false, loudness = false
        /// It has the settings of a Loudness that was on, and its box has been unticked since.
        var unticked = false
        var whole: Bool { volume && gain && loudness }
    }

    /// The states count value by value: a run that was stopped has set some of them. `between` accepts the volumes on the
    /// way between those of the first `noted` states, whole decibels from the first, because that is how a run goes, and an
    /// Amount from one state with a Uniformity from another. That is for a clip a run is at work on, or was when it was
    /// stopped (`MixUndoEntry.halfway`), and for pieces cut from it: of any other clip a volume between them says nothing.
    static func likeness(of clip: MixClip, to states: [MixState], noted: Int, between: Bool) -> Likeness {
        func near(_ a: Double?, _ b: Double?, _ most: Double) -> Bool { a.map { abs($0 - (b ?? -9)) <= most } ?? (b == nil) }
        let run = states.prefix(noted), volumes = run.compactMap(\.volume)
        let steps = clip.volume - (volumes.first ?? 0)
        var like = Likeness()
        like.volume = clip.keyframed ? states.contains { $0.volume == nil }
            : states.contains { $0.volume.map { abs($0 - clip.volume) <= 0.15 } ?? false }
                || (between && !volumes.isEmpty && clip.volume > volumes.min()! - 0.15 && clip.volume < volumes.max()! + 0.15 && abs(steps - steps.rounded()) < 0.05)
        like.gain = states.contains { near($0.gain ?? 0, clip.gain ?? 0, 0.6) }
        like.loudness = states.contains { $0.loudness == clip.loudness && (!clip.loudness || (near($0.amount, clip.loudnessAmount, 1) && near($0.uniformity, clip.loudnessUniformity, 1.5))) }
            || (between && clip.loudness && run.contains { $0.loudness } && run.contains { near($0.amount, clip.loudnessAmount, 1) } && run.contains { near($0.uniformity, clip.loudnessUniformity, 1.5) })
        like.unticked = !clip.loudness && clip.loudnessAmount != nil && states.contains { $0.loudness && near($0.amount, clip.loudnessAmount, 1) && near($0.uniformity, clip.loudnessUniformity, 1.5) }
        return like
    }

    /// Whether a clip lacks something that every one of these states has and that never comes off a clip by itself: Loudness,
    /// if only with its box unticked, or a Gain effect, if only at zero. Then it was not cut from a clip that had these
    /// states, and is no copy of it, whatever its volume is.
    static func lacks(_ clip: MixClip, of states: [MixState]) -> Bool {
        guard !states.isEmpty else { return false }
        return (!clip.loudness && clip.loudnessAmount == nil && states.allSatisfy { $0.loudness || $0.amount != nil }) || (clip.gain == nil && states.allSatisfy { $0.gain != nil })
    }
}

/// A clip as the last run or Undo saw it: which stretch of which recording it covered, where it stood and what it carried.
struct MixStanding: Codable {
    var id: String
    var media: String
    /// Where in its recording the clip began and how much of that it played, in seconds.
    var from: Double
    var seconds: Double
    /// Where it stood in the timeline and how long it was there, in seconds. Nil for a clip known only from an entry, and for
    /// a piece found just now: nothing is known of how that was before.
    var start: Double?
    var long: Double?
    /// The same stretch of a recording can stand in the timeline twice, one above the other: a picture and its sound.
    var connected: Bool?
    var audioOnly: Bool?
    /// Which reading of the timeline the clip was last seen in, counted from the first one on this record.
    var last: Int?
    /// A speed change gives a clip a clock of its own. When nothing tells what it plays (`MixClip.played`), `from` and
    /// `seconds` are by that clock. Nil for a clip known only from an entry, where they are always by the clip's own clock.
    var hidden: Bool?
    var state: MixState?
    /// The Amount of its Voice Isolation, when that was on.
    var isolation: Double?

    /// `ownClock` leaves a speed change out of account, to hold the clip against one known only from an entry.
    init?(_ clip: MixClip, frameSeconds: Double, ownClock: Bool = false) {
        guard let media = clip.mediaKey else { return nil }
        let long = Double(clip.frames) * frameSeconds, plays = ownClock ? nil : clip.stretch(frameSeconds)
        (id, self.media, from, seconds) = (clip.id, media, plays?.start ?? clip.sourceStart, plays?.seconds ?? long)
        (start, self.long, hidden) = (Double(clip.start) * frameSeconds, long, clip.retimed && plays == nil)
        (connected, audioOnly) = (clip.row != .main, clip.audioOnly)
        (state, isolation) = (MixState(clip), clip.voiceIsolation ? clip.isolationAmount : nil)
    }

    /// How much of its recording goes by in a second of the timeline.
    var pace: Double { long.map { $0 > 0 ? seconds / $0 : 1 } ?? 1 }

    /// How much of the recording both play, in seconds.
    func shared(_ other: MixStanding) -> Double { max(0, min(from + seconds, other.from + other.seconds) - max(from, other.from)) }

    init?(_ entry: MixUndoEntry) {
        if let media = entry.balancedMedia, let from = entry.balancedStart, let seconds = entry.balancedSeconds { (self.media, self.from, self.seconds) = (media, from, seconds) }
        else if let media = entry.isolationMedia, let from = entry.isolationStart, let seconds = entry.isolationSeconds { (self.media, self.from, self.seconds) = (media, from, seconds) }
        else { return nil }
        id = entry.id
    }
}

/// Something the driver was sent to do with a clip. It finds a clip by its name and by the place it had at the last reading.
/// When the editor has deleted, moved or put in a clip since then, another one of that name can stand in that place, and gets
/// what was meant for the first. The next reading shows it, and when the run is stopped before that, the first reading of the
/// next command.
struct MixErrand: Codable {
    var id: String
    var name: String
    /// Decibels up or down, or one flat volume.
    var steps: Int?
    var volume: Double?
    /// The Amount of Loudness or of Voice Isolation, -1 for switched off.
    var loudness: Double?
    var isolation: Double?
    /// The amount of a Gain effect. With none of these values it is a volume line.
    var gain: Double?
    /// The run was stopped while the driver was at it, so some of it can be missing.
    var halfway: Bool?

    /// Whether a clip has got this since it was last seen, or, with `partly`, a part of it.
    private func landed(on clip: MixClip, since was: MixStanding, partly: Bool = false) -> Bool {
        guard let before = was.state else { return false }
        func reached(_ goal: Double, _ now: Double?, _ then: Double?) -> Bool {
            let now = now ?? -1, then = then ?? -1
            return abs(then - goal) > 1 && (abs(now - goal) <= 1 || (partly && abs(now - then) > 1))
        }
        if let loudness { return reached(loudness, clip.loudness ? clip.loudnessAmount : nil, before.loudness ? before.amount : nil) }
        if let isolation { return reached(isolation, clip.voiceIsolation ? clip.isolationAmount : nil, was.isolation) }
        if let volume { return !clip.keyframed && abs(clip.volume - volume) < 0.1 && before.volume.map { abs($0 - volume) > 0.1 } ?? true }
        if let steps {
            guard !clip.keyframed, let volume = before.volume else { return false }
            let way = steps > 0 ? clip.volume - volume : volume - clip.volume, all = Double(abs(steps))
            // Final Cut goes no further than +12 and -96 dB.
            let limit = clip.volume > 11.95 || clip.volume < -95.95
            return abs(way - all) < 0.1 || (way > 0.5 && way < all && (limit || (partly && abs(way - way.rounded()) < 0.1)))
        }
        if let gain { return abs((before.gain ?? 0) - gain) > 0.6 && (abs((clip.gain ?? 0) - gain) <= 0.6 || (partly && abs((clip.gain ?? 0) - (before.gain ?? 0)) > 0.6)) }
        return clip.keyframed && before.volume != nil
    }

    /// Takes this off a clip that nobody saw without it.
    private func clear(_ was: inout MixStanding) {
        guard var state = was.state else { return }
        if loudness != nil { (state.loudness, state.amount, state.uniformity) = (false, nil, nil) }
        else if isolation != nil { was.isolation = nil }
        else if gain != nil { state.gain = nil }
        else { state.volume = 0 }
        was.state = state
    }

    /// The clips that got what was meant for others, with how they were before.
    ///
    /// Something can only have gone astray when the clip it was meant for has gone, or no longer stands where it stood at the
    /// last reading, and shows nothing of it. (The one that was in hand when the run was stopped may show what was meant for a
    /// third clip.) Then another clip of that name that has just this since the last reading got it. A part of it counts only
    /// on the clip that stands in the old place, after a stop: a volume set by hand soon looks like a part of something.
    ///
    /// Of a clip that came in after that reading nobody knows what it had. It must stand in the old place of one of them. What
    /// one of them explains, starting from a clip as it comes from the browser, is taken off, and anything else on it is the
    /// editor's. A single decibel can be the editor's too.
    static func strays(_ clips: [MixClip], seen: [MixStanding], errands: [MixErrand], frameSeconds: Double) -> [(clip: MixClip, was: MixStanding)] {
        guard !errands.isEmpty else { return [] }
        let now = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), before = Dictionary(seen.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func stands(_ clip: MixClip, inPlaceOf errand: MixErrand) -> Bool { before[errand.id]?.start.map { abs(Double(clip.start) * frameSeconds - $0) < 1.5 * frameSeconds } ?? false }
        let astray = Dictionary(grouping: errands.filter { errand in
            guard let clip = now[errand.id], let was = before[errand.id] else { return true }
            return !stands(clip, inPlaceOf: errand) && (errand.halfway == true || !errand.landed(on: clip, since: was))
        }, by: \.name)
        return clips.compactMap { clip in
            guard var named = astray[clip.name]?.filter({ $0.id != clip.id }), !named.isEmpty else { return nil }
            if let was = before[clip.id] { return named.contains { $0.landed(on: clip, since: was, partly: $0.halfway == true && stands(clip, inPlaceOf: $0)) } ? (clip, was) : nil }
            guard var was = MixStanding(clip, frameSeconds: frameSeconds), errands.contains(where: { $0.name == clip.name && stands(clip, inPlaceOf: $0) }) else { return nil }
            var bare = was
            var state = MixState(clip)
            (state.volume, state.gain, state.loudness, state.amount, state.uniformity) = (0, nil, false, nil, nil)
            (bare.state, bare.isolation) = (state, nil)
            named = named.filter { $0.steps.map { abs($0) > 1 } ?? true && $0.landed(on: clip, since: bare) }
            for errand in named { errand.clear(&was) }
            return named.isEmpty ? nil : (clip, was)
        }
    }
}

/// What the balancer changed on one clip, kept so the run can be undone.
struct MixUndoEntry: Codable {
    var id: String
    var name: String
    var volume: Double
    var gain: Double?
    var loudness: Bool
    /// The Loudness Amount and Uniformity the clip had, when it had Loudness at all.
    var amount: Double?
    var uniformity: Double?
    /// True when a balance set this clip's Loudness, so Undo knows to put it back as it was.
    var dialled: Bool?
    /// Voice Isolation as the clip had it before Reduce Project Echo set it: on or off, and its Amount when the clip
    /// carried the enhancement. `isolated` marks a clip that command changed, so Undo knows to put it back.
    var isolation: Bool?
    var isolationAmount: Double?
    var isolated: Bool?
    /// The Amount that command set, and the stretch of which recording the clip covered then. A piece cut from the
    /// clip later is a new clip to Final Cut: it is known by lying inside that stretch and still carrying that Amount.
    var isolationSet: Double?
    /// The Amount the clip had when the run that set `isolationSet` began, until that run has ended. Stopped, the run
    /// can have left the clip at either.
    var isolationEarlier: Double?
    var isolationMedia: String?
    var isolationStart: Double?
    var isolationSeconds: Double?
    /// The entry was made by Reduce Project Echo alone. Its volume, Gain and Loudness are only what the clip happened
    /// to have then: Undo leaves them be, and a balance that comes later records them afresh.
    var echoOnly: Bool?
    /// The clip had volume keyframes of the editor's own. `volume` is then only the level of the first of them, and Undo
    /// leaves the volume be: no balance touches it on such a clip.
    var keyed: Bool?
    /// The balancer gave this clip volume keyframes. It had one flat volume before, and Undo puts that back.
    var rides: Bool?
    /// The clip's media file, for a clip given keyframes. A piece cut from the clip later is found by it.
    var media: String?
    /// The stretch of that media file the clip covered when it was given keyframes: where it began, and how long it ran.
    /// A piece cut from the clip lies inside it. Another clip made from the same recording does not.
    var sourceStart: Double?
    var sourceSeconds: Double?
    /// The volume line the balancer wrote, as time and level in turn. A clip still carrying these points has the
    /// balancer's keyframes. One whose points differ has been worked on by the editor, and is theirs.
    var line: [Double]?
    /// What the last balance left on the clip, and the stretch of which recording the clip covered then (since 3.4.2).
    /// A piece cut from the clip later is known by lying inside that stretch and still carrying what was set.
    /// After a run that ended this is one state. While a run is under way, and after one that was stopped, it is two:
    /// what the clip had when the run began and what it was to get. The clip may have either, value by value.
    var balanced: [MixState]?
    /// The clip may also carry what lies between those two states: a run is under way, or was stopped while it was at work
    /// on this very clip. Volume goes a decibel at a time, and Loudness one setting after the other.
    var halfway: Bool?
    var balancedMedia: String?
    var balancedStart: Double?
    var balancedSeconds: Double?

    /// Notes what a clip carries, or may carry until a run has ended, and where in its recording it lies.
    mutating func mark(_ clip: MixClip, frameSeconds: Double, _ states: [MixState]) {
        balanced = states
        balancedMedia = clip.mediaKey
        balancedStart = clip.sourceStart
        balancedSeconds = Double(clip.frames) * frameSeconds
        halfway = states.count > 1 ? true : nil
    }

    /// Whether a clip carries anything that the run now under way was to set on it and that it did not have before. `volume`
    /// is false when its plan names the volume it has, because the planned one could not be reached.
    func given(to clip: MixClip, volume: Bool = true) -> Bool {
        guard let balanced, balanced.count == 2 else { return true }
        let (first, goal) = (balanced[0], balanced[1])
        func set(_ now: Double?, _ first: Double?, _ goal: Double?, _ most: Double) -> Bool {
            guard let now, let goal else { return false }
            return abs(now - goal) <= most && first.map { abs($0 - goal) > most } ?? true
        }
        return (volume && !clip.keyframed && set(clip.volume, first.volume, goal.volume, 0.15)) || set(clip.gain, first.gain, goal.gain, 0.6)
            || (clip.loudness && goal.loudness && (!first.loudness || set(clip.loudnessAmount, first.amount, goal.amount, 1)))
    }

    /// Takes over what another entry says about Voice Isolation.
    mutating func takeIsolation(from other: MixUndoEntry) {
        (isolation, isolationAmount, isolated) = (other.isolation, other.isolationAmount, other.isolated)
        (isolationSet, isolationEarlier) = (other.isolationSet, other.isolationEarlier)
        (isolationMedia, isolationStart, isolationSeconds) = (other.isolationMedia, other.isolationStart, other.isolationSeconds)
    }

    /// The entry for a clip that was cut from this one, or copied: what this clip had before is what the piece goes back to.
    /// Nil when it does not carry what was set here, or when there is nothing on it to put back. `also` is how this clip
    /// stands in the timeline, if it does, and how it was last seen. `sure` says that the clip was cut from this one,
    /// whatever it carries, and `between` that it can have been cut while a run had come halfway with this one
    /// (`MixState.likeness`).
    func passed(to clip: MixClip, beside also: [MixState] = [], sure: Bool = false, between: Bool = false) -> MixUndoEntry? {
        guard echoOnly != true else { return nil }
        let noted = balanced ?? []
        let still = MixState.likeness(of: clip, to: noted + also, noted: noted.count, between: between)
        let back = clip.loudness == loudness && (!loudness || amount == nil || (abs((clip.loudnessAmount ?? -9) - amount!) <= 1 && abs((clip.loudnessUniformity ?? -9) - (uniformity ?? -9)) <= 1.5))
        // Loudness that a balance set is mark enough: the Amount is worked out for each clip. Without it the volume and
        // the Gain must be what was set.
        guard sure || (still.loudness && ((clip.loudness && dialled == true && !back) || (still.volume && still.gain))) else { return nil }
        guard (still.loudness && !back) || (still.volume && !clip.keyframed && keyed != true && abs(clip.volume - volume) > 0.15) || (still.gain && clip.gain != nil && abs((clip.gain ?? 0) - (gain ?? 0)) > 0.6) else { return nil }
        var piece = MixUndoEntry(id: clip.id, name: clip.name, volume: volume, gain: gain, loudness: loudness, amount: amount, uniformity: uniformity)
        (piece.dialled, piece.keyed) = (dialled, keyed)
        // What the editor has set on the piece since is theirs, and is what the piece goes back to.
        if !clip.keyframed, !still.volume { (piece.volume, piece.keyed) = (clip.volume, nil) }
        // Without a Gain effect there is none to set back.
        if !still.gain || clip.gain == nil { piece.gain = clip.gain }
        if !still.loudness { (piece.loudness, piece.amount, piece.uniformity, piece.dialled) = (clip.loudness, clip.loudnessAmount, clip.loudnessUniformity, nil) }
        return piece
    }

    /// Whether a clip's volume line is the one written here. An entry from version 2.5.0 holds no line and cannot say no.
    func wrote(_ curve: VolumeCurve?) -> Bool {
        guard let line else { return true }
        guard let curve, !curve.points.isEmpty else { return false }
        return curve.points.allSatisfy { point in
            stride(from: 0, to: line.count - 1, by: 2).contains { abs(line[$0] - point.time) <= 0.02 && abs(line[$0 + 1] - point.level) <= 0.3 }
        }
    }
}

extension MixUndoEntry {
    /// The entry for a clip that got what was meant for another one (`MixErrand`). It goes back to how it was before that.
    init(stray clip: MixClip, was: MixStanding, frameSeconds: Double) {
        let state = was.state
        self.init(id: clip.id, name: clip.name, volume: state?.volume ?? clip.volume, gain: state?.gain, loudness: state?.loudness ?? false, amount: state?.amount, uniformity: state?.uniformity)
        if state?.volume == nil { keyed = true }
        if clip.loudness != loudness || (loudness && abs((clip.loudnessAmount ?? -9) - (amount ?? -9)) > 1) { dialled = true }
        let volumeSame = clip.keyframed ? state?.volume == nil : state?.volume.map { abs($0 - clip.volume) < 0.1 } ?? false
        if dialled != true, volumeSame, abs((clip.gain ?? 0) - (gain ?? 0)) <= 0.6 { echoOnly = true } else { mark(clip, frameSeconds: frameSeconds, [MixState(clip)]) }
        let now = clip.voiceIsolation ? clip.isolationAmount ?? 0 : nil
        if (now == nil) != (was.isolation == nil) || abs((now ?? 0) - (was.isolation ?? 0)) > 1 {
            (isolation, isolationAmount, isolated, isolationSet) = (was.isolation != nil, was.isolation, true, now)
            (isolationMedia, isolationStart, isolationSeconds) = (clip.mediaKey, clip.sourceStart, Double(clip.frames) * frameSeconds)
        }
    }
}

/// How a project's clips were before its first audio balance. Each project has its own record,
/// so balancing one project never costs another its undo.
struct MixUndoRecord: Codable {
    var project: String
    var date: Date
    var entries: [MixUndoEntry]
    /// Written by version 2.5.0 only, and no longer used: each entry now says which stretch of which file it covered.
    var riddenMedia: [String]?
    /// Every clip that was in the timeline during a run (since 3.4.2), as the last run or Undo saw it. One of them that has
    /// no entry was left alone on purpose. It must never be taken for a piece of a clip that was changed, and neither must
    /// a piece that is cut from it.
    var seen: [MixStanding]?
    /// What a run that was stopped had sent the driver to do since its last reading (since 3.4.2). `seen` holds that reading.
    var errands: [MixErrand]?

    /// A clip that a new one may come from, and what speaks for it.
    private struct Origin {
        enum Step: Int {
            /// The new clip stands where that part of the other one would stand, and the other one no longer has that part.
            case cut
            /// The other one no longer has that part, or is gone, and the new clip stands somewhere else: a piece that was moved.
            case moved
            /// The other one still has that part, or it is gone and the new clip has all of it. Nothing was cut from it there,
            /// so the new clip is a copy at most, or the same take put in again.
            case copied
        }
        var place: MixStanding
        var entry: MixUndoEntry?
        /// The other clip as it is now, when the new one can have got something from that.
        var now: MixClip?
        /// Whether the other clip still is in the timeline.
        var stands: Bool
        var step: Step
        /// One of the two is connected or without a picture, and the other is not.
        var unlike: Bool
        /// How much of what the new clip plays the other one never had, in seconds.
        var foreign: Double
        /// Which of the values the other one has, had or was to get the new clip carries.
        var like = MixState.Likeness()
        /// How many of its two ends are ends of the other one too: both for a copy, one for a piece.
        var ends: Int
        /// How far the new clip is from where that part of the other one stood or would stand, in seconds.
        var away: Double
        /// What no balance gives or takes away, and the other one has and the new one has not, or the other way round: a Gain
        /// effect, Voice Isolation.
        var strange = 0
        /// Whether the other clip has lost as much since it was last seen as the new one has.
        var lost = true
        /// Known by standing beside the other one or in its old place alone (`beside`).
        var neighbour = false
        /// The two share less than most of what the new one plays, so only a clip that carries all that a run set there counts.
        var thin = false
        /// A part the other one no longer has, with its beginning or its end: that much makes it a piece of it, wherever it
        /// stands. So it can have been cut while a run was at work on the other one.
        var piece: Bool { step == .cut || (step == .moved && foreign == 0 && ends > 0) }

        /// What speaks against it, the weightiest first. A picture and its sound are cut together, and there each piece goes
        /// with its own kind before all else. A copy can be laid above the very clip it was made from. Hardly any copy has
        /// neither the beginning nor the end of its original, and one made a little longer still has one of them.
        private var against: [Double] {
            [step == .cut && unlike ? 1 : 0, step == .copied && ends == 0 ? 1 : 0, foreign, like.whole ? 0 : 1, lost ? 0 : 1, unlike ? 1 : 0, Double(-ends), Double(step.rawValue), away, stands ? 0 : 1, stands ? 0 : Double(-(place.last ?? 0)), Double(strange)]
        }

        /// With nothing between two of them, a clip that was left alone comes first: then Undo changes nothing.
        func likelier(than other: Origin) -> Bool {
            for (a, b) in zip(against, other.against) where abs(a - b) > 0.01 { return a < b }
            return entry == nil && other.entry != nil
        }
    }

    /// Looks for what a new clip comes from among the clips of the same recording that were there before: the part of the
    /// recording it plays must be one that clip had. A piece can have been made longer since, and so can the clip before
    /// it was cut, so one that stands in its place needs to share only some of it.
    private func origin(of clip: MixClip, in place: MixStanding, entry: MixUndoEntry?, now standing: MixClip?, frameSeconds: Double) -> Origin? {
        let ownClock = place.hidden == nil
        guard let new = MixStanding(clip, frameSeconds: frameSeconds, ownClock: ownClock) else { return nil }
        // By two clocks nothing can be said about what two clips share.
        let before = ownClock || place.hidden == new.hidden ? place : nil
        let now = standing.flatMap { MixStanding($0, frameSeconds: frameSeconds, ownClock: ownClock) }.flatMap { $0.hidden == new.hidden ? $0 : nil }
        let frame = 1.5 * frameSeconds, near = frame * max(1, new.pace)
        let still = now.map(new.shared) ?? 0, common = max(before.map(new.shared) ?? 0, still)
        guard common > min(near, 0.6 * new.seconds) else { return nil }
        // Where that part of the other clip stands now, or would stand.
        let stood = (now ?? before).flatMap { other in other.start.map { $0 + (new.from - other.from) / other.pace } }
        let away = stood.map { abs(new.start! - $0) } ?? 1e9
        let all = standing == nil && before.map { common > $0.seconds - near } == true
        let step = still > common / 2 || all ? Origin.Step.copied : away <= frame ? .cut : .moved
        let thin = step != .cut && common < 0.6 * new.seconds
        guard !thin || clip.loudness else { return nil }
        let unlike = (standing.map { $0.row != .main } ?? place.connected).map { $0 != new.connected } == true || (standing?.audioOnly ?? place.audioOnly).map { $0 != clip.audioOnly } == true
        func ends(_ other: MixStanding) -> Int { (abs(new.from - other.from) < near / 2 ? 1 : 0) + (abs(new.from + new.seconds - other.from - other.seconds) < near / 2 ? 1 : 0) }
        // Sound files are not cut on frame boundaries, so a little more or less says nothing.
        return Origin(place: place, entry: entry, now: standing, stands: standing != nil, step: step, unlike: unlike, foreign: new.seconds - common > max(0.1, near) ? new.seconds - common : 0,
                      ends: max(before.map(ends) ?? 0, now.map(ends) ?? 0), away: away, thin: thin)
    }

    /// A known clip of the same recording that the new one stands right beside, or in whose old place it stands.
    /// Once either of them was slipped, what they play says nothing any more, and this is what is left to go by. The same
    /// goes for a speed change that hides what a clip plays. When the new clip goes on just where the known one ends, or
    /// ends where it begins, it was cut from it.
    private func beside(_ clip: MixClip, in place: MixStanding, entry: MixUndoEntry?, now standing: MixClip?, frameSeconds: Double) -> Origin? {
        guard let new = MixStanding(clip, frameSeconds: frameSeconds), let start = new.start, let long = new.long else { return nil }
        let now = standing.flatMap { MixStanding($0, frameSeconds: frameSeconds) }
        guard (now ?? place).connected == new.connected, (now ?? place).audioOnly == new.audioOnly else { return nil }
        let frame = 1.5 * frameSeconds, near = frame * max(1, new.pace)
        var touching = false, on = false
        if let now, let other = now.start, let length = now.long {
            touching = abs(other < start ? other + length - start : start + long - other) < frame
            on = touching && now.hidden == new.hidden && abs(other < start ? now.from + now.seconds - new.from : new.from + new.seconds - now.from) < near
        }
        // How far the new clip's beginning is behind that of the old place, and its end before that of the old place.
        var inset = (-1e9, -1e9)
        if let from = place.start, let length = place.long { inset = (start - from, from + length - start - long) }
        let sharing = abs(inset.0) < frame || abs(inset.1) < frame
        guard touching || sharing || (inset.0 > 0 && inset.1 > 0) else { return nil }
        var origin = Origin(place: place, entry: entry, now: standing, stands: now != nil, step: on ? .cut : .moved, unlike: false, foreign: new.seconds, ends: 0, away: touching ? 0 : sharing ? 1 : 2, neighbour: true)
        // By one clock the lengths can be compared. By two, the other clip must at least have changed.
        if place.start == nil { return origin }
        if new.hidden == place.hidden, now.map({ $0.hidden == place.hidden }) ?? true { origin.lost = new.seconds < place.seconds - (now?.seconds ?? 0) + near }
        else if let now { origin.lost = now.hidden != place.hidden || abs(now.from - place.from) > near || abs(now.seconds - place.seconds) > near }
        return origin
    }

    /// Gives every piece that was cut since from a clip on record an entry of its own.
    ///
    /// Of the two pieces of a cut only one keeps the clip's identifier. The other is a new clip to Final Cut, with no
    /// entry: until 3.4.2 Undo left it as the balance had set it, said that everything was put back and deleted the
    /// record. And a balance or an echo run after the cut noted down what the earlier run had set as how the piece was
    /// before. Every run and Undo call this first, so from there on a piece is a clip like any other.
    ///
    /// The same footage can be in the timeline more than once, set by hand or balanced to the same values. So a new clip is
    /// first held against the clips it could have been cut from by its place (`Origin.Step.cut`), whatever it carries. Only
    /// a clip that fits none of them is known by what it carries. Clips that were left alone are held against it like the
    /// others, and a piece of one of those gets no entry.
    ///
    /// `underway` says that a run is changing clips just now, so a piece can have been cut in the middle of that. `last` are the
    /// clips of the reading before this one, and `sent` what the driver was sent to do since then. Without them, what a run left
    /// behind when it was stopped counts. A clip that got what was meant for another goes on record too. Returns those.
    @discardableResult
    mutating func adopt(_ clips: [MixClip], frameSeconds: Double, underway: Bool = false, sent: [MixErrand] = [], since last: [MixClip]? = nil) -> Set<String> {
        let before = last.map { $0.compactMap { MixStanding($0, frameSeconds: frameSeconds) } } ?? seen ?? []
        let strays = MixErrand.strays(clips, seen: before, errands: last == nil ? errands ?? [] : sent, frameSeconds: frameSeconds)
        errands = nil
        // Those that were there before come first: a piece may have been cut from one of them since.
        let there = Set(before.map(\.id))
        enter(strays.filter { there.contains($0.clip.id) }, frameSeconds: frameSeconds)
        // A piece can be known by standing beside another piece, so this goes on until nothing more is found.
        var found = trace(clips, frameSeconds: frameSeconds, underway: underway, found: [], latest: nil), latest = found
        while !latest.isEmpty {
            latest = trace(clips, frameSeconds: frameSeconds, underway: underway, found: found, latest: latest)
            found += latest
        }
        let own = Set(entries.map(\.id))
        enter(strays.filter { !there.contains($0.clip.id) && !own.contains($0.clip.id) }, frameSeconds: frameSeconds)
        return Set(strays.map(\.clip.id))
    }

    /// Puts clips on record that got what was meant for others.
    private mutating func enter(_ strays: [(clip: MixClip, was: MixStanding)], frameSeconds: Double) {
        for (clip, was) in strays {
            let stray = MixUndoEntry(stray: clip, was: was, frameSeconds: frameSeconds)
            guard let index = entries.firstIndex(where: { $0.id == clip.id }) else { entries.append(stray); continue }
            let own = entries[index]
            // An entry of the echo command holds volume, Gain and Loudness only in passing.
            if own.echoOnly == true, stray.echoOnly != true { entries[index] = stray }
            if stray.dialled == true { entries[index].dialled = true }
            if own.isolated == true { entries[index].takeIsolation(from: own) } else if stray.isolated == true { entries[index].takeIsolation(from: stray) }
        }
    }

    /// Goes before the record is saved when a run was stopped: nobody has seen yet whether each clip got what the driver was
    /// `sent` to do since the last reading, which found these `clips`.
    mutating func leave(_ sent: [MixErrand], inHand: Set<String>, clips: [MixClip], frameSeconds: Double) {
        see(clips, frameSeconds: frameSeconds)
        errands = sent.isEmpty ? nil : sent.map { errand in
            var errand = errand
            if inHand.contains(errand.id) { errand.halfway = true }
            return errand
        }
    }

    /// One round of `adopt`. Returns the pieces it found. After the first round only what the round before found is new
    /// (`latest`), so only clips that can come from one of those are looked at again: 200 pieces in a row are known one by the
    /// other, and going through all of them each time took a minute.
    private mutating func trace(_ clips: [MixClip], frameSeconds: Double, underway: Bool, found: [MixStanding], latest: [MixStanding]?) -> [MixStanding] {
        let own = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fresh = [MixStanding]()
        var places = (seen ?? []) + found
        let known = Set(own.keys).union(places.map(\.id))
        guard !known.isEmpty else { return [] }
        let listed = Set(places.map(\.id))
        places += entries.filter { !listed.contains($0.id) }.compactMap(MixStanding.init)
        let recordings = Dictionary(grouping: places, by: \.media)
        let standing = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pieces = [MixUndoEntry]()
        for clip in clips where !known.contains(clip.id) {
            guard let new = MixStanding(clip, frameSeconds: frameSeconds) else { continue }
            let media = new.media, seconds = Double(clip.frames) * frameSeconds
            if let latest {
                guard latest.contains(where: { place in
                    place.media == media && (origin(of: clip, in: place, entry: own[place.id], now: standing[place.id], frameSeconds: frameSeconds) != nil
                                             || beside(clip, in: place, entry: own[place.id], now: standing[place.id], frameSeconds: frameSeconds) != nil)
                }) else { continue }
            }
            // A clip as it comes from the browser, with nothing on it. No run left it halfway, and it is a piece of a clip that
            // was changed only if a run left that one just so.
            let untouched = !clip.keyframed && abs(clip.volume) < 0.05 && clip.gain == nil && !clip.loudness && clip.loudnessAmount == nil && !clip.voiceIsolation && clip.isolationAmount == nil
            // After a run that was stopped halfway with the other clip, a piece has what that one has now. Only when that one has
            // gone can it have anything on the way.
            func partway(_ origin: Origin) -> Bool { origin.entry?.halfway == true && (underway || !origin.stands) && origin.piece && origin.foreign < new.seconds && !untouched }
            var again = false
            func compared(_ origin: Origin) -> Origin? {
                var origin = origin
                // What a run may have left on a clip it changed, or how a clip that was left alone was when it was last seen.
                var noted = origin.entry.flatMap { $0.echoOnly == true ? nil : $0.balanced ?? [] } ?? (origin.place.state.map { [$0] } ?? [])
                if MixState.lacks(clip, of: noted + (origin.now.map { [MixState($0)] } ?? [])) || (origin.place.isolation != nil && !clip.voiceIsolation && clip.isolationAmount == nil) {
                    // From the first frame to the last what a clip that has gone was: that take, put in again.
                    if !origin.stands, origin.ends == 2 { again = true }
                    return nil
                }
                // A copy counts by what a run set, and not by a volume the editor has set on the other clip since: a clip that
                // has just that may never have had anything to do with it. With the same settings of Loudness, or the volume a
                // run set and all else as the other clip has it now, it has. A record from before 3.4.2 does not say what was
                // set. Which of its values a run had set when it was stopped shows on the other clip.
                if origin.step == .copied, let entry = origin.entry, let now = origin.now {
                    let halfway = entry.halfway == true
                    let theirs = !MixState.likeness(of: now, to: noted, noted: noted.count, between: halfway).whole
                    let set = !clip.keyframed && abs(clip.volume - entry.volume) > 0.15 && MixState.likeness(of: clip, to: noted, noted: noted.count, between: halfway).volume
                    let same = now.loudnessAmount.map { abs($0 - (clip.loudnessAmount ?? -9)) <= 1 } == true
                    let alike = (set || same) && MixState.likeness(of: clip, to: [MixState(now)], noted: 0, between: false).whole
                    if theirs, noted.isEmpty || !alike { origin.now = nil }
                    if !theirs, !underway { noted = [] }
                }
                // A piece was cut after the last reading, so it can have what the other clip had then, whoever set that.
                let last = origin.entry != nil && origin.step != .copied ? origin.place.state.map { [$0] } ?? [] : []
                origin.like = MixState.likeness(of: clip, to: noted + last + (origin.now.map { [MixState($0)] } ?? []), noted: noted.count, between: partway(origin))
                if let other = standing[origin.place.id] { origin.strange = ((other.gain == nil) != (clip.gain == nil) ? 1 : 0) + (other.voiceIsolation != clip.voiceIsolation ? 1 : 0) }
                if origin.thin, !origin.like.whole { return nil }
                return untouched && origin.entry != nil && !origin.like.whole ? nil : origin
            }
            var origins = (recordings[media] ?? []).compactMap { place in
                origin(of: clip, in: place, entry: own[place.id], now: standing[place.id], frameSeconds: frameSeconds).flatMap(compared)
            }
            // Unless it is just as one that is there now, from the first frame to the last: then it is a copy of that one.
            guard !again || origins.contains(where: { $0.ends == 2 && $0.like.whole }) else { continue }
            func best(_ from: [Origin]) -> Origin? { from.min { $0.likelier(than: $1) } }

            // The editor changed the Loudness of a piece, or unticked it, and left the volume and the Gain a run set. A piece no
            // longer stands where it was cut when it was moved, or when a pause before it was deleted.
            func redone(_ origin: Origin) -> Bool {
                guard !origin.like.loudness, origin.like.volume, origin.like.gain else { return false }
                return origin.like.unticked || (clip.loudnessAmount != nil && origin.step != .copied && (origin.foreign == 0 || (origin.neighbour && origin.lost)))
            }
            // What a balance set. A clip evened out inside is known by its volume line alone.
            func passed(_ origin: Origin) -> MixUndoEntry? {
                let also = (origin.now.map { [MixState($0)] } ?? []) + (origin.step == .copied ? [] : origin.place.state.map { [$0] } ?? [])
                return origin.entry?.passed(to: clip, beside: also, sure: origin.step == .cut || redone(origin), between: partway(origin))
            }
            // Loudness that is on says a good deal by itself, because a balance works its Amount out for each clip. Without
            // it the volume and the Gain must be the same too. A clip that fits and has nothing to put back counts as well:
            // left out of this, it gave its place to the next best, and a copy of it was put back to what that one had.
            func carries(_ origin: Origin) -> Bool { (origin.like.loudness && (clip.loudness || origin.like.whole)) || redone(origin) }
            // What the echo command set.
            func isolated(_ origin: Origin) -> Bool {
                guard clip.voiceIsolation, let amount = clip.isolationAmount else { return false }
                let set = origin.entry?.isolated == true ? [origin.entry?.isolationSet, origin.entry?.isolationEarlier] : [origin.place.isolation]
                return set.contains { $0.map { abs($0 - amount) <= 1 } ?? false }
            }

            let ridden = clip.keyframed ? covering(media: media, sourceStart: clip.sourceStart, seconds: seconds, curve: clip.curve, besides: clip.id) : nil
            // A record from before 3.4.2 does not name the clips that were left alone. There the clip beside it may be one of those.
            func takes(_ origin: Origin) -> Bool { carries(origin) || isolated(origin) }
            if seen != nil, !origins.contains(where: { $0.step == .cut || ($0.like.whole && $0.ends > 0) }) {
                // The rest of a song put in behind a balanced one, with its volume matched by hand, was not cut from it. Loudness
                // just as a balance set it is mark enough all the same.
                let beside = (recordings[media] ?? []).compactMap { beside(clip, in: $0, entry: own[$0.id], now: standing[$0.id], frameSeconds: frameSeconds).flatMap(compared) }
                    .filter { $0.lost || (clip.loudness && $0.like.loudness) }
                // Hardly any copy has neither the beginning nor the end of its original. One that a piece is missing from comes first.
                let whole = origins.contains { $0.like.whole }
                if !origins.contains(where: takes) || beside.contains(where: { ($0.like.whole && ($0.lost || !whole)) || ($0.step == .cut && takes($0)) }) { origins = beside }
            }
            // Clips one above the other are cut together. Then the one that the piece still takes after comes first. A clip with
            // nothing of any that it could have been cut from, and with all that another one of the recording was given, is a
            // copy of that one, laid where the first stood.
            let cut = origins.filter { $0.step == .cut }
            let copy = !cut.contains(where: takes) && origins.contains { $0.like.whole || ($0.entry?.isolated == true && isolated($0)) }
            let sure = best(cut.filter { !$0.unlike && takes($0) }) ?? (copy ? nil : best(cut))
            let from = sure ?? best(origins.filter(carries)), echoed = [sure, from].compactMap { $0 }.first(where: isolated) ?? best(origins.filter(isolated))
            let whole = ridden == nil ? from.flatMap(passed) : nil
            let echo = echoed.flatMap { $0.entry?.isolated == true && isolated($0) ? $0.entry : nil }
            guard ridden != nil || whole != nil || echo != nil else { continue }
            var piece: MixUndoEntry
            if let ridden {
                piece = MixUndoEntry(id: clip.id, name: clip.name, volume: ridden.volume, gain: ridden.gain, loudness: ridden.loudness, amount: ridden.amount, uniformity: ridden.uniformity)
                (piece.dialled, piece.rides, piece.line) = (ridden.dialled, true, ridden.line)
                (piece.media, piece.sourceStart, piece.sourceSeconds) = (media, clip.sourceStart, seconds)
            } else if let whole {
                piece = whole
            } else {
                piece = MixUndoEntry(id: clip.id, name: clip.name, volume: clip.volume, gain: clip.gain, loudness: clip.loudness, amount: clip.loudnessAmount, uniformity: clip.loudnessUniformity)
                piece.echoOnly = true
            }
            if piece.echoOnly != true { piece.mark(clip, frameSeconds: frameSeconds, [MixState(clip)]) }
            if let echo {
                piece.takeIsolation(from: echo)
                (piece.isolationMedia, piece.isolationStart, piece.isolationSeconds) = (media, clip.sourceStart, seconds)
            }
            pieces.append(piece)
            var place = new
            (place.start, place.long) = (nil, nil)
            fresh.append(place)
        }
        entries += pieces
        return fresh
    }

    /// Notes, when a run has ended, what each balanced clip really carries and where it lies, and which clips there are.
    /// Call `adopt` first: a piece cut while the run was under way is known by what was noted before. `balanced` says that
    /// it was a balance: a clip that went while that was at work can come back from the clipboard with all it was to get.
    mutating func settle(_ clips: [MixClip], frameSeconds: Double, balanced: Bool = false) {
        let standing = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in entries.indices where entries[index].echoOnly != true {
            if let clip = standing[entries[index].id] { entries[index].mark(clip, frameSeconds: frameSeconds, [MixState(clip)]) }
            else if balanced, let goal = entries[index].balanced?.last { (entries[index].balanced, entries[index].halfway) = ([goal], nil) }
        }
        see(clips, frameSeconds: frameSeconds)
    }

    /// Notes these clips as they stand in the timeline during a run. One that has gone since stays as it was last seen.
    mutating func see(_ clips: [MixClip], frameSeconds: Double) {
        var found = Dictionary((seen ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let reading = (found.values.compactMap(\.last).max() ?? 0) + 1
        for clip in clips {
            guard var place = MixStanding(clip, frameSeconds: frameSeconds) else { continue }
            place.last = reading
            found[clip.id] = place
        }
        seen = found.values.sorted { $0.id < $1.id }
    }

    /// Writes the record down, or takes the file away when nothing is on record any more.
    func store() { if entries.isEmpty { Self.remove(project: project) } else { _ = save() } }

    /// The clips that were in the timeline when it was last read for this record. One from before 3.4.2 names only those it
    /// changed.
    var known: Set<String> {
        guard let seen else { return Set(entries.map(\.id)) }
        let newest = seen.compactMap(\.last).max()
        return Set(seen.filter { $0.last == newest }.map(\.id))
    }

    /// Goes before the record is saved at the end of a run or an Undo, however it ended. The clips a run never got to are as
    /// they were, and so is their entry (`untouched`: the one each had before, nil for none): what the editor sets on them
    /// from here on is theirs. Until 3.4.2 every clip of the plan stayed on record, and Undo took that back too. Of the
    /// clips it did get to, only the ones `inHand` when it was stopped can have been left halfway.
    mutating func close(untouched: [String: MixUndoEntry?] = [:], inHand: Set<String> = []) {
        entries.removeAll { untouched.keys.contains($0.id) }
        entries += untouched.values.compactMap { $0 }.sorted { $0.id < $1.id }
        for index in entries.indices where !inHand.contains(entries[index].id) { entries[index].halfway = nil }
    }

    /// The entry of the evened-out clip that a keyframed clip is, or is a piece of. Nil when the keyframes are not
    /// the balancer's: then they are the editor's own, and are left alone.
    func ride(for id: String, media: String?, sourceStart: Double, seconds: Double, curve: VolumeCurve?) -> MixUndoEntry? {
        if let own = entries.first(where: { $0.id == id }), own.rides == true { return own.wrote(curve) ? own : nil }
        return covering(media: media, sourceStart: sourceStart, seconds: seconds, curve: curve, besides: id)
    }

    /// An evened-out clip, other than `id`, that a clip is a piece of: the same file, inside the stretch that clip
    /// covered, and still carrying the volume line written for it.
    func covering(media: String?, sourceStart: Double, seconds: Double, curve: VolumeCurve?, besides id: String) -> MixUndoEntry? {
        guard let media else { return nil }
        return entries.first { entry in
            guard entry.id != id, entry.rides == true, entry.media == media, entry.wrote(curve) else { return false }
            // A record written by version 2.5.0 holds no stretch. There the media file alone decides.
            guard let from = entry.sourceStart, let length = entry.sourceSeconds else { return true }
            return sourceStart >= from - 0.1 && sourceStart + seconds <= from + length + 0.1
        }
    }

    /// Where the records are kept.
    static var folder: URL {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("FCP Audio Master", isDirectory: true)
        // Versions before 2.2 kept this folder under the helper's old name. Carry it over once, record and all.
        let earlier = support.appendingPathComponent("SF Outline Captions", isDirectory: true)
        if !files.fileExists(atPath: folder.path), files.fileExists(atPath: earlier.path) {
            try? files.moveItem(at: earlier, to: folder)
        }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Versions before 2.3 kept one record, for whichever project was balanced last.
    private static func single(in folder: URL) -> URL { folder.appendingPathComponent("last-audio-balance.json") }

    /// A file name for a project's record. Two different project names never share one: characters a file name cannot
    /// hold are written as codes, and a short fingerprint of the whole name follows, which also keeps long names apart.
    static func file(for project: String, in folder: URL) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_.()"))
        let readable = String((project.addingPercentEncoding(withAllowedCharacters: allowed) ?? "project").prefix(80))
        var fingerprint: UInt64 = 0xcbf29ce484222325
        for byte in project.utf8 { fingerprint = (fingerprint ^ UInt64(byte)) &* 0x100000001b3 }
        return folder.appendingPathComponent("undo \(readable) \(String(fingerprint, radix: 16)).json")
    }

    /// The file name version 2.3.0 used, which let two names differing only in a slash or colon share a record.
    private static func earlierFile(for project: String, in folder: URL) -> URL {
        let name = String(project.map { "/:\\".contains($0) ? "-" : $0 })
        return folder.appendingPathComponent("undo \(name).json")
    }

    private static func read(_ file: URL, project: String?) -> MixUndoRecord? {
        guard let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(MixUndoRecord.self, from: data),
              project == nil || record.project == project else { return nil }
        return record
    }

    /// The record for a project, or nil when it has not been balanced.
    static func load(project: String, in folder: URL = MixUndoRecord.folder) -> MixUndoRecord? {
        read(file(for: project, in: folder), project: project) ?? read(earlierFile(for: project, in: folder), project: project)
            ?? read(single(in: folder), project: project)
    }

    /// Writes the record. False when it could not be written. A record with nothing in it needs no file.
    @discardableResult
    func save(in folder: URL = MixUndoRecord.folder) -> Bool {
        guard !entries.isEmpty else { return true }
        guard let data = try? JSONEncoder().encode(self),
              (try? data.write(to: Self.file(for: project, in: folder), options: .atomic)) != nil else { return false }
        // Records from earlier versions are spent once this project has a record of its own.
        Self.removeEarlier(project: project, in: folder)
        return true
    }

    static func remove(project: String, in folder: URL = MixUndoRecord.folder) {
        try? FileManager.default.removeItem(at: file(for: project, in: folder))
        removeEarlier(project: project, in: folder)
    }

    private static func removeEarlier(project: String, in folder: URL) {
        for earlier in [earlierFile(for: project, in: folder), single(in: folder)] where read(earlier, project: project) != nil {
            try? FileManager.default.removeItem(at: earlier)
        }
    }

    /// Names of the projects that have a balance to undo.
    static func projects(in folder: URL = MixUndoRecord.folder) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var names = Set(files.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("undo ") }.compactMap { read($0, project: nil)?.project })
        if let earlier = read(single(in: folder), project: nil) { names.insert(earlier.project) }
        return names.sorted()
    }
}
