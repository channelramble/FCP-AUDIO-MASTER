import Foundation

/// Checks for the audio balancer's parts that do not need Final Cut Pro.
/// Run: swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,MixReport,MixUndo,Speech,Clipboard}.swift tests/MixTests.swift -o /tmp/mix-tests && /tmp/mix-tests
@main struct MixTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message)") }
    }

    static func clip(volume: Double = 0, audioOnly: Bool = false, gain: Double? = nil) -> MixClip {
        var clip = MixClip(id: UUID().uuidString, name: "Clip", row: .main, start: 0, frames: 300)
        clip.volume = volume
        clip.audioOnly = audioOnly
        clip.gain = gain
        return clip
    }

    static func levels(peak: Double, trimmed: Double, loud: Double, floor: Double, count: Int = 100, voice: Double? = nil) -> ClipLevels {
        ClipLevels(peak: peak, trimmedPeak: trimmed, loud: loud, floor: floor, count: count, spread: 0, voice: voice)
    }

    static func main() {
        let targets = MixTargets(defaults: UserDefaults(suiteName: "fcp-audio-master-tests-\(UUID().uuidString)")!)

        // Quiet speech is raised to the target.
        var decision = MixPlanner.decide(clip(), levels: levels(peak: -14, trimmed: -16, loud: -23.8, floor: -50), seconds: 5, targets: targets)
        expect(decision.kind == .speech && decision.change == 8, "quiet speech: \(decision.kind) \(decision.change)")

        // Loud speech comes down until its peaks are at -3.
        decision = MixPlanner.decide(clip(), levels: levels(peak: -1, trimmed: -1, loud: -14, floor: -45), seconds: 5, targets: targets)
        expect(decision.change == -2, "loud speech: \(decision.change)")

        // The loudest sample never ends above -1, even when rounding would allow it.
        decision = MixPlanner.decide(clip(), levels: levels(peak: -0.2, trimmed: -4, loud: -15, floor: -45), seconds: 5, targets: targets)
        expect(-0.2 + Double(decision.change) <= -1, "ceiling: \(decision.change)")

        // A click at full level, a few samples long, does not hold a quiet clip down. Sound that lasts still does.
        var clicky = levels(peak: 0, trimmed: -8.6, loud: -23.1, floor: -70)
        clicky.sustainedPeak = -6.8
        decision = MixPlanner.decide(clip(), levels: clicky, seconds: 21, targets: targets)
        expect(decision.change == 5, "a brief click does not hold the clip down: \(decision.change)")
        clicky.sustainedPeak = -2
        decision = MixPlanner.decide(clip(), levels: clicky, seconds: 21, targets: targets)
        expect(decision.change == 1, "sound that lasts stays under the ceiling: \(decision.change)")

        // A change under 1.5 dB is left alone.
        decision = MixPlanner.decide(clip(), levels: levels(peak: -6, trimmed: -8, loud: -16.5, floor: -45), seconds: 5, targets: targets)
        expect(decision.change == 0, "small change: \(decision.change)")

        // Very quiet speech stops at +12 and reports how far short it is.
        decision = MixPlanner.decide(clip(), levels: levels(peak: -24, trimmed: -26, loud: -34, floor: -55), seconds: 5, targets: targets)
        expect(decision.change == 12 && abs(decision.shortfall - 6.5) < 0.01, "limit: \(decision.change) short \(decision.shortfall)")
        // A quiet clip one step under the limit takes that step, so it can go on to get gain.
        let nearLimit = MixPlanner.decide(clip(volume: 11), levels: levels(peak: -24, trimmed: -26, loud: -31.5, floor: -55), seconds: 5, targets: targets)
        expect(nearLimit.change == 1 && abs(nearLimit.shortfall - 4) < 0.01, "one step under the limit: \(nearLimit.change) short \(nearLimit.shortfall)")
        // Gain goes only where real words were heard, and stops before noise or peaks get too high.
        expect(MixPlanner.gain(for: decision, words: 6, confidence: 0.7, seconds: 5, targets: targets) == 6, "gain with words")
        expect(MixPlanner.gain(for: decision, words: 0, confidence: 0, seconds: 5, targets: targets) == 0, "no gain without words")
        expect(MixPlanner.gain(for: decision, words: 2, confidence: 0.4, seconds: 5, targets: targets) == 0, "no gain for a doubtful word or two")
        expect(MixPlanner.gain(for: decision, words: 6, confidence: 0.7, seconds: 1, targets: targets) == 0, "no gain for a clip under 1.5 s")
        var noisy = MixPlanner.decide(clip(), levels: levels(peak: -24, trimmed: -26, loud: -34, floor: -45), seconds: 5, targets: targets)
        expect(MixPlanner.gain(for: noisy, words: 6, confidence: 0.7, seconds: 5, targets: targets) == 1, "noise limits gain: \(MixPlanner.gain(for: noisy, words: 6, confidence: 0.7, seconds: 5, targets: targets))")
        noisy.clip.voiceIsolation = true
        expect(MixPlanner.gain(for: noisy, words: 6, confidence: 0.7, seconds: 5, targets: targets) == 6, "Voice Isolation lifts the noise limit")

        // A stray quiet word under 1.5 s is not raised.
        decision = MixPlanner.decide(clip(), levels: levels(peak: -20, trimmed: -22, loud: -32, floor: -50), seconds: 0.9, targets: targets)
        expect(decision.change == 0 && !decision.note.isEmpty, "short quiet clip: \(decision.change)")

        // Steady noise is not speech: never raised, lowered only when loud.
        decision = MixPlanner.decide(clip(), levels: levels(peak: -30, trimmed: -32, loud: -40, floor: -44), seconds: 5, targets: targets)
        expect(decision.kind == .ambience && decision.change == 0, "quiet ambience: \(decision.kind) \(decision.change)")
        decision = MixPlanner.decide(clip(), levels: levels(peak: -6, trimmed: -8, loud: -14, floor: -18), seconds: 5, targets: targets)
        expect(decision.kind == .ambience && decision.change == -7, "loud ambience: \(decision.change)")

        // Music goes to its own level. A short sound file is an effect and is left alone.
        decision = MixPlanner.decide(clip(volume: -10, audioOnly: true), levels: levels(peak: -1, trimmed: -2, loud: -10, floor: -14), seconds: 90, targets: targets)
        expect(decision.kind == .music && decision.change == -19, "music: \(decision.kind) \(decision.change)")
        // A track busy in the voice range goes up to 3 dB lower. A dull one goes a little higher.
        decision = MixPlanner.decide(clip(volume: -10, audioOnly: true), levels: levels(peak: -1, trimmed: -2, loud: -10, floor: -14, voice: -11), seconds: 90, targets: targets)
        expect(decision.change == -22, "busy music: \(decision.change)")
        decision = MixPlanner.decide(clip(volume: -10, audioOnly: true), levels: levels(peak: -1, trimmed: -2, loud: -10, floor: -14, voice: -18.5), seconds: 90, targets: targets)
        expect(decision.change == -18, "dull music: \(decision.change)")
        decision = MixPlanner.decide(clip(audioOnly: true), levels: levels(peak: -1, trimmed: -2, loud: -10, floor: -14), seconds: 0.4, targets: targets)
        expect(decision.kind == .effect && decision.change == 0, "sound effect: \(decision.kind)")

        // A short piece cut from a sound file that plays as music elsewhere is music too. A short sound of its own stays an effect.
        var song = clip(volume: -10, audioOnly: true), piece = clip(volume: -10, audioOnly: true), beep = clip(audioOnly: true)
        song.media = MediaReference(relativePath: "Original Media/song.mp3", fileSize: 1000)
        piece.media = song.media
        beep.media = MediaReference(relativePath: "Original Media/beep.mp3", fileSize: 20)
        piece.frames = 60
        beep.frames = 12
        let musicLevels = levels(peak: -1, trimmed: -2, loud: -10, floor: -14)
        let all = MixPlanner.decideAll([song, piece, beep], levels: [song.id: musicLevels, piece.id: musicLevels, beep.id: musicLevels], frameSeconds: 1.0 / 30, targets: targets)
        expect(all[0].kind == .music && all[1].kind == .music && all[1].change == all[0].change, "a short piece of a music track is music: \(all[1].kind) \(all[1].change)")
        expect(all[2].kind == .effect && all[2].change == 0, "a short sound of its own is an effect: \(all[2].kind)")

        // One track cut in pieces gets one volume: a quiet ending is not raised while the body is lowered.
        var body = clip(volume: -10, audioOnly: true), ending = clip(volume: -10, audioOnly: true)
        body.media = MediaReference(relativePath: "Original Media/track.mp3", fileSize: 5000)
        ending.media = body.media
        body.frames = 3000
        ending.frames = 300
        let track = MixPlanner.decideAll([ending, body], levels: [body.id: musicLevels, ending.id: levels(peak: -30, trimmed: -32, loud: -45, floor: -50)], frameSeconds: 1.0 / 30, targets: targets)
        expect(track[1].change == -19 && track[0].change == -19, "pieces of one track share its volume: body \(track[1].change), ending \(track[0].change)")
        expect(!track[0].note.isEmpty, "the matched piece says so")

        // A sound file that is someone talking is balanced as speech, not pushed down to the music level.
        var voiceOver = clip(audioOnly: true)
        let talking = levels(peak: -10, trimmed: -12, loud: -22, floor: -55)
        expect(MixPlanner.mightBeNarration(voiceOver, levels: talking, seconds: 12), "a sound file with pauses is checked for narration")
        expect(!MixPlanner.mightBeNarration(voiceOver, levels: musicLevels, seconds: 60), "steady music is not checked")
        var tagged = voiceOver
        tagged.role = "music"
        expect(!MixPlanner.mightBeNarration(tagged, levels: talking, seconds: 12), "a clip with the Music role is never checked")
        expect(MixPlanner.isNarration(words: 30, confidence: 0.8, seconds: 12), "steady confident words are narration")
        expect(!MixPlanner.isNarration(words: 5, confidence: 0.8, seconds: 12), "a few words in a song are not narration")
        expect(!MixPlanner.isNarration(words: 30, confidence: 0.4, seconds: 12), "doubtful words are not narration")
        decision = MixPlanner.decide(voiceOver, levels: talking, seconds: 12, targets: targets)
        expect(decision.kind == .music && decision.change < -10, "unchecked, a sound file is music: \(decision.kind) \(decision.change)")
        voiceOver.narration = true
        decision = MixPlanner.decide(voiceOver, levels: talking, seconds: 12, targets: targets)
        expect(decision.kind == .speech && decision.change == 7, "narration is raised to the speech level: \(decision.kind) \(decision.change)")

        // A piece of a voice-over with no talking in it, a breath or room tone, is never raised.
        var breath = clip(audioOnly: true)
        breath.narration = true
        decision = MixPlanner.decide(breath, levels: levels(peak: -40, trimmed: -44, loud: -52, floor: -56), seconds: 3, targets: targets)
        expect(decision.kind == .speech && decision.change == 0 && decision.shortfall == 0, "a silent piece of narration is not raised: \(decision.change) short \(decision.shortfall)")

        // Pieces of one track are matched on volume and Gain effect together.
        var withGain = clip(volume: -10, audioOnly: true, gain: 6), plain = clip(volume: -10, audioOnly: true)
        withGain.media = MediaReference(relativePath: "Original Media/gained.mp3", fileSize: 7000)
        plain.media = withGain.media
        withGain.frames = 3000
        plain.frames = 300
        let gained = MixPlanner.decideAll([withGain, plain], levels: [withGain.id: musicLevels, plain.id: musicLevels], frameSeconds: 1.0 / 30, targets: targets)
        expect(gained[0].levelAfter == gained[1].levelAfter, "a piece without the Gain effect ends at the same level: \(String(describing: gained[0].levelAfter)) \(String(describing: gained[1].levelAfter))")

        // Muted, keyframed and speed-changed clips are not touched.
        decision = MixPlanner.decide(clip(volume: -96), levels: levels(peak: -6, trimmed: -8, loud: -20, floor: -45), seconds: 5, targets: targets)
        expect(decision.kind == .muted && decision.change == 0, "muted")
        var keyed = clip()
        keyed.keyframed = true
        decision = MixPlanner.decide(keyed, levels: levels(peak: -14, trimmed: -16, loud: -24, floor: -50), seconds: 5, targets: targets)
        expect(decision.change == 0 && !decision.note.isEmpty, "keyframed")

        // A clip that already has a Gain effect can take more, up to +12 dB in all.
        decision = MixPlanner.decide(clip(volume: 12, gain: 4), levels: levels(peak: -34, trimmed: -36, loud: -42, floor: -70), seconds: 5, targets: targets)
        expect(MixPlanner.gain(for: decision, words: 6, confidence: 0.7, seconds: 5, targets: targets) == 8, "gain on top of existing: \(MixPlanner.gain(for: decision, words: 6, confidence: 0.7, seconds: 5, targets: targets))")

        // An existing Gain effect counts toward the level.
        decision = MixPlanner.decide(clip(volume: 12, gain: 6), levels: levels(peak: -24, trimmed: -26, loud: -33.5, floor: -55), seconds: 5, targets: targets)
        expect(decision.change == 0 && decision.shortfall == 0, "existing gain: \(decision.change) \(decision.shortfall)")

        // Measuring: a steady tone at half scale reads about -9 dB, with no spread.
        let tone = (0..<32_000).map { Float(0.5 * sin(Double($0) * 2 * .pi * 1000 / 16_000)) }
        if let measured = LevelMeter.measure(tone) {
            expect(abs(measured.peak - -6.02) < 0.1, "tone peak \(measured.peak)")
            expect(abs(measured.loud - -9.03) < 0.3, "tone level \(measured.loud)")
            expect(!measured.soundsLikeSpeech, "a steady tone is not speech")
            expect(abs((measured.voice ?? 0) - -9.03) < 0.5, "a 1 kHz tone is all in the voice range: \(measured.voice ?? 0)")
        } else { expect(false, "tone not measured") }
        // A low hum is not in the voice range.
        let hum = (0..<32_000).map { Float(0.5 * sin(Double($0) * 2 * .pi * 80 / 16_000)) }
        expect((LevelMeter.measure(hum)?.voice ?? 0) < -30, "an 80 Hz hum is outside the voice range: \(LevelMeter.measure(hum)?.voice ?? 0)")
        // Bursts with silence between them rise and fall like speech.
        let bursts = (0..<48_000).map { index -> Float in (index / 4000) % 2 == 0 ? Float(0.3 * sin(Double(index) * 2 * .pi * 500 / 16_000)) : 0.0005 }
        expect(LevelMeter.measure(bursts)?.soundsLikeSpeech == true, "bursts read as speech")

        // The sustained peak sets aside a hundredth of a second of crests, and no more.
        var quietWithClicks = (0..<96_000).map { Float(0.1 * sin(Double($0) * 2 * .pi * 440 / 48_000)) }
        for start in stride(from: 1000, to: 91_000, by: 9000) { for offset in 0..<16 { quietWithClicks[start + offset] = 1 } }
        if let measured = LevelMeter.measure([quietWithClicks], rate: 48_000) {
            expect(abs(measured.peak) < 0.01, "the clicks are the peak: \(measured.peak)")
            expect(abs((measured.sustainedPeak ?? 0) - -20) < 0.3, "ten clicks of a third of a millisecond are set aside: \(measured.sustainedPeak ?? 0)")
        } else { expect(false, "clicks not measured") }
        var loudForLonger = quietWithClicks
        for index in 40_000..<41_000 { loudForLonger[index] = 0.8 }
        expect(abs((LevelMeter.measure([loudForLonger], rate: 48_000)?.sustainedPeak ?? 0) - -1.94) < 0.3, "a fiftieth of a second at a high level is not set aside: \(LevelMeter.measure([loudForLonger], rate: 48_000)?.sustainedPeak ?? 0)")
        expect((LevelMeter.measure(tone)?.sustainedPeak ?? -99) <= -6.0, "a steady tone's sustained peak is its peak")

        // Stereo: two matching channels read with their true peak, and 3 dB louder than one channel alone.
        if let measured = LevelMeter.measure([tone, tone]) {
            expect(abs(measured.peak - -6.02) < 0.1, "matching channels keep their true peak: \(measured.peak)")
            expect(abs(measured.loud - -6.02) < 0.3, "matching channels add as power: \(measured.loud)")
            expect(measured.side == nil && !measured.outOfPhase, "matching channels are ordinary stereo")
        } else { expect(false, "stereo tone not measured") }
        let silence = [Float](repeating: 0, count: tone.count)
        if let measured = LevelMeter.measure([tone, silence]) {
            expect(measured.side == .left, "sound in the left channel only is reported: \(String(describing: measured.side))")
            expect(abs(measured.peak - -6.02) < 0.1 && abs(measured.loud - -9.03) < 0.3, "one-sided sound keeps its level: \(measured.peak) \(measured.loud)")
        } else { expect(false, "one-sided tone not measured") }
        expect(LevelMeter.measure([silence, tone])?.side == .right, "sound in the right channel only is reported")
        // Channels that cancel still have their level, and are reported.
        if let measured = LevelMeter.measure([tone, tone.map { -$0 }]) {
            expect(measured.outOfPhase, "out-of-phase channels are reported")
            expect(abs(measured.loud - -6.02) < 0.3, "out-of-phase channels are not silence: \(measured.loud)")
        } else { expect(false, "out-of-phase tone not measured") }
        expect(LevelMeter.measure([silence, silence])?.side == nil, "silence is not one-sided")

        // Speech recognition hears one channel. Joining out-of-phase channels must not cancel the voice.
        func interleaved(_ left: [Int16], _ right: [Int16]) -> Data {
            var both = [Int16]()
            for index in left.indices { both += [left[index], right[index]] }
            return both.withUnsafeBytes { Data($0) }
        }
        func values(_ data: Data) -> [Int16] { data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } }
        let wave: [Int16] = [1000, -2000, 3000, -4000, 500]
        expect(values(Transcriber.joined(interleaved(wave, wave))) == wave, "matching channels join to the same sound")
        expect(values(Transcriber.joined(interleaved(wave, wave.map { -$0 }))) == wave, "out-of-phase channels join without cancelling")
        expect(values(Transcriber.joined(interleaved(wave, [0, 0, 0, 0, 0]))) == wave.map { $0 / 2 }, "one-sided sound survives joining")
        expect(Transcriber.joined(Data()).isEmpty, "joining nothing gives nothing")

        // Frames to timecode, as Final Cut shows it, including hours, a project that starts at one hour, and drop-frame.
        expect(MixReport.timecode(frame: 98016, rate: 60) == "00:27:13:36", "60 fps timecode: \(MixReport.timecode(frame: 98016, rate: 60))")
        expect(MixReport.timecode(frame: 24 * 3725 + 5, rate: 24) == "01:02:05:05", "24 fps with hours: \(MixReport.timecode(frame: 24 * 3725 + 5, rate: 24))")
        expect(MixReport.timecode(frame: 48, rate: 24, origin: 24 * 3600) == "01:00:02:00", "project starting at one hour")
        expect(MixReport.timecode(frame: 1800, rate: 30, dropFrame: true) == "00:01:00;02", "drop-frame minute: \(MixReport.timecode(frame: 1800, rate: 30, dropFrame: true))")
        expect(MixReport.timecode(frame: 17982, rate: 30, dropFrame: true) == "00:10:00;00", "drop-frame ten minutes: \(MixReport.timecode(frame: 17982, rate: 30, dropFrame: true))")
        for frame in [0, 1, 1799, 1800, 1801, 17981, 17982, 107892, 215999, 987654] {
            for rate in [30, 60] {
                let text = MixReport.timecode(frame: frame, rate: rate, dropFrame: true)
                expect(MixDriver.frame(of: text, rate: rate) == frame, "drop-frame round trip at \(rate): \(frame) → \(text) → \(MixDriver.frame(of: text, rate: rate) ?? -1)")
            }
        }

        // The report lists stereo trouble.
        var lopsided = MixPlanner.decide(clip(), levels: levels(peak: -6, trimmed: -8, loud: -16, floor: -45), seconds: 5, targets: targets)
        lopsided.levels?.side = .left
        var timeline = MixTimeline(frame: RationalTime(100, 6000))
        timeline.clips = [lopsided.clip]
        let written = MixReport.text(project: "Test", timeline: timeline, decisions: [lopsided], gains: [:], offline: [], notes: [], targets: targets)
        expect(written.contains("sound on one side only") && written.contains("left only"), "report lists one-sided clips")
        expect(MixReport.table([lopsided]).contains("left only"), "table lists one-sided clips")
        expect(written.contains("1 clip has sound on one side only") && written.contains("Speech: 1 clip. "), "one clip is written in the singular")
        expect(MixReport.count(1, "clip") == "1 clip" && MixReport.count(0, "clip") == "0 clips" && MixReport.count(2, "clip") == "2 clips", "counting nouns")

        // Lining the view up with the timeline. Three pieces of one clip in view, and only the middle one to change:
        // against the whole timeline the true offset wins, where voting against the one target was a three-way tie.
        let whole: [(name: String, start: Int)] = [("Intro", 0), ("Talk", 300), ("Talk", 390), ("Talk", 510), ("Outro", 900)]
        let inView: [(name: String, start: Int)] = [("Talk", 108_300), ("Talk", 108_390), ("Talk", 108_510)]
        expect(MixDriver.offset(drawn: inView, clips: whole) == 108_000, "the whole timeline settles the offset: \(String(describing: MixDriver.offset(drawn: inView, clips: whole)))")
        expect(MixDriver.offset(drawn: inView, clips: [("Talk", 390)]) == nil, "one target among look-alikes is a tie, and a tie is refused")
        // Evenly spaced look-alikes with only some in view cannot be told apart: refuse, never guess.
        let even: [(name: String, start: Int)] = [("Loop", 0), ("Loop", 100), ("Loop", 200), ("Loop", 300)]
        expect(MixDriver.offset(drawn: [("Loop", 5100), ("Loop", 5200)], clips: even) == nil, "ambiguous spacing is refused")
        expect(MixDriver.offset(drawn: [("Solo", 86_400)], clips: [("Solo", 0)]) == 86_400, "a single clip is enough when it is all there is")
        expect(MixDriver.offset(drawn: [], clips: whole) == nil, "nothing in view gives no offset")

        // Telling a clip from its look-alike neighbours. Every clip of the name takes part, so a contested drawn clip goes to nobody.
        let timelineClips: [(id: String, name: String, start: Int, frames: Int)] = [("a", "Talk", 300, 89), ("b", "Talk", 389, 1), ("c", "Talk", 390, 120)]
        // The one-frame clip is not drawn. Its neighbour is, exactly on its own start, one frame from the missing clip.
        var found = MixDriver.pairing(timelineClips, drawn: [("Talk", 300, 389), ("Talk", 390, 510)])
        expect(found["a"] == 0 && found["c"] == 1 && found["b"] == nil, "an undrawn clip does not take its neighbour: \(found)")
        // A drawn clip one frame from two timeline clips could be either, so nobody gets it.
        found = MixDriver.pairing([("b", "Talk", 100, 50), ("c", "Talk", 102, 50)], drawn: [("Talk", 101, 300)])
        expect(found.isEmpty, "a drawn clip two clips could be goes to neither: \(found)")
        // Only the clip to change is listed, with its neighbour unknown: this is how the wrong clip used to be picked.
        found = MixDriver.pairing([("b", "Talk", 389, 1)], drawn: [("Talk", 300, 389), ("Talk", 390, 510)])
        expect(found["b"] != nil, "without the whole timeline, the neighbour would be taken")
        // A sound file drawn one frame late is still found, when nothing else could be it.
        found = MixDriver.pairing([("m", "Song", 100, 900)], drawn: [("Song", 101, 1001)])
        expect(found["m"] == 0, "a clip drawn one frame off is found: \(found)")
        // Two clips of one name at one start: neither is taken for the other.
        found = MixDriver.pairing([("x", "Dup", 0, 50), ("y", "Dup", 0, 80)], drawn: [("Dup", 0, 50), ("Dup", 0, 80)])
        expect(found["x"] == 0 && found["y"] == 1, "same start, different ends: \(found)")

        // Undo records: one per project, and the single record of earlier versions is still honoured.
        let records = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-audio-master-undo-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        let entry = MixUndoEntry(id: "A", name: "Clip", volume: -3.5, gain: nil, loudness: false)
        let earlier = MixUndoRecord(project: "First", date: Date(), entries: [entry, entry])
        try? JSONEncoder().encode(earlier).write(to: records.appendingPathComponent("last-audio-balance.json"))
        expect(MixUndoRecord.load(project: "First", in: records)?.entries.count == 2, "the single record of earlier versions loads")
        expect(MixUndoRecord.load(project: "Second", in: records) == nil, "another project has no record")
        MixUndoRecord(project: "Second", date: Date(), entries: [entry]).save(in: records)
        expect(MixUndoRecord.load(project: "First", in: records)?.entries.count == 2, "balancing a second project keeps the first project's record")
        expect(MixUndoRecord.load(project: "Second", in: records)?.entries.count == 1, "the second project has its own record")
        expect(MixUndoRecord.projects(in: records) == ["First", "Second"], "both projects can be undone: \(MixUndoRecord.projects(in: records))")
        MixUndoRecord(project: "First", date: Date(), entries: [entry, entry, entry]).save(in: records)
        expect(MixUndoRecord.load(project: "First", in: records)?.entries.count == 3, "a newer record replaces the old one")
        expect(!FileManager.default.fileExists(atPath: records.appendingPathComponent("last-audio-balance.json").path), "the old single record is removed once replaced")
        MixUndoRecord(project: "Event/Cut: 2", date: Date(), entries: [entry]).save(in: records)
        expect(MixUndoRecord.load(project: "Event/Cut: 2", in: records) != nil, "a project name with a slash or colon is stored")
        MixUndoRecord(project: "Event-Cut- 2", date: Date(), entries: [entry, entry]).save(in: records)
        expect(MixUndoRecord.load(project: "Event/Cut: 2", in: records)?.entries.count == 1, "names that differ only in punctuation keep separate records")
        let long = String(repeating: "A very long project name ", count: 12)
        expect(MixUndoRecord(project: long, date: Date(), entries: [entry]).save(in: records), "a very long project name is saved")
        expect(MixUndoRecord.load(project: long, in: records) != nil && MixUndoRecord.load(project: long + "2", in: records) == nil, "long names are told apart")
        // A record written by version 2.3.0 under its plainer file name still loads, and goes once replaced.
        try? JSONEncoder().encode(MixUndoRecord(project: "Older", date: Date(), entries: [entry])).write(to: records.appendingPathComponent("undo Older.json"))
        expect(MixUndoRecord.load(project: "Older", in: records)?.entries.count == 1, "a 2.3.0 record loads")
        MixUndoRecord.remove(project: "Older", in: records)
        expect(MixUndoRecord.load(project: "Older", in: records) == nil, "a 2.3.0 record is removed by Undo")
        expect(!MixUndoRecord(project: "Nowhere", date: Date(), entries: [entry]).save(in: records.appendingPathComponent("missing/folder")), "a record that cannot be written says so")
        MixUndoRecord.remove(project: "First", in: records)
        expect(MixUndoRecord.load(project: "First", in: records) == nil && MixUndoRecord.load(project: "Second", in: records) != nil, "undoing one project leaves the other's record")
        MixUndoRecord(project: "Empty", date: Date(), entries: []).save(in: records)
        expect(MixUndoRecord.load(project: "Empty", in: records) == nil, "a record with nothing in it is not written")
        try? FileManager.default.removeItem(at: records)

        // Timecode to frames, including drop-frame.
        expect(MixDriver.frame(of: "00:27:13:36", rate: 60) == 98016, "60 fps timecode")
        expect(MixDriver.frame(of: "00:01:00;02", rate: 30) == 1800, "drop-frame minute")
        expect(MixDriver.frame(of: "00:10:00;00", rate: 30) == 17982, "drop-frame ten minutes")

        print(failures == 0 ? "All audio balance checks passed." : "\(failures) audio balance checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
