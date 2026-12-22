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
    /// Where the driver looks for it, in timeline frames: the clip that begins there, or else the one that ends there.
    var start: Int
    var end: Int
    /// Decibels up or down, or one flat volume.
    var steps: Int?
    var volume: Double?
    /// The Amount of Loudness, -1 for switched off, and its Uniformity.
    var loudness: Double?
    var uniformity: Double?
    /// The Amount of Voice Isolation, -1 for switched off.
    var isolation: Double?
    /// The amount of a Gain effect. With none of these values it is a volume line.
    var gain: Double?
    /// The run was stopped while the driver was at it, so some of it can be missing.
    var halfway: Bool?

    /// The settings of a clip that a run can change. `setting` says which one an errand is about.
    private enum Setting { case volume, loudness, isolation, gain }
    private var setting: Setting { loudness != nil ? .loudness : isolation != nil ? .isolation : gain != nil ? .gain : .volume }

    /// A setting as numbers to compare, -9 for one that is switched off. Keyframes make a volume of its own kind.
    private static func value(_ setting: Setting, _ state: MixState, isolation: Double?) -> [Double] {
        switch setting {
        case .volume: state.volume.map { [$0, 0] } ?? [0, 999]
        case .loudness: state.loudness ? [state.amount ?? 0, state.uniformity ?? 0] : [-9, -9]
        case .isolation: [isolation ?? -9]
        case .gain: [state.gain ?? 0]
        }
    }
    private static func same(_ setting: Setting, _ one: [Double], _ other: [Double]) -> Bool {
        let most = setting == .volume ? 0.1 : setting == .gain ? 0.6 : 1
        return zip(one, other).allSatisfy { abs($0 - $1) <= most }
    }

    /// The settings in which a clip is not as it was at another moment.
    private static func changed(_ clip: MixClip, since was: MixStanding) -> [Setting] {
        guard let state = was.state else { return [] }
        let now = MixState(clip), amount = clip.voiceIsolation ? clip.isolationAmount ?? 0 : nil
        return [Setting.volume, .loudness, .isolation, .gain].filter { !same($0, value($0, now, isolation: amount), value($0, state, isolation: was.isolation)) }
    }

    /// Does this to a clip as it was.
    private func apply(to was: inout MixStanding) {
        guard var state = was.state else { return }
        if let loudness { state.loudness = loudness >= 0; if loudness >= 0 { (state.amount, state.uniformity) = (loudness, uniformity ?? state.uniformity) } }
        else if let isolation { was.isolation = isolation < 0 ? nil : isolation }
        else if let gain { state.gain = gain }
        else if let volume { state.volume = volume }
        // Final Cut goes no further than +12 and -96 dB.
        else if let steps { state.volume = state.volume.map { max(-96, min(12, $0 + Double(steps))) } }
        else { state.volume = nil }
        was.state = state
    }

    /// Gives a clip as it is one setting back from how it was.
    private static func put(_ setting: Setting, from base: MixStanding, on was: inout MixStanding) {
        guard let state = base.state, var now = was.state else { return }
        switch setting {
        case .volume: now.volume = state.volume
        case .loudness: (now.loudness, now.amount, now.uniformity) = (state.loudness, state.amount, state.uniformity)
        case .isolation: was.isolation = base.isolation
        case .gain: now.gain = state.gain
        }
        was.state = now
    }

    /// What a clip shows of this since a moment: nothing, all of it, what can be a part of it, or another change.
    private enum Sign { case none, all, part, other }
    private func sign(on clip: MixClip, since was: MixStanding) -> Sign {
        guard let before = was.state else { return .other }
        var done = was
        apply(to: &done)
        guard let after = done.state else { return .other }
        let from = Self.value(setting, before, isolation: was.isolation), goal = Self.value(setting, after, isolation: done.isolation)
        let to = Self.value(setting, MixState(clip), isolation: clip.voiceIsolation ? clip.isolationAmount ?? 0 : nil)
        if Self.same(setting, to, from) { return .none }
        if Self.same(setting, to, goal) { return .all }
        guard let steps else { return .part }
        // On its way a volume goes by whole decibels.
        guard to[1] == from[1] else { return .other }
        let way = steps > 0 ? to[0] - from[0] : from[0] - to[0]
        return way > 0 && way < Double(abs(steps)) && abs(way - way.rounded()) < 0.1 ? .part : .other
    }

    /// The clips that got what was meant for others, with how they were before.
    ///
    /// Something has gone astray when the clip it was meant for has gone, or shows nothing of it, or something else. Then
    /// another clip of that name that shows just this since the last reading got it, and that one stands where the driver was
    /// sent, or took the place of the clip it was meant for. While the run goes on it need not stand there any more, when it is
    /// certain that something is missing elsewhere.
    ///
    /// After a run was `stopped` the place decides: what it had sent is held against the timeline when the next command is
    /// chosen, and that can be days later. A clip the editor has since set to just what the others had got is theirs. A part of
    /// something counts only for what was in hand at the stop, only in its place, and only while the right clip is still there
    /// without it. When in doubt a clip is left alone: to take back what was set by hand is the worse mistake.
    static func strays(_ clips: [MixClip], seen: [MixStanding], errands: [MixErrand], stopped: Bool, frameSeconds: Double) -> [(clip: MixClip, was: MixStanding)] {
        guard !errands.isEmpty else { return [] }
        let now = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), before = Dictionary(seen.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let named = Dictionary(grouping: errands, by: \.name)
        func others(_ clip: MixClip) -> [MixErrand] { (named[clip.name] ?? []).filter { $0.id != clip.id } }
        // Which clip has the place of another one, however much was trimmed, deleted or put in further forward since. When that
        // one has gone or was moved back, the one behind it closed up and began there. When it was moved forward, the one
        // before it was pushed back and ended there.
        func frame(_ seconds: Double) -> Int { Int((seconds / frameSeconds).rounded()) }
        let newest = seen.compactMap(\.last).max(), line = seen.filter { $0.connected == false && $0.last == newest && $0.start != nil && $0.long != nil }
        let beginning = Dictionary(line.map { (frame($0.start!), $0.id) }, uniquingKeysWith: { first, _ in first }), ending = Dictionary(line.map { (frame($0.start! + $0.long!), $0.id) }, uniquingKeysWith: { first, _ in first })
        var heirs = [String: String]()
        for errand in errands {
            guard let was = before[errand.id], was.connected == false, let start = was.start, let long = was.long else { continue }
            // Every stop finds one clip in hand. When that one shows nothing of it, nothing had been done yet, on any clip.
            if stopped, errand.halfway == true, let clip = now[errand.id], errand.sign(on: clip, since: was) == .none { continue }
            let ahead = ending[frame(start)], behind = beginning[frame(start + long)]
            func passed(_ other: String?, _ order: (Int, Int) -> Bool) -> Bool { other.flatMap { now[$0] }.map { other in now[errand.id].map { order($0.start, other.start) } ?? false } ?? false }
            if passed(ahead, <) { heirs[errand.id] = ahead } else if now[errand.id] == nil || passed(behind, >) { heirs[errand.id] = behind }
        }
        func stands(_ clip: MixClip, for errand: MixErrand) -> Bool {
            let start = clip.start - clip.startPad
            return abs(start - errand.start) <= 1 || abs(start + clip.frames - errand.end) <= 1 || heirs[errand.id] == clip.id
        }
        // After a stop, a setting on a clip nothing was sent to is the editor's. When it is just what an errand did, they went on
        // with it by hand, and then the clip that shows it in the place of another is as likely to be one of theirs.
        let own = Dictionary(grouping: errands, by: \.id)
        let hands = !stopped ? [] : clips.flatMap { clip -> [(clip: MixClip, was: MixStanding, setting: Setting)] in
            guard let was = before[clip.id] else { return [] }
            return changed(clip, since: was).filter { setting in
                !(own[clip.id] ?? []).contains { $0.setting == setting } && !others(clip).contains { $0.setting == setting && stands(clip, for: $0) && $0.sign(on: clip, since: was) == .all }
            }.map { (clip, was, $0) }
        }
        var known = [[Double?]: Bool]()
        func byHand(_ errand: MixErrand) -> Bool {
            guard !hands.isEmpty else { return false }
            let kind = [errand.steps.map(Double.init), errand.volume, errand.loudness, errand.uniformity, errand.isolation, errand.gain]
            if let known = known[kind] { return known }
            let found = hands.contains { $0.setting == errand.setting && errand.sign(on: $0.clip, since: $0.was) == .all }
            known[kind] = found
            return found
        }
        func half(_ errand: MixErrand, on clip: MixClip, since was: MixStanding) -> Bool {
            errand.halfway == true && now[errand.id] != nil && stands(clip, for: errand) && errand.sign(on: clip, since: was) == .part
        }
        let astray = Dictionary(grouping: errands.compactMap { errand -> (errand: MixErrand, certain: Bool)? in
            guard let clip = now[errand.id], let was = before[errand.id] else { return (errand, false) }
            // The driver goes by the place. A clip that still begins there got it, and what it does not show the editor took off.
            if stopped, abs(clip.start - clip.startPad - errand.start) <= 1 { return nil }
            let others = others(clip), sign = errand.sign(on: clip, since: was)
            // What it shows can also be what was meant for a third clip, or a part of that. After a stop, one that has gone since
            // says nothing about a part: this one closed up when it was deleted.
            func another(_ sign: Sign) -> Bool { others.contains { ($0.halfway == true || sign == .all) && (!stopped || sign == .all || now[$0.id] != nil) && $0.sign(on: clip, since: was) == sign && stands(clip, for: $0) } }
            switch sign {
            case .all: return another(.part) || (errand.halfway == true && another(.all)) ? (errand, false) : nil
            case .part where errand.halfway == true: return another(.all) || another(.part) ? (errand, false) : nil
            case .none: return (errand, errand.halfway != true)
            case .part, .other: return (errand, another(.all))
            }
        }, by: \.errand.name)
        return clips.compactMap { clip in
            let missing = (astray[clip.name] ?? []).filter { $0.errand.id != clip.id }
            guard !missing.isEmpty else { return nil }
            let others = others(clip)
            if let was = before[clip.id] {
                func shows(_ errand: MixErrand) -> Bool { errand.sign(on: clip, since: was) == .all }
                if missing.contains(where: { half($0.errand, on: clip, since: was) }) { return (clip, was) }
                guard missing.contains(where: { shows($0.errand) }) else { return nil }
                return others.contains { stands(clip, for: $0) && shows($0) && !byHand($0) } || (!stopped && missing.contains { $0.certain && shows($0.errand) }) ? (clip, was) : nil
            }
            // Of a clip that came in since then nobody saw what it had. It stands where the driver was sent, and what it has now
            // is what it had and what it got. Put in after a stop, in the place of one that has gone, it is the editor's.
            let likely = stopped ? missing.filter { now[$0.errand.id] != nil && ($0.errand.halfway != true || stands(clip, for: $0.errand)) } : missing
            guard !clip.bare, others.contains(where: { stands(clip, for: $0) }), var was = MixStanding(clip, frameSeconds: frameSeconds) else { return nil }
            func got(_ errand: MixErrand, on base: MixStanding) -> Bool { (errand.sign(on: clip, since: base) == .all && !byHand(errand)) || half(errand, on: clip, since: base) }
            // Cut out and pasted, copied or cut from a clip that was there, it had what that one had, at the last reading or since.
            let near = 1.5 * frameSeconds * max(1, was.pace)
            // One that has gone may have had what was meant for it. Then that did not go to this one as well. By two clocks
            // nothing can be said about what they share, and one that is just like it is enough to leave it alone.
            var bases = [(rank: Int, place: MixStanding, had: String?)]()
            for place in seen where place.media == was.media {
                let apart = place.hidden != was.hidden
                guard apart || (place.from < was.from + near && place.from + place.seconds > was.from + was.seconds - near) else { continue }
                // It is one that has gone, a piece that one still there no longer has, or a copy, the likeliest first.
                let other = now[place.id].flatMap { MixStanding($0, frameSeconds: frameSeconds) }, whole = abs(place.from - was.from) < near && abs(place.seconds - was.seconds) < near
                let rank = apart ? 9 : other.map { $0.shared(was) < was.seconds / 2 ? 1 : whole ? 2 : 4 } ?? (whole ? 0 : 3)
                bases.append((rank, place, nil))
                var since = other ?? place
                if other == nil { for errand in errands where errand.id == place.id { errand.apply(to: &since) } }
                bases.append((rank, since, other == nil ? place.id : nil))
            }
            if bases.contains(where: { changed(clip, since: $0.place).isEmpty }) { return nil }
            let fitting = bases.compactMap { base -> (rank: Int, place: MixStanding)? in
                guard base.rank < 9 else { return nil }
                var here = false
                for setting in changed(clip, since: base.place) {
                    let found = likely.map(\.errand).filter { $0.id != base.had && $0.setting == setting && got($0, on: base.place) }
                    guard !found.isEmpty else { return nil }
                    if found.contains(where: { stands(clip, for: $0) }) { here = true }
                }
                // What was sent to just this place explains it best.
                return (base.rank + (here ? 0 : 9), base.place)
            }
            if let base = fitting.min(by: { $0.rank < $1.rank }) {
                for setting in changed(clip, since: base.place) { put(setting, from: base.place, on: &was) }
                return (clip, was)
            }
            // From the browser it comes with nothing on it. What an errand explains is taken off, and anything else is the
            // editor's. A single decibel can be the editor's too.
            var bare = was, nothing = MixState(clip)
            (nothing.volume, nothing.gain, nothing.loudness, nothing.amount, nothing.uniformity) = (0, nil, false, nil, nil)
            (bare.state, bare.isolation) = (nothing, nil)
            let found = likely.map(\.errand).filter { $0.steps.map { abs($0) > 1 } ?? true && got($0, on: bare) }
            for errand in found { put(errand.setting, from: bare, on: &was) }
            return found.isEmpty ? nil : (clip, was)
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

    /// Whether a clip is just as it was when the run now under way took it up. A volume line the balancer writes can go on a
    /// clip that had one from it before.
    func unchanged(_ clip: MixClip) -> Bool {
        guard let balanced, balanced.count == 2, rides != true || !clip.keyframed else { return false }
        return MixState.likeness(of: clip, to: [balanced[0]], noted: 1, between: false).whole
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
        func far(_ now: Double?, _ then: Double?) -> Bool { abs((now ?? -9) - (then ?? -9)) > 1 }
        if clip.loudness != loudness || (loudness && (far(clip.loudnessAmount, amount) || far(clip.loudnessUniformity, uniformity))) { dialled = true }
        let volumeSame = clip.keyframed ? state?.volume == nil : state?.volume.map { abs($0 - clip.volume) < 0.1 } ?? false
        if dialled != true, volumeSame, abs((clip.gain ?? 0) - (gain ?? 0)) <= 0.6 { echoOnly = true } else { mark(clip, frameSeconds: frameSeconds, [MixState(clip)]) }
        let now = clip.voiceIsolation ? clip.isolationAmount ?? 0 : nil
        if (now == nil) != (was.isolation == nil) || abs((now ?? 0) - (was.isolation ?? 0)) > 1 {
            (isolation, isolationAmount, isolated, isolationSet) = (was.isolation != nil, was.isolation, true, now)
            (isolationMedia, isolationStart, isolationSeconds) = (clip.mediaKey, clip.sourceStart, Double(clip.frames) * frameSeconds)
        }
    }
}

extension MixClip {
    /// Nothing is set on it, as when it comes from the browser.
    var bare: Bool { !keyframed && abs(volume) < 0.05 && gain == nil && !loudness && loudnessAmount == nil && !voiceIsolation && isolationAmount == nil }

    /// The clip with the settings it had at another moment.
    func like(_ was: MixStanding) -> MixClip {
        guard let state = was.state else { return self }
        var clip = self
        if let volume = state.volume { (clip.volume, clip.keyframed) = (volume, false) }
        (clip.gain, clip.loudness, clip.loudnessAmount, clip.loudnessUniformity) = (state.gain, state.loudness, state.amount, state.uniformity)
        (clip.voiceIsolation, clip.isolationAmount) = (was.isolation != nil, was.isolation)
        return clip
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
        let strays = MixErrand.strays(clips, seen: before, errands: last == nil ? errands ?? [] : sent, stopped: last == nil, frameSeconds: frameSeconds)
        let standing = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A run stopped between ticking Voice Isolation and setting its Amount left the clip in hand with the Amount that had
        // when it was last on, or with 50, where Final Cut begins. The editor may have set another one since.
        var ticked = [String: [Double]]()
        for errand in last == nil ? errands ?? [] : [] where errand.halfway == true && (errand.isolation ?? -1) >= 0 {
            guard let entry = entries.first(where: { $0.id == errand.id && $0.isolated == true }) else { continue }
            ticked[errand.id] = [entry.isolationAmount ?? 50] + [standing[errand.id].flatMap { $0.voiceIsolation ? $0.isolationAmount : nil }].compactMap { $0 }
        }
        errands = nil
        // Those that were there before come first: a piece may have been cut from one of them since. The others are traced as
        // they were before they got that.
        let there = Set(before.map(\.id)), came = strays.filter { !there.contains($0.clip.id) }
        enter(strays.filter { there.contains($0.clip.id) }, frameSeconds: frameSeconds)
        let earlier = Dictionary(came.map { ($0.clip.id, $0.clip.like($0.was)) }, uniquingKeysWith: { first, _ in first })
        let clips = clips.map { earlier[$0.id] ?? $0 }
        // A piece can be known by standing beside another piece, so this goes on until nothing more is found.
        var found = trace(clips, frameSeconds: frameSeconds, underway: underway, ticked: ticked, found: [], latest: nil), latest = found
        while !latest.isEmpty {
            latest = trace(clips, frameSeconds: frameSeconds, underway: underway, ticked: ticked, found: found, latest: latest)
            found += latest
        }
        enter(came, frameSeconds: frameSeconds)
        for (clip, _) in came {
            if let index = entries.firstIndex(where: { $0.id == clip.id }), entries[index].echoOnly != true { entries[index].mark(clip, frameSeconds: frameSeconds, [MixState(clip)]) }
        }
        // What a stopped run left on a clip is known now, and what is cut from it or copied from here on has just that.
        for index in entries.indices {
            guard let amounts = ticked[entries[index].id] else { continue }
            if amounts.count > 1 { entries[index].isolationSet = amounts[1] } else if entries[index].isolationEarlier == nil { entries[index].isolationEarlier = amounts[0] }
        }
        for index in entries.indices where last == nil {
            guard let clip = standing[entries[index].id], let states = entries[index].balanced, states.count == 2,
                  MixState.likeness(of: clip, to: states, noted: 2, between: entries[index].halfway == true).whole else { continue }
            entries[index].mark(clip, frameSeconds: frameSeconds, [MixState(clip)])
        }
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
    mutating func leave(_ sent: [MixErrand], clips: [MixClip], frameSeconds: Double) {
        see(clips, frameSeconds: frameSeconds)
        errands = sent.isEmpty ? nil : sent
    }

    /// One round of `adopt`. Returns the pieces it found. After the first round only what the round before found is new
    /// (`latest`), so only clips that can come from one of those are looked at again: 200 pieces in a row are known one by the
    /// other, and going through all of them each time took a minute.
    private mutating func trace(_ clips: [MixClip], frameSeconds: Double, underway: Bool, ticked: [String: [Double]], found: [MixStanding], latest: [MixStanding]?) -> [MixStanding] {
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
            let untouched = clip.bare
            // After a run that was stopped halfway with the other clip, a piece has what that one has now. Only when that one has
            // gone can it have anything on the way. So can the whole of it, cut out and pasted somewhere else. A song put in again
            // from the browser is the same from end to end too, but that begins where its file does, and a take that stands
            // just where the other one stood was put there by the editor, with a volume of their own.
            func partway(_ origin: Origin) -> Bool {
                let moved = origin.place.start.flatMap { start in new.start.map { abs($0 - start) > 1.5 * frameSeconds } } ?? false
                let pasted = !origin.stands && origin.ends == 2 && moved && new.from > 0.1
                return origin.entry?.halfway == true && (underway || !origin.stands) && (origin.piece || pasted) && origin.foreign < new.seconds && !untouched
            }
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
            // Unless it is just as one that is there now, from the first frame to the last, or was cut from one by its place and by
            // all it carries.
            guard !again || origins.contains(where: { ($0.ends == 2 || $0.step == .cut) && $0.like.whole }) else { continue }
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
                // A record from before 3.4.2 does not say which clips had Voice Isolation from the editor. There only a clip that
                // plays nothing else than the one that was changed goes with it.
                guard seen != nil || origin.step == .cut || origin.foreign == 0 else { return false }
                let set = origin.entry?.isolated == true ? [origin.entry?.isolationSet, origin.entry?.isolationEarlier] + (ticked[origin.place.id] ?? []) : [origin.place.isolation]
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
                (piece.isolationSet, piece.isolationEarlier) = (clip.isolationAmount, nil)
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
            else if balanced, let states = entries[index].balanced, let goal = states.last {
                (entries[index].balanced, entries[index].halfway) = ([goal], nil)
                // Only when it was to get Loudness from this run. Any other it had from the editor.
                if states.count == 2, goal.loudness, !states[0].loudness || abs((goal.amount ?? -9) - (states[0].amount ?? -9)) > 1 { entries[index].dialled = true }
            }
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
