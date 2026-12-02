import Foundation

/// Checks for the audio balancer's parts that do not need Final Cut Pro.
/// Run: swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver,MixReport,MixUndo,Clipboard}.swift tests/MixTests.swift -o /tmp/mix-tests && /tmp/mix-tests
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
