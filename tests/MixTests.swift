import Foundation

/// Checks for the audio balancer's parts that do not need Final Cut Pro.
/// Run: swiftc -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,FinalCut,MixTimeline,MixLevels,MixPlan,MixDriver}.swift tests/MixTests.swift -o /tmp/mix-tests && /tmp/mix-tests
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

        // Timecode to frames, including drop-frame.
        expect(MixDriver.frame(of: "00:27:13:36", rate: 60) == 98016, "60 fps timecode")
        expect(MixDriver.frame(of: "00:01:00;02", rate: 30) == 1800, "drop-frame minute")
        expect(MixDriver.frame(of: "00:10:00;00", rate: 30) == 17982, "drop-frame ten minutes")

        print(failures == 0 ? "All audio balance checks passed." : "\(failures) audio balance checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
