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
        muted()
        musicWithLoudness()
        typedLevels()
        distortion()
        musicLeftAlone()
        await unheard()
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

        // Nobody can say what part of its recording it plays: nothing is measured, nothing changed, and the reports say so.
        var lost = fast
        lost.played = nil
        levels["fast"] = nil
        for scope in [BalanceScope.voices, .music] {
            lost.audioOnly = scope == .music
            lost.role = scope == .music ? "music" : ""
            let plan = scope == .voices ? voices(clips + [lost], levels) : music(clips + [lost], levels).decisions, text = report(plan, scope: scope)
            expect(plan.last!.kind == .skipped && plan.last!.change == 0 && plan.last!.loudness == nil, "a clip that cannot be followed is left alone")
            expect(text.contains("00:01:20:00  fast: has a speed change that could not be followed"), "the \(scope.rawValue) report names it: \(text)")
            expect(!text.contains("with no speech"), "and it is not counted as silent")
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

    /// A clip pulled down until it cannot be heard is muted, in every place that asks, and nothing the balancer sets is.
    static func muted() {
        let cough = measured(-10, floor: -37, peak: -7)
        for (volume, isMuted) in [(-96.0, true), (-77, true), (-50, true), (-49.9, false), (-30, false)] {
            var one = clip("cough", "talk.mov", volume: volume)
            let plan = voices([one, clip("talk", "talk.mov", at: 300)], ["cough": cough, "talk": cough])[0]
            expect((plan.kind == .muted) == isMuted && (plan.loudness == nil) == isMuted && (plan.volumeAfter == volume) == isMuted, "a clip at \(volume) dB: \(plan.kind), volume after \(plan.volumeAfter)")
            expect((LoudnessPlanner.speechLevel([one], levels: ["cough": cough], frameSeconds: frame) == nil) == isMuted, "and its part in the speech level at \(volume) dB")
            // The same with a speed change, beside its own recording.
            one.retimed = true
            let sped = voices([one, clip("talk", "talk.mov", at: 300)], ["cough": cough, "talk": cough])[0]
            expect((sped.loudness == nil) == isMuted && (sped.volumeAfter == volume) == isMuted, "a sped-up clip at \(volume) dB: volume after \(sped.volumeAfter)")
            // And when its parts would be evened out, the way it was done before 3.0.
            let uneven = MixDecision(clip: clip("cough", "talk.mov", volume: volume), kind: .speech, levels: cough)
            let halves = [Stretch(start: 0.5, end: 4), Stretch(start: 5, end: 9)]
            let evened = MixPlanner.ride(uneven, stretches: halves, levels: [measured(-34, floor: -70, peak: -22), measured(-14, floor: -60, peak: -2)], targets: targets)
            expect((evened == nil) == isMuted, "evening out a clip at \(volume) dB")
        }

        // The lowest volume music is set to: the quietest speech there can be, under the loudest music there can be, with a Gain
        // effect at its highest. A second run must know that music for music, and bring it up when the speech has come up.
        let whisper = clip("talk", "talk.mov", volume: -49, sound: false)
        var levels = ["talk": measured(-47, floor: -80, peak: -30), "song": measured(3, floor: -3, peak: 0), "end": measured(-6, floor: -12, peak: -1)]
        levels["song"]?.voice = 3
        var song = clip("song", "song.mp3", frames: 3000, sound: true), end = clip("end", "song.mp3", at: 3000, frames: 90, sound: true)
        song.gain = 12; end.gain = 24
        let first = music([whisper, song, end], levels).decisions
        expect(first[1].kind == .music && first[2].kind == .music && first.dropFirst().allSatisfy { $0.volumeAfter > MixClip.mutedVolume + 0.4 && $0.volumeAfter < -45 }, "music is never set as low as a muted clip: \(first.map(\.volumeAfter))")
        song.volume = first[1].volumeAfter; end.volume = first[2].volumeAfter
        let again = music([whisper, song, end], levels).decisions
        expect(again.dropFirst().allSatisfy { $0.kind == .music && $0.change == 0 }, "a second run knows its own work: \(again.map(\.kind)), \(again.map(\.change))")
        // An ordinary song, set as low as that while the speech was a whisper.
        var tune = clip("tune", "tune.mp3", frames: 3000, sound: true)
        levels["tune"] = measured(-20, floor: -28, peak: -8)
        tune.volume = music([whisper, tune], levels).decisions[1].volumeAfter
        levels["talk"] = measured(-14, floor: -60, peak: -3)
        let later = music([clip("talk", "talk.mov"), tune], levels).decisions[1]
        expect(tune.volume == MixPlanner.lowestMusic && later.kind == .music && later.volumeAfter > -20, "and it comes up with the speech: \(tune.volume) to \(later.volumeAfter)")
    }

    /// Music that has Loudness on is set by how loud it then plays.
    static func musicWithLoudness() {
        let talk = clip("talk", "talk.mov", frames: 3000)
        var song = clip("song", "song.mp3", frames: 3000, sound: true)
        song.role = "music"
        for loud in [-28.0, -20, -12] {
            let levels = ["talk": measured(-22, floor: -55, peak: -8), "song": measured(loud, floor: loud - 8, peak: loud + 10)]
            song.loudness = false; song.loudnessAmount = nil; song.loudnessUniformity = nil; song.volume = 0
            let (bare, aimed) = music([talk, song], levels)
            expect(bare[1].volumeAfter == (aimed.music - loud).rounded(), "without Loudness the file's own level decides: \(bare[1].volumeAfter)")
            // The box unticked: Final Cut keeps the settings, and they do nothing.
            song.loudnessAmount = 40; song.loudnessUniformity = 100
            expect(music([talk, song], levels).decisions[1].volumeAfter == bare[1].volumeAfter, "nor does Loudness count that is switched off")
            for (amount, uniformity) in [(20.0, 50.0), (40, 50), (40, 100), (100, 100), (40, 25), (40, 0)] {
                song.loudness = true; song.loudnessAmount = amount; song.loudnessUniformity = uniformity; song.volume = 0
                let first = music([talk, song], levels).decisions[1]
                // How loud a voice of that level would play with the same setting is what the speech level says, so the two are compared alike.
                var voice = song
                voice.audioOnly = false; voice.role = "dialogue"; voice.row = .main; voice.volume = first.volumeAfter
                var heard = levels["song"]!
                heard.floor = loud - 30
                let plays = LoudnessPlanner.speechLevel([voice], levels: ["song": heard], frameSeconds: frame) ?? 0
                expect(abs(plays - aimed.music) <= 0.5, "a song at \(loud) with Loudness \(amount)/\(uniformity) plays at \(plays), aimed at \(aimed.music)")
                expect(uniformity > 0 || first.volumeAfter == bare[1].volumeAfter, "a Uniformity of 0 does nothing")
                expect(first.note.contains("its Loudness adds") == (first.volumeAfter < bare[1].volumeAfter), "the report can say why it is set lower: \(first.note)")
                song.volume = first.volumeAfter
                expect(music([talk, song], levels).decisions[1].change == 0, "and a second run leaves it alone")
            }
        }

        // One track in two pieces, only one of them with Loudness: as loud on both sides of the cut. With the same Loudness on
        // both they share one volume, as pieces of a track always have.
        let levels = ["talk": measured(-22, floor: -55, peak: -8), "song": measured(-20, floor: -28, peak: -10), "end": measured(-30, floor: -36, peak: -20)]
        var end = clip("end", "song.mp3", at: 3000, frames: 600, sound: true)
        end.role = "music"
        song.loudness = true; song.loudnessAmount = 40; song.loudnessUniformity = 100; song.volume = 0
        var pieces = music([talk, song, end], levels).decisions
        let lift = LoudnessPlanner.level(of: song, levels["song"]!, after: 0) + 20
        expect(lift > 10 && abs(pieces[2].volumeAfter - pieces[1].volumeAfter - lift) <= 0.5, "a piece without the Loudness the rest has gets that much more volume: \(pieces[1].volumeAfter), \(pieces[2].volumeAfter), lift \(lift)")
        end.loudness = true; end.loudnessAmount = 40; end.loudnessUniformity = 100
        pieces = music([talk, song, end], levels).decisions
        expect(pieces[1].volumeAfter == pieces[2].volumeAfter, "two pieces with the same Loudness share a volume: \(pieces[1].volumeAfter), \(pieces[2].volumeAfter)")
    }

    /// The pairs of levels the screen takes: only those a balance can reach.
    static func typedLevels() {
        for (speech, limit) in [(-5.5, -4.0), (-4, -4), (-6, -4), (-8, -6), (-12, -4), (-10, -6), (-7.5, -6), (-9, -1), (-8, 0), (-32, -24), (-12.1, -4.1), (-9.3, -1.3)] {
            expect(BalanceLevels(speech: speech, limit: limit).problem == nil, "speech \(speech) under a limiter of \(limit) is taken: \(BalanceLevels(speech: speech, limit: limit).problem ?? "")")
        }
        for (speech, limit) in [(-12.0, -1.0), (-20, -4), (-40, 0), (-12.5, -4), (-9.2, -1)] {
            expect(BalanceLevels(speech: speech, limit: limit).problem?.contains("8 dB") == true, "speech \(speech) under a limiter of \(limit) is refused: \(BalanceLevels(speech: speech, limit: limit).problem ?? "taken")")
        }
        expect(BalanceLevels(speech: -3, limit: -4).problem?.contains("above the limiter") == true && BalanceLevels(speech: -50, limit: -4).problem?.contains("-40") == true, "the other refusals say what they did")
    }

    /// A recording that hit full level is named, on one channel as on two.
    static func distortion() {
        for (peak, isFull) in [(0.0, true), (-1.0, false)] {
            let file = measured(-10, floor: -40, peak: peak)
            for levels in [file, file.playedFromOneChannel] {
                let take = clip("take", "take.mov")
                let modern = report(voices([take], ["take": levels]), scope: .voices)
                expect(modern.contains("1 clip hit full level in the recording itself") == isFull, "\(levels.oneChannel ? "one channel" : "two channels") with a peak of \(peak) in the file")
                // The report of the method before 3.0.
                let older = report(MixPlanner.decideAll([take], levels: ["take": levels], frameSeconds: frame, targets: targets), scope: .voices)
                expect(older.contains("hit full level in the recording itself") == isFull, "the older report, \(levels.oneChannel ? "one channel" : "two channels") with a peak of \(peak)")
            }
        }
    }

    /// The music report names what it left alone and why, and speaks of the speech only when the music was set by it.
    static func musicLeftAlone() {
        let talk = clip("talk", "talk.mov", frames: 3000), song = clip("song", "song.mp3", frames: 3000, sound: true)
        let both = ["talk": measured(-22, floor: -55, peak: -8), "song": measured(-12, floor: -18, peak: -1)]
        let usual = music([talk, song], both)
        let ordinary = report(usual.decisions, usual.targets, scope: .music)
        expect(ordinary.contains("Music: 1 clip, 1 changed, set about 24 dB under the speech as it plays now.") && !ordinary.contains("LEFT ALONE"), "an ordinary run reads as it did: \(ordinary)")

        var keyed = song, quick = song, hushed = song
        keyed.keyframed = true
        quick.retimed = true
        hushed.volume = -96
        let cases: [(MixClip, [String: ClipLevels], [String], String)] = [(keyed, both, [], "has volume keyframes"), (quick, both, [], "has a speed change"), (hushed, both, [], "turned down to -96 dB, which counts as muted"),
                                                                       (song, ["talk": both["talk"]!], ["song"], "media not found"), (song, ["talk": both["talk"]!], [], "no sound could be read")]
        for (one, levels, offline, why) in cases {
            let plan = music([talk, one], levels), text = report(plan.decisions, plan.targets, scope: .music, offline: offline)
            expect(text.contains("MUSIC LEFT ALONE (1)") && text.contains("00:00:00:00  song: \(why)"), "a song left alone is named, \(why): \(text)")
            expect(!text.contains("under the speech"), "and no level is claimed for it")
        }

        // Speech so quiet that the music cannot be set far enough under it: said on the song, and no distance claimed that is not kept.
        var faint = talk
        faint.volume = -25
        let floored = music([faint, song], both), low = report(floored.decisions, floored.targets, scope: .music)
        expect(floored.decisions[1].volumeAfter == MixPlanner.lowestMusic && floored.targets.music < -61, "the song is as low as music is set: \(floored.decisions[1].volumeAfter), for \(floored.targets.music)")
        expect(low.contains("as low as music is set and still \(Int((MixPlanner.lowestMusic - 12 - floored.targets.music).rounded())) dB louder than aimed for") && low.contains("or at -49 dB, the lowest it is set"), "and the report says so: \(low)")
        expect(!ordinary.contains("as low as") && !ordinary.contains("the lowest it is set"), "which an ordinary run does not")

        // A track in pieces: the one with keyframes is named, and so is a short one when no piece of its track was set.
        // A sound effect, a voice-over and the sound of a picture are not music, and are not named.
        var end = clip("ending", "song.mp3", at: 3000, frames: 600, sound: true), beep = clip("beep", "beep.wav", frames: 20, sound: true), voice = clip("voice", "voice.wav", frames: 600, sound: true)
        var levels = both
        for name in ["ending", "beep", "voice", "shot"] { levels[name] = both["song"] }
        end.keyframed = true; beep.keyframed = true; voice.keyframed = true; voice.narration = true
        var shot = clip("shot", "shot.mov", at: 3000)
        shot.keyframed = true
        var plan = music([talk, song, end, beep, voice, shot], levels)
        var text = report(plan.decisions, plan.targets, scope: .music)
        expect(text.contains("Music: 1 clip, 1 changed, set about 24 dB under") && text.contains("MUSIC LEFT ALONE (1)") && text.contains("ending: has volume keyframes"), "the piece with keyframes is named beside the one that was set: \(text)")
        end.keyframed = false; end.frames = 90
        plan = music([talk, keyed, end], levels)
        text = report(plan.decisions, plan.targets, scope: .music)
        expect(text.contains("MUSIC LEFT ALONE (2)") && text.contains("ending: a short piece of a track"), "a short piece of a track that was left alone is named too: \(text)")

        // No speech to go by, and a level set by hand (`musicLevel`): neither is a distance to the speech.
        let alone = music([song], both)
        text = report(alone.decisions, alone.targets, scope: .music)
        expect(alone.decisions[0].change != 0 && text.contains("set to a fixed level (no speech was found to set it under)") && !text.contains("under the speech"), "without speech none is mentioned: \(text)")
        var fixed = targets
        fixed.music = -37
        text = report(MixPlanner.limit(MixPlanner.decideAll([talk, song], levels: both, frameSeconds: frame, targets: fixed), to: .music), fixed, scope: .music)
        expect(text.contains("Music: 1 clip, 1 changed, set to a fixed level.") && !text.contains("under the speech"), "nor with a level set by hand: \(text)")
    }

    /// A sound file that could be talking and cannot be listened to is left alone by both commands, and named.
    @MainActor static func unheard() async {
        // The program's own file stands in for the recordings. It is there, and is never read: no recognizer knows the language.
        guard let file = Bundle.main.executableURL, let mark = try? file.bookmarkData() else { expect(false, "no file to stand in for a recording"); return }
        func recording(_ name: String, _ path: String, at start: Int = 0, frames: Int) -> MixClip {
            var one = clip(name, path, at: start, frames: frames, sound: true)
            one.media?.bookmark = mark
            return one
        }
        // A voice-over in two pieces, the second with no pause that would give it away, one with Loudness on, and a song.
        var marked = recording("marked", "marked.wav", at: 2400, frames: 300)
        marked.loudness = true
        var timeline = MixTimeline(frame: RationalTime(1, 30))
        timeline.clips = [clip("talk", "talk.mov", frames: 3000), recording("part one", "vo.wav", frames: 1800), recording("part two", "vo.wav", at: 1800, frames: 300), marked, recording("song", "song.mp3", frames: 3000)]
        let before = timeline
        let levels = ["talk": measured(-22, floor: -55, peak: -8), "part one": measured(-20, floor: -60, peak: -6), "part two": measured(-20, floor: -32, peak: -6),
                      "marked": measured(-20, floor: -60, peak: -6), "song": measured(-14, floor: -20, peak: -1)]
        var balance = AudioBalance()
        balance.language = "zz-ZZ"
        do { try await balance.findNarration(in: &timeline, levels: levels, editor: 0) } catch { expect(false, "a file that cannot be listened to does not stop the run: \(error)") }

        let set = music(timeline.clips, levels), spoken = voices(timeline.clips, levels)
        expect(set.decisions[1].change == 0 && set.decisions[2].change == 0, "the music command leaves both pieces alone: \(set.decisions.map(\.change))")
        expect(set.decisions[4].kind == .music && set.decisions[4].change < 0, "music that could not be talking is still set: \(set.decisions[4].change)")
        expect(spoken[1].loudness == nil && spoken[1].change == 0 && spoken[2].loudness == nil && spoken[2].change == 0, "the voices command leaves them alone too: \(spoken.map(\.change))")
        expect(spoken[3].loudness != nil && spoken[0].loudness != nil, "a voice by the editor's own hand needs no listening")
        for text in [report(set.decisions, set.targets, scope: .music), report(spoken, scope: .voices)] {
            let lines = text.split(separator: "\n").filter { $0.contains("part one") || $0.contains("part two") }
            expect(lines.count == 2 && lines.allSatisfy { $0.contains("could not be listened to") && $0.contains("does not support zz-ZZ") }, "the report names them with the reason: \(lines)")
        }
        // The same with volume keyframes, the editor's own or ones an earlier version of the balance made.
        for byBalance in [false, true] {
            var keyed = timeline.clips[1]
            keyed.keyframed = true
            keyed.ridden = byBalance
            let set = music([timeline.clips[0], keyed], levels), spoken = voices([timeline.clips[0], keyed], levels)
            expect([set.decisions[1], spoken[1]].allSatisfy { $0.change == 0 && $0.loudness == nil && $0.rides.isEmpty }, "volume keyframes, \(byBalance ? "the balance's" : "the editor's"): left alone")
            for text in [report(set.decisions, set.targets, scope: .music), report(spoken, scope: .voices)] {
                let lines = text.split(separator: "\n").filter { $0.contains("part one") }
                expect(lines.count == 1 && lines[0].contains("could not be listened to"), "volume keyframes, \(byBalance ? "the balance's" : "the editor's"): named with the reason: \(lines)")
            }
        }
        // With nothing else to balance the voices report takes another road to its end, and names them there as well.
        let only = report(voices([timeline.clips[1]], levels), scope: .voices)
        expect(only.contains("part one: ") && only.contains("could not be listened to"), "also when it is all there is: \(only)")

        // A run that is stopped while it listens stops there, and is not told that the file could not be listened to.
        let stopped = Task { @MainActor () -> Bool in
            var copy = before
            var run = AudioBalance()
            run.language = "zz-ZZ"
            run.status = { _ in withUnsafeCurrentTask { $0?.cancel() } }
            do { try await run.findNarration(in: &copy, levels: levels, editor: 0) } catch { return error is CancellationError }
            return false
        }
        let didStop = await stopped.value
        expect(didStop, "a stopped run stops")
    }
}
