import AppKit

/// Checks for the audio balancer's parts that do not need Final Cut Pro.
/// The command that builds and runs them is in AGENTS.md, under "Checks".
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

    static func evened(_ decision: MixDecision, _ stretches: [Stretch], _ levels: [ClipLevels?], _ targets: MixTargets) -> MixDecision? {
        MixPlanner.ride(decision, stretches: stretches, levels: levels, targets: targets)
    }

    /// Exercise the real controls and button responses offscreen, with the same in-memory defaults as the font checks.
    @MainActor static func captionReviewChoices() {
        let style = CaptionStyle(font: "NoSuchFont-Nowhere", size: 125)
        style.save()
        let options: [CaptionReviewer] = [.off, .chatGPT, .claude]
        let (alert, initial) = CaptionStyleDialog.screen(CaptionStyle.saved)
        alert.layout()
        expect(initial.reviewer.itemTitles == options.map(\.title), "review offers Off, ChatGPT and Claude in order")
        expect(initial.reviewer.window === alert.window && initial.reviewer.isEnabled && !initial.reviewer.isHiddenOrHasHiddenAncestor && !initial.reviewer.bounds.isEmpty, "the review menu is visible and enabled even with an unavailable font")
        expect(initial.selectedReviewer == .off && CaptionReviewer.saved == .off, "review starts off")
        expect(initial.privacy.stringValue.contains("on this Mac"), "the local choice explains that the clip stays local")
        for percent in CaptionStyle.sizes {
            initial.preview.size = percent
            let layout = CaptionLayout(font: initial.preview.font, size: percent, share: 1)
            expect(initial.preview.rendered == layout.wrapped(initial.preview.sample), "the preview uses the actual caption's line breaks at \(percent)%")
        }
        for (reviewer, name) in [(CaptionReviewer.chatGPT, "ChatGPT"), (.claude, "Claude")] {
            initial.reviewer.selectItem(withTitle: reviewer.title)
            _ = initial.reviewer.sendAction(initial.reviewer.action, to: initial.reviewer.target)
            expect(initial.privacy.stringValue.contains(name) && initial.privacy.stringValue.contains("quota"), "the selected provider, before saving")
            expect(initial.privacy.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: 380, height: 500)).height <= 43, "the privacy text fits")
        }
        initial.reviewer.selectItem(at: 1)
        expect(initial.selectedReviewer == .chatGPT && CaptionReviewer.saved == .off, "selecting a provider alone does not opt in")
        expect(CaptionStyleDialog.result(.alertSecondButtonReturn, choice: initial) == nil && CaptionReviewer.saved == .off, "Cancel leaves review off")

        for provider in [CaptionReviewer.chatGPT, .off, .claude] {
            let (_, choice) = CaptionStyleDialog.screen(CaptionStyle.saved)
            choice.reviewer.selectItem(withTitle: provider.title)
            let saved = CaptionStyleDialog.result(.alertFirstButtonReturn, choice: choice)
            saved?.save()
            expect(saved == style && CaptionReviewer.saved == provider, "Save changes the reviewer to \(provider.title) without replacing an unavailable font")
            let (_, reopened) = CaptionStyleDialog.screen(CaptionStyle.saved)
            expect(reopened.selectedReviewer == provider && reopened.missing == style.font && reopened.percent == style.size, "the reviewer, unavailable font and size reopen together")
            reopened.reviewer.selectItem(at: provider == .off ? 1 : 0)
            reopened.family.selectItem(withTitle: "Helvetica")
            reopened.familyChanged(nil)
            expect(CaptionStyleDialog.result(.alertSecondButtonReturn, choice: reopened) == nil && CaptionReviewer.saved == provider && CaptionStyle.saved == style, "Cancel keeps the previous reviewer and style")
        }
        let (_, reset) = CaptionStyleDialog.screen(CaptionStyle.saved)
        let standard = CaptionStyleDialog.result(.alertThirdButtonReturn, choice: reset)
        standard?.save()
        let (_, reopened) = CaptionStyleDialog.screen(CaptionStyle.saved)
        expect(standard == CaptionStyle() && CaptionReviewer.saved == .off && reopened.selectedReviewer == .off && reopened.percent == 100, "Use Default resets review and caption style together")
    }

    @MainActor static func captionSpellingChoices() {
        typealias Editor = CaptionStyleDialog.SpellingEditor
        let defaults = UserDefaults.standard, key = "captionSpellings"
        func stored() -> [String: String]? { defaults.dictionary(forKey: key) as? [String: String] }
        let (alert, initial) = CaptionStyleDialog.screen(CaptionStyle())
        alert.layout()
        expect(initial.spellings.window === alert.window && initial.spellings.isEnabled && initial.spellings.action != nil && !initial.spellings.bounds.isEmpty, "the spelling editor is available from Customize Captions")
        let fresh = Editor(initial.spellingList ?? [:])
        fresh.alert.layout()
        expect(!fresh.alert.window.isVisible && fresh.rows.count == 1 && !fresh.alert.buttons[0].isEnabled && !fresh.message.stringValue.isEmpty, "start with one empty row and instructions")
        let first = fresh.rows[0]
        expect(first.heard.window === fresh.alert.window && first.replacement.window === first.heard.window && !first.heard.frame.intersects(first.replacement.frame), "separate fields for what was heard and what to show")
        first.replacement.stringValue = "Final Cut Pro"
        for bad in ["", " ", "two words", "one.", "'one", "-one", "one-", "one--word", "1/2", "!!!"] {
            first.heard.stringValue = bad
            fresh.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: first.heard))
            expect(!fresh.alert.buttons[0].isEnabled && !fresh.add.isEnabled && !fresh.message.stringValue.isEmpty, "reject an unusable source word: \(bad)")
        }
        first.heard.stringValue = " FCP  "
        for bad in ["", "  ", "…", "two\nlines", "two\tcolumns"] {
            first.replacement.stringValue = bad
            expect(fresh.validate() == nil, "reject a missing or multiline replacement")
        }
        initial.stage(fresh, response: .alertFirstButtonReturn)
        expect(initial.spellingList == [:], "invalid edits cannot be staged")
        first.replacement.stringValue = "  Final Cut Pro "
        expect(fresh.validate() == ["fcp": "Final Cut Pro"] && fresh.alert.buttons[0].isEnabled && fresh.add.isEnabled, "trim both fields, normalize the heard word and allow a phrase")
        fresh.appendRow()
        let second = fresh.rows[1]
        second.heard.stringValue = "fcp"
        second.replacement.stringValue = "Other"
        expect(fresh.validate() == nil && fresh.message.stringValue.contains("already"), "reject duplicates even when the case differs")
        first.heard.stringValue = "CAN’T"
        second.heard.stringValue = "can't"
        expect(fresh.validate() == nil, "both apostrophes match the same spoken word")
        first.replacement.stringValue = "cannot"
        second.heard.stringValue = "Wi-Fi"
        second.replacement.stringValue = "Wi-Fi"
        let wanted = ["can't": "cannot", "wi-fi": "Wi-Fi"]
        expect(fresh.validate() == wanted, "apostrophes and hyphens inside words work")
        initial.stage(fresh, response: .alertSecondButtonReturn)
        expect(initial.spellingList == [:] && stored() == nil, "Cancel in Spellings discards edits")
        initial.stage(fresh, response: .alertFirstButtonReturn)
        expect(initial.spellingList == wanted && stored() == nil && initial.spellingSummary.stringValue.contains("2 custom spellings (unsaved)"), "Done stages both rows without writing them")
        let reopened = Editor(initial.spellingList ?? [:])
        reopened.removeRow(reopened.rows[0].remove)
        initial.stage(reopened, response: .alertSecondButtonReturn)
        expect(initial.spellingList == wanted && stored() == nil, "a cancelled second visit keeps the previous draft")
        expect(CaptionStyleDialog.result(.alertSecondButtonReturn, choice: initial) == nil && stored() == nil, "Cancel in Customize Captions discards staged changes")

        let original = ["eYePhOnE": "iPhone", "old phrase": "Legacy", "X": "X", "x": "Other"]
        defaults.set(original, forKey: key)
        let (_, choice) = CaptionStyleDialog.screen(CaptionStyle())
        let editor = Editor(choice.spellingList ?? [:])
        expect(editor.validate() == original, "keep existing Terminal entries as written even when they use older rules")
        editor.appendRow()
        editor.rows.last?.heard.stringValue = "eyephone"
        editor.rows.last?.replacement.stringValue = "iPhone"
        expect(editor.validate() == nil, "a new spelling cannot collide with an existing Terminal entry")
        editor.rows.last?.heard.stringValue = "earpods"
        editor.rows.last?.replacement.stringValue = "EarPods"
        choice.stage(editor, response: .alertFirstButtonReturn)
        _ = CaptionStyleDialog.result(.alertThirdButtonReturn, choice: choice)
        expect(stored() == original, "Use Default never clears or commits spellings")
        _ = CaptionStyleDialog.result(.alertFirstButtonReturn, choice: choice)
        expect(stored() == original.merging(["earpods": "EarPods"]) { _, new in new } && CaptionBuilder.spellings["earpods"] == "EarPods", "Save preserves Terminal entries and immediately updates the running caption builder")
        let (_, saved) = CaptionStyleDialog.screen(CaptionStyle())
        let editing = Editor(saved.spellingList ?? [:])
        while let row = editing.rows.last { editing.removeRow(row.remove) }
        saved.stage(editing, response: .alertFirstButtonReturn)
        expect(stored()?.count == 5 && saved.spellingList == [:] && saved.spellingSummary.stringValue.contains("remove all"), "removing all rows still requires Save")
        _ = CaptionStyleDialog.result(.alertFirstButtonReturn, choice: saved)
        expect(defaults.object(forKey: key) == nil && CaptionBuilder.spellings.isEmpty, "explicit removal of the last spelling clears the setting and the live dictionary")
        defaults.set(["unreadable": 42], forKey: key)
        let (_, malformed) = CaptionStyleDialog.screen(CaptionStyle())
        _ = CaptionStyleDialog.result(.alertFirstButtonReturn, choice: malformed)
        expect(!malformed.spellings.isEnabled && (defaults.dictionary(forKey: key) as? [String: Int]) == ["unreadable": 42], "saving style settings leaves an unreadable spelling list alone")
        defaults.removeObject(forKey: key)

        let many = Editor(Dictionary(uniqueKeysWithValues: (1...20).map { ("item\($0)", "Item \($0)") }))
        many.alert.layout()
        many.appendRow()
        expect(many.document.frame.height > many.scroll.contentSize.height && many.document.visibleRect.contains(many.rows.last!.heard.frame), "a long spelling list scrolls the new entry into view")
        let active = many.rows.last!
        active.replacement.stringValue = "MacBook"
        if let input = active.heard.currentEditor() as? NSTextView {
            input.string = "macboook"
            input.didChangeText()
            expect(many.alert.buttons[0].isEnabled && many.validate()?["macboook"] == "MacBook", "Done can accept what is still being typed without tabbing out first")
            many.removeRow(active.remove)
            expect(many.validate()?.count == 20, "deleting a row that was being edited removes that draft too")
        } else { expect(false, "a newly added row puts the cursor in Heard as") }
    }

    static func main() {
        let targets = MixTargets(defaults: UserDefaults(suiteName: "fcp-toolkit-tests-\(UUID().uuidString)")!)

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

        // Finding the stretches of sound in a clip: split at pauses of a third of a second or more.
        var series = [Float](repeating: -70, count: 400)
        for index in 20..<120 { series[index] = -35 }       // 1.0 s to 6.0 s, quiet speech
        for index in 128..<131 { series[index] = -20 }      // a click, too short to be a stretch
        for index in 140..<300 { series[index] = -20 }      // 7.0 s to 15.0 s, loud speech
        for index in 180..<184 { series[index] = -70 }      // a breath inside it, too short to be a pause
        let parts = RidePlanner.stretches(windows: series, loud: -20, floor: -70)
        expect(parts.count == 2 && abs(parts[0].start - 1) < 0.01 && abs(parts[0].end - 6) < 0.01 && abs(parts[1].start - 7) < 0.01 && abs(parts[1].end - 15) < 0.01, "stretches: \(parts)")

        // Stretches that want nearly the same volume share one, the lowest. Different ones get their own.
        let four = [Stretch(start: 1, end: 6), Stretch(start: 7, end: 15), Stretch(start: 16, end: 20), Stretch(start: 21, end: 30)]
        let grouped = RidePlanner.rides(four, volumes: [10, 0, 1, 8])
        expect(grouped == [Ride(start: 1, end: 6, volume: 10), Ride(start: 7, end: 20, volume: 0), Ride(start: 21, end: 30, volume: 8)], "rides: \(grouped)")
        // A word or two that would take more volume rides along with what came before. A loud one still comes down.
        let words = [Stretch(start: 0, end: 6), Stretch(start: 7, end: 8), Stretch(start: 9, end: 15), Stretch(start: 16, end: 17)]
        expect(RidePlanner.rides(words, volumes: [2, 9, 3, -6]) == [Ride(start: 0, end: 15, volume: 2), Ride(start: 16, end: 17, volume: -6)], "brief stretches: \(RidePlanner.rides(words, volumes: [2, 9, 3, -6]))")
        // A move of a decibel between two runs is not worth keyframes: they are joined.
        expect(RidePlanner.rides(four, volumes: [4, 5, 7, 8]) == [Ride(start: 1, end: 30, volume: 4)].map { _ in Ride(start: 1, end: 15, volume: 4) } + [Ride(start: 16, end: 30, volume: 7)], "small moves: \(RidePlanner.rides(four, volumes: [4, 5, 7, 8]))")
        expect(RidePlanner.rides(four, volumes: [4, 3, 3, 2]).count == 1, "a slow drift is one run: \(RidePlanner.rides(four, volumes: [4, 3, 3, 2]))")
        expect(RidePlanner.worthRiding(grouped) && !RidePlanner.worthRiding(RidePlanner.rides(four, volumes: [3, 4, 3, 5])), "only parts that differ are worth their own volumes")

        // The volume line holds through each run and moves in the middle of the pause between two runs.
        let line = RidePlanner.curve(grouped, origin: 100)
        expect(line.points.count == 4, "two changes, two points each: \(line.points.count)")
        expect(abs(line.level(at: 103) - 10) < 0.01 && abs(line.level(at: 110) - 0) < 0.01 && abs(line.level(at: 125) - 8) < 0.01, "level in each run")
        expect(line.points[0].time > 106 && line.points[1].time < 107, "the first change sits inside the first pause: \(line.points[0].time) \(line.points[1].time)")
        expect(RidePlanner.curve([Ride(start: 0, end: 5, volume: 3)], origin: 0) == VolumeCurve(level: 3), "one run is one flat volume")

        // The volume line is written the way Final Cut writes it, and read back the same.
        let before = "<ozml><parameter name=\"Volume\" id=\"1001\"><flags>1</flags><curve type=\"1\" default=\"1\" value=\"1\"/></parameter></ozml>"
        if let document = line.written(into: before), let read = VolumeCurve(document: document) {
            expect(read.points.count == 4 && abs(read.points[1].level - 0) < 0.001 && abs(read.points[0].time - line.points[0].time) < 0.001, "a volume line survives writing and reading")
            expect(document.contains("<numberOfKeypoints>4</numberOfKeypoints>") && document.contains("<max>4</max>"), "written as Final Cut expects")
            let flat = VolumeCurve(level: -2).written(into: document).flatMap { VolumeCurve(document: $0) }
            expect(flat?.isFlat == true && abs((flat?.level ?? 0) - -2) < 0.001, "a flat volume takes the keyframes off: \(String(describing: flat))")
        } else { expect(false, "volume line not written") }
        expect(VolumeCurve(document: "<ozml></ozml>") == nil, "a document without a volume has no line")

        // An uneven clip: each stretch is decided like a clip of its own, and the clip gets rides.
        let quietPart = levels(peak: -24, trimmed: -26, loud: -33.5, floor: -60), loudPart = levels(peak: -6, trimmed: -8, loud: -17.5, floor: -60)
        var uneven = MixPlanner.decide(clip(), levels: levels(peak: -6, trimmed: -8, loud: -18, floor: -60), seconds: 20, targets: targets)
        let two = [Stretch(start: 1, end: 6), Stretch(start: 7, end: 15)]
        if let evened = MixPlanner.ride(uneven, stretches: two, levels: [quietPart, loudPart], targets: targets) {
            expect(evened.rides == [Ride(start: 1, end: 6, volume: 12), Ride(start: 7, end: 15, volume: 2)], "the quiet part is raised, the loud part barely: \(evened.rides)")
            expect(evened.change == 0 && evened.levelAfter == nil && evened.stretchOffsets.count == 2 && evened.rideIsNew, "a ridden clip has no single volume change")
            // On a later run the clip carries those volumes. Nothing moves, and it is still reported as evened out.
            var again = evened
            again.clip.keyframed = true
            again.clip.ridden = true
            again.clip.curve = RidePlanner.curve(evened.rides, origin: 0)
            again.rides = []
            again.rideIsNew = false
            if let second = MixPlanner.ride(again, stretches: two, levels: [quietPart, loudPart], targets: targets) {
                expect(!second.rideIsNew && second.rides == evened.rides, "an evened clip is left as it is on a second run: \(second.rides)")
            } else { expect(false, "an evened clip was not recognised on a second run") }
            // A decibel of drift is left alone, so a second run does not write the line again.
            again.clip.curve = RidePlanner.curve([Ride(start: 1, end: 6, volume: 11), Ride(start: 7, end: 15, volume: 2)], origin: 0)
            expect(MixPlanner.ride(again, stretches: two, levels: [quietPart, loudPart], targets: targets)?.rideIsNew == false, "one decibel is not worth a new line")
            // If one part has since been made quieter by hand, only then is the line written again.
            again.clip.curve = RidePlanner.curve([Ride(start: 1, end: 6, volume: 12), Ride(start: 7, end: 15, volume: -6)], origin: 0)
            expect(MixPlanner.ride(again, stretches: two, levels: [quietPart, loudPart], targets: targets)?.rideIsNew == true, "an evened clip that has drifted is done again")
            let text = MixReport.text(project: "Test", timeline: MixTimeline(frame: RationalTime(100, 6000)), decisions: [evened], gains: [:], offline: [], notes: [], targets: targets)
            expect(text.contains("Evened out inside: 1 clip had quiet parts and loud parts") && text.contains("volume by part"), "the report says a clip was evened out")
        } else { expect(false, "an uneven clip was not evened out") }
        expect(MixPlanner.ride(uneven, stretches: two, levels: [loudPart, loudPart], targets: targets) == nil, "an even clip keeps one volume")
        // Room tone between two quiet sentences goes along with them: the volume does not dip and come back.
        let three = [Stretch(start: 1, end: 6), Stretch(start: 6.5, end: 7.5), Stretch(start: 8, end: 14), Stretch(start: 15, end: 22)]
        let room = levels(peak: -50, trimmed: -52, loud: -58, floor: -60)
        if let smooth = MixPlanner.ride(uneven, stretches: three, levels: [quietPart, room, quietPart, loudPart], targets: targets) {
            expect(smooth.rides == [Ride(start: 1, end: 14, volume: 12), Ride(start: 15, end: 22, volume: 2)], "room tone rides along: \(smooth.rides)")
        } else { expect(false, "room tone case not evened out") }
        // Loud noise between them does not: it keeps its own, lower volume.
        let bang = levels(peak: -8, trimmed: -10, loud: -18, floor: -22)
        if let guarded = MixPlanner.ride(uneven, stretches: three, levels: [quietPart, bang, quietPart, loudPart], targets: targets) {
            expect(guarded.rides.count == 4 && guarded.rides[1].volume <= 0, "loud noise is not carried up: \(guarded.rides)")
        } else { expect(false, "loud noise case not evened out") }
        // After a cut, a piece can begin with the last half second of a sentence. Over so few samples a consonant passes
        // for the peak, and the fragment must not be turned down for it: it goes along with what follows.
        var fragment = levels(peak: -8, trimmed: -9, loud: -27, floor: -60, count: 14)
        fragment.sustainedPeak = -14
        let afterCut = [Stretch(start: 0, end: 0.7), Stretch(start: 1.7, end: 8.2), Stretch(start: 9, end: 15)]
        if let piece = MixPlanner.ride(uneven, stretches: afterCut, levels: [fragment, quietPart, loudPart], targets: targets) {
            expect(piece.rides == [Ride(start: 1.7, end: 8.2, volume: 12), Ride(start: 9, end: 15, volume: 2)], "a fragment at the cut rides along: \(piece.rides)")
        } else { expect(false, "piece after a cut not evened out") }
        // A short shout is still turned down.
        let shout = levels(peak: -2, trimmed: -3, loud: -8, floor: -40, count: 14)
        if let guarded = MixPlanner.ride(uneven, stretches: afterCut, levels: [shout, quietPart, loudPart], targets: targets) {
            expect(guarded.rides.first.map { $0.end < 1 && $0.volume <= -4 } == true, "a short shout keeps its own low volume: \(guarded.rides)")
        } else { expect(false, "short shout case not evened out") }
        // A clip with someone else's keyframes is left alone.
        expect(MixPlanner.ride(uneven, stretches: two, levels: [levels(peak: -30, trimmed: -32, loud: -40, floor: -44), quietPart], targets: targets) == nil, "noise before one quiet sentence needs no volume of its own")
        uneven.clip.keyframed = true
        expect(MixPlanner.ride(uneven, stretches: two, levels: [quietPart, loudPart], targets: targets) == nil, "a clip with the editor's own keyframes is left alone")

        // Voices and music are balanced by separate commands. Each leaves the other's clips exactly as they are.
        let voiceClip = MixPlanner.decide(clip(), levels: levels(peak: -14, trimmed: -16, loud: -23.8, floor: -50), seconds: 5, targets: targets)
        let musicClip = MixPlanner.decide(clip(volume: -10, audioOnly: true), levels: levels(peak: -1, trimmed: -2, loud: -10, floor: -14), seconds: 90, targets: targets)
        let hiss = MixPlanner.decide(clip(), levels: levels(peak: -6, trimmed: -8, loud: -14, floor: -18), seconds: 5, targets: targets)
        let voicesOnly = MixPlanner.limit([voiceClip, musicClip, hiss], to: .voices)
        expect(voicesOnly[0].change == 8 && voicesOnly[1].change == 0 && voicesOnly[2].change == -7, "the audio command leaves music alone: \(voicesOnly.map(\.change))")
        let musicOnly = MixPlanner.limit([voiceClip, musicClip, hiss], to: .music)
        expect(musicOnly[0].change == 0 && musicOnly[1].change == -19 && musicOnly[2].change == 0, "the music command leaves voices alone: \(musicOnly.map(\.change))")
        expect(musicOnly[0].kind == .speech && voicesOnly[1].kind == .music, "clips left alone are still named for what they are")
        var evenedVoice = voiceClip
        evenedVoice.rides = [Ride(start: 0, end: 2, volume: 6), Ride(start: 3, end: 5, volume: 0)]
        evenedVoice.rideIsNew = true
        evenedVoice.loudnessOff = true
        let spared = MixPlanner.limit([evenedVoice], to: .music)[0]
        expect(spared.rides.isEmpty && !spared.rideIsNew && !spared.loudnessOff, "the music command plans nothing at all for a voice clip")
        var scoped = MixTimeline(frame: RationalTime(100, 6000))
        scoped.clips = [voiceClip.clip, musicClip.clip]
        let musicReport = MixReport.text(project: "Test", timeline: scoped, decisions: musicOnly, gains: [:], offline: [], notes: [], targets: targets, scope: .music)
        expect(musicReport.hasPrefix("MUSIC BALANCE: Test") && musicReport.contains("EVERY CHANGE (1)") && musicReport.contains("left exactly as they are") && !musicReport.contains("Speech:"), "the music report covers music only")
        let voiceReport = MixReport.text(project: "Test", timeline: scoped, decisions: voicesOnly, gains: [:], offline: [], notes: [], targets: targets, scope: .voices)
        expect(voiceReport.hasPrefix("AUDIO BALANCE: Test") && voiceReport.contains("Music: 1 clip, left exactly as it is") && voiceReport.contains("EVERY CHANGE (2)"), "the audio report says music was left alone")

        // Undo records: one per project, and the single record of earlier versions is still honoured.
        let records = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-toolkit-undo-\(UUID().uuidString)", isDirectory: true)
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

        // A stretch that needs more than +12 dB of volume: one Gain effect lifts the clip, and the line comes down elsewhere.
        let faintPart = levels(peak: -30, trimmed: -32, loud: -40, floor: -70)
        let fullPart = levels(peak: -6, trimmed: -8, loud: -17.5, floor: -60)
        let lopsidedClip = MixPlanner.decide(clip(), levels: levels(peak: -6, trimmed: -8, loud: -18, floor: -60), seconds: 20, targets: targets)
        let halves = [Stretch(start: 1, end: 6), Stretch(start: 7, end: 15)]
        if let plain = MixPlanner.ride(lopsidedClip, stretches: halves, levels: [faintPart, fullPart], targets: targets) {
            expect(plain.rides.map(\.volume) == [12, 2] && plain.gain == 0, "without a Gain effect the faint part stops at +12: \(plain.rides)")
            expect(plain.quiet.count == 1 && plain.quiet[0].index == 0 && abs(plain.quiet[0].shortfall - 12.5) < 0.01, "the faint part is noted as short: \(plain.quiet.map(\.shortfall))")
            let more = MixPlanner.gain(for: plain.quiet[0], in: plain.clip, words: 8, confidence: 0.8, targets: targets)
            expect(more == 12, "twelve more decibels where words were heard: \(more)")
            expect(MixPlanner.gain(for: plain.quiet[0], in: plain.clip, words: 0, confidence: 0, targets: targets) == 0, "none where no words were heard")
            if let lifted = MixPlanner.ride(plain, stretches: plain.stretches, levels: plain.stretchLevels, targets: targets, extra: [0: more]) {
                expect(lifted.gain == 12 && lifted.rides.map(\.volume) == [12, -10], "the clip is lifted and the full part's volume comes down: gain \(lifted.gain) \(lifted.rides)")
                expect(lifted.stretchOffsets.allSatisfy { abs($0) <= 3 }, "both parts end at the level: \(lifted.stretchOffsets)")
                expect(lifted.quiet.isEmpty && lifted.rideIsNew, "nothing is left short")
                // On a later run the clip has the Gain effect and the lowered line, and nothing moves.
                var later = lifted
                later.clip.gain = 12
                later.clip.keyframed = true
                later.clip.ridden = true
                later.clip.curve = RidePlanner.curve(lifted.rides, origin: 0)
                later.rides = []
                later.rideIsNew = false
                later.gain = 0
                if let second = MixPlanner.ride(later, stretches: halves, levels: [faintPart, fullPart], targets: targets) {
                    expect(!second.rideIsNew && second.quiet.isEmpty && second.rides.map(\.volume) == [12, -10], "a lifted clip is left alone on a second run: \(second.rides) quiet \(second.quiet.count)")
                } else { expect(false, "lifted clip not recognised on a second run") }
            } else { expect(false, "clip not planned with a Gain effect") }
        } else { expect(false, "lopsided clip not evened out") }

        // Whose keyframes are they? The balancer's own clip, a piece cut from it, or the editor's.
        var evenedEntry = MixUndoEntry(id: "U", name: "Take", volume: 0, gain: nil, loudness: false)
        evenedEntry.rides = true
        evenedEntry.media = "Original Media/take.mov|900"
        evenedEntry.sourceStart = 100
        evenedEntry.sourceSeconds = 60
        let plainEntry = MixUndoEntry(id: "P", name: "Other", volume: 3, gain: nil, loudness: false)
        let penned = VolumeCurve(level: 6, points: [VolumeCurve.Point(time: 110, level: 6), VolumeCurve.Point(time: 110.3, level: 0), VolumeCurve.Point(time: 140, level: 0), VolumeCurve.Point(time: 140.3, level: 9)])
        var marked = evenedEntry
        marked.line = penned.points.flatMap { [$0.time, $0.level] }
        let book = MixUndoRecord(project: "Rides", date: Date(), entries: [marked, plainEntry])
        expect(book.ride(for: "U", media: marked.media, sourceStart: 100, seconds: 60, curve: penned)?.id == "U", "the evened clip itself")
        expect(book.ride(for: "new1", media: marked.media, sourceStart: 120, seconds: 15, curve: penned)?.id == "U", "a piece cut from it, carrying its line")
        expect(book.ride(for: "K", media: marked.media, sourceStart: 400, seconds: 20, curve: penned) == nil, "another clip from the same recording is not a piece of it")
        expect(book.ride(for: "K2", media: marked.media, sourceStart: 90, seconds: 30, curve: penned) == nil, "a clip that only overlaps the stretch is not a piece of it")
        expect(book.ride(for: "X", media: "Original Media/else.mov|5", sourceStart: 120, seconds: 15, curve: penned) == nil, "another file altogether")
        // Keyframes the editor made, or changed, are the editor's: on the evened clip itself, and on reused footage inside its stretch.
        var edited = penned
        edited.points[1].level = -4
        expect(book.ride(for: "U", media: marked.media, sourceStart: 100, seconds: 60, curve: edited) == nil, "an evened clip whose keyframes were changed by hand is the editor's again")
        let byHand = VolumeCurve(level: 0, points: [VolumeCurve.Point(time: 125, level: 0), VolumeCurve.Point(time: 126, level: -12)])
        expect(book.ride(for: "reuse", media: marked.media, sourceStart: 120, seconds: 15, curve: byHand) == nil, "hand-made keyframes on reused footage are left alone")
        expect(book.ride(for: "P", media: marked.media, sourceStart: 400, seconds: 15, curve: byHand) == nil, "a balanced clip the editor keyframed later is left alone")
        var legacyEntry = evenedEntry
        legacyEntry.sourceStart = nil
        legacyEntry.sourceSeconds = nil
        expect(MixUndoRecord(project: "Old", date: Date(), entries: [legacyEntry]).ride(for: "new1", media: evenedEntry.media, sourceStart: 400, seconds: 5, curve: byHand) != nil, "a 2.5.0 record goes by the file alone")

        // An evened clip measured again gives the same line, whatever volumes it carries now: a second run finds nothing to do.
        let threePart = MixPlanner.decide(clip(), levels: levels(peak: -6, trimmed: -8, loud: -21, floor: -60), seconds: 30, targets: targets)
        var settled = evened(threePart, [Stretch(start: 1, end: 9), Stretch(start: 10, end: 18), Stretch(start: 19, end: 28)],
                             [levels(peak: -8, trimmed: -10, loud: -20, floor: -60), levels(peak: -10, trimmed: -12, loud: -22, floor: -60), levels(peak: -22, trimmed: -24, loud: -34, floor: -60)], targets)
        for round in 1...3 {
            guard let result = settled else { expect(false, "three-part clip not evened out"); break }
            expect(result.rideIsNew == (round == 1), "run \(round) writes the line \(round == 1 ? "once" : "no more"): \(result.rides)")
            var next = result
            next.clip.keyframed = true
            next.clip.ridden = true
            next.clip.curve = RidePlanner.curve(result.rides, origin: 0)
            next.rides = []
            next.rideIsNew = false
            settled = evened(next, [Stretch(start: 1, end: 9), Stretch(start: 10, end: 18), Stretch(start: 19, end: 28)],
                             [levels(peak: -8, trimmed: -10, loud: -20, floor: -60), levels(peak: -10, trimmed: -12, loud: -22, floor: -60), levels(peak: -22, trimmed: -24, loud: -34, floor: -60)], targets)
        }

        // An enhancement left on a clip with its box unticked is off.
        func settings(_ flags: Int) -> Data { Data("<ozml version=\"5.15\">\n<parameter name=\"Compressor\" id=\"1\" factoryID=\"2\">\n\t<flags>\(flags)</flags>\n\t<parameter name=\"Preset\" id=\"1\"><flags>65552</flags></parameter></parameter>".utf8) }
        expect(MixTimeline.switchedOff(settings(4296752)), "an unticked Loudness is off")
        expect(!MixTimeline.switchedOff(settings(4263984)), "a ticked Loudness is on")
        expect(!MixTimeline.switchedOff(nil) && !MixTimeline.switchedOff(Data("<x/>".utf8)), "an effect with no settings counts as on")

        // A clip's Loudness settings, as Final Cut stores them: the threshold holds 100 minus the Amount.
        func loudness(_ threshold: String, _ ratio: String) -> Data { Data("<ozml><parameter name=\"Compressor\" id=\"1\"><flags>4263984</flags><parameter name=\"Threshold [dB]\" id=\"1\"><flags>16</flags><curve type=\"1\" default=\"60\" value=\"\(threshold)\" round=\"0\"></curve></parameter><parameter name=\"Ratio\" id=\"2\"><flags>16</flags><curve type=\"1\" default=\"17\" value=\"\(ratio)\" round=\"0\"></curve></parameter></parameter></ozml>".utf8) }
        let dialled = MixTimeline.loudnessSettings(loudness("57", "85"))
        expect(dialled?.amount == 43 && dialled?.uniformity == 100, "Loudness at Amount 43, Uniformity 100 is read back")
        let half = MixTimeline.loudnessSettings(loudness("100", "68.496877978833908"))
        expect(half?.amount == 0 && abs((half?.uniformity ?? 0) - 50) < 0.1, "Loudness at Amount 0, Uniformity 50 is read back")
        expect(MixTimeline.loudnessSettings(nil) == nil && MixTimeline.loudnessSettings(Data("<x/>".utf8)) == nil, "no settings, no Loudness values")

        // What Final Cut's Loudness does, from the measured table.
        expect(abs(LoudnessCurve.level(-18, amount: 50) - -7.7) < 0.05, "a tone at -18 comes out at -7.7 with Amount 50")
        expect(abs(LoudnessCurve.level(-60, amount: 0) - -63.6) < 0.05 && abs(LoudnessCurve.level(-66, amount: 0) - -69.6) < 0.05, "under the threshold the gain is flat")
        expect(LoudnessCurve.level(-30, amount: 37.5) > LoudnessCurve.level(-30, amount: 25) && LoudnessCurve.level(-30, amount: 37.5) < LoudnessCurve.level(-30, amount: 50), "between two measured Amounts the level lies between")
        expect((15...25).contains(LoudnessCurve.amount(for: -6, reaching: -7.2)), "a voice recorded hot needs little Amount")
        expect((80...95).contains(LoudnessCurve.amount(for: -24, reaching: -7.2)), "a voice recorded quietly needs a lot")
        expect(LoudnessCurve.amount(for: -45, reaching: -7.2) == 100, "and one recorded very quietly all of it")
        // The clip volume that puts the top of Loudness at the limiter level.
        expect(LoudnessPlanner.volume(oneChannel: false, limit: -4) == -4 && LoudnessPlanner.volume(oneChannel: true, limit: -4) == 1, "volume -4 for two channels, +1 for one")
        expect(LoudnessPlanner.volume(oneChannel: false, limit: -2) == -2 && LoudnessPlanner.volume(oneChannel: true, limit: -6) == -1, "the volume follows the limiter level")
        expect(abs(LoudnessPlanner.target(BalanceLevels()) - -7.2) < 0.001 && LoudnessPlanner.target(BalanceLevels(speech: -4.1, limit: -4)) <= LoudnessCurve.top - 0.7, "speech can only be pushed so near the top")
        // A plan for dialogue: an ordinary two-channel clip, a quiet noisy one, a silent one and a music clip.
        let talk = clip(), faint = clip(), still = clip()
        var tune = clip(audioOnly: true)
        tune.frames = 3000
        let talkLevels = levels(peak: -5, trimmed: -8, loud: -17, floor: -40), faintLevels = levels(peak: -27, trimmed: -30, loud: -39, floor: -45)
        var measuredLevels = [String: ClipLevels]()
        measuredLevels[talk.id] = talkLevels
        measuredLevels[faint.id] = faintLevels
        measuredLevels[still.id] = levels(peak: -50, trimmed: -52, loud: -62, floor: -66)
        measuredLevels[tune.id] = levels(peak: -1, trimmed: -3, loud: -12, floor: -20)
        let planned = LoudnessPlanner.settings(for: [talk, faint, still, tune], levels: measuredLevels, frameSeconds: 1.0 / 60, wanted: BalanceLevels())
        expect(planned.count == 2 && planned[still.id] == nil && planned[tune.id] == nil, "only dialogue gets Loudness")
        let usual = planned[talk.id], quietOne = planned[faint.id]
        expect(usual != nil && (20...40).contains(usual!.amount) && !usual!.heldBack && usual!.volume == -4, "an ordinary clip gets a middling Amount")
        expect(usual != nil && abs(usual!.expectedPeak + 5.5) < 1.2, "and lands near the speech level")
        expect(quietOne != nil && quietOne!.heldBack && quietOne!.amount < quietOne!.wanted && quietOne!.expectedPeak < -8, "a quiet clip in a noisy room is held back for its background")
        // The plan as changes: Loudness to set, volume to move, an old Gain effect to zero. A clip that has it all is left alone.
        var done = clip(volume: -4)
        done.loudness = true; done.loudnessAmount = Double(planned[talk.id]!.amount) + 1; done.loudnessUniformity = 100
        var old = clip(volume: 12, gain: 9)
        let decided = LoudnessPlanner.plan([MixDecision(clip: done, kind: .speech, levels: talkLevels), MixDecision(clip: old, kind: .speech, levels: talkLevels)], frameSeconds: 1.0 / 60, wanted: BalanceLevels())
        expect(decided[0].loudness != nil && !decided[0].loudnessNew && decided[0].change == 0 && !decided[0].gainOff, "a clip that already has its setting is left alone")
        expect(decided[1].loudnessNew && decided[1].change == -16 && decided[1].gainOff && decided[1].shortfall == 0, "a clip from the older method gets Loudness, its volume moved and its Gain effect zeroed")
        old.loudness = true; old.loudnessAmount = 0; old.loudnessUniformity = 100
        let playing = LoudnessPlanner.speechLevel([done], levels: [done.id: talkLevels], frameSeconds: 1.0 / 60)
        expect(playing != nil && abs(playing! + 12) < 2, "balanced dialogue plays around -12")
        expect(LoudnessPlanner.speechLevel([clip()], levels: [:], frameSeconds: 1.0 / 60) == nil, "no dialogue, no speech level")

        // The levels typed into the screen a voices balance starts with.
        expect(BalanceLevels().speech == -5.5 && BalanceLevels().limit == -4, "the screen starts at -5.5 and -4")
        expect(BalanceLevels.parse("-5.5") == -5.5 && BalanceLevels.parse(" −4 dB ") == -4 && BalanceLevels.parse("5,5") == -5.5, "levels are read however they are typed")
        expect(BalanceLevels.parse("loud") == nil && BalanceLevels.parse("") == nil, "words are not a level")
        // The levels screen comes back when a field cannot be read. The other field keeps what was typed in it.
        var typed = LevelsDialog.read(speech: "-7", limit: "-4..5", before: BalanceLevels())
        expect(typed.0 == BalanceLevels(speech: -7, limit: -4) && typed.1 != nil, "a slip in one level leaves the other as typed: \(typed)")
        typed = LevelsDialog.read(speech: "-7", limit: "-4.5", before: typed.0)
        expect(typed.0 == BalanceLevels(speech: -7, limit: -4.5) && typed.1 == nil, "and once it is put right both are used: \(typed)")
        expect(LevelsDialog.read(speech: "-3", limit: "-4", before: BalanceLevels()).1 != nil, "a pair that cannot be used is said to be so")
        // Final Cut's inspector writes numbers the way the Mac's region does.
        expect(MixDriver.number(in: "42.0") == 42 && MixDriver.number(in: "42,0") == 42 && MixDriver.number(in: "−3,5 dB") == -3.5 && MixDriver.number(in: "-3.5") == -3.5, "a number with a comma is the same number")
        expect(MixDriver.number(in: "") == nil && MixDriver.number(in: "–") == nil, "and nothing is no number")
        // A click on another clip during a run must not send the next setting there. Anything less plain does not stop the run.
        let one: MixDriver.Selection = (1, "AV-Clip: A", "01:00:05:00")
        expect(!MixDriver.isAnother(one, than: one), "the clip that was selected is still that clip")
        expect(MixDriver.isAnother((1, "AV-Clip: A", "01:00:09:00"), than: one), "another piece of the same recording is another clip")
        expect(MixDriver.isAnother((1, "AV-Clip: B", "01:00:05:00"), than: one), "and so is one of another name")
        expect(MixDriver.isAnother((2, "", ""), than: one) && MixDriver.isAnother(one, than: (3, "", "")), "and any other number of clips")
        expect(!MixDriver.isAnother((0, "", ""), than: one), "with nothing selected there is no other clip to change")
        expect(!MixDriver.isAnother((1, "AV-Clip: A", ""), than: one) && !MixDriver.isAnother(one, than: (1, "AV-Clip: A", "")), "a clip too narrow to show its timecode is not taken for another")
        expect(!MixDriver.isAnother((3, "", ""), than: (3, "", "")), "several clips are told by their number alone")
        expect(BalanceLevels(speech: -3, limit: -4).problem != nil && BalanceLevels(speech: -5.5, limit: -4).problem == nil, "speech cannot sit above the limiter")

        // Echo: how fast the sound dies away after a phrase. Bursts of noise stand in for phrases, each followed by a
        // pause, in a room that adds a tail 15 dB under the voice with a given decay time, or with a steady hiss.
        func phrases(tail seconds: Double, hiss: Double = 0) -> [Float] {
            let rate = 48_000.0
            var seed: UInt64 = 42
            func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(Int64(bitPattern: seed >> 11) % 2_000_001) / 1_000_000 - 1 }
            var dry = [Double](repeating: 0, count: Int(rate * 24))
            // A band of noise around 1 kHz, 0.6 s on, 0.6 s off.
            var low = 0.0, lower = 0.0
            for index in dry.indices where Int(Double(index) / rate / 0.6) % 2 == 0 {
                low += 0.25 * (noise() - low); lower += 0.02 * (low - lower)
                dry[index] = 0.5 * (low - lower)
            }
            var out = dry
            if seconds > 0 {
                // A tail that starts 15 dB under the voice and falls 60 dB in the given time: a leaky sum of what came before.
                let keep: Double = pow(10.0, -3.0 / (seconds * rate)), start: Double = pow(10.0, -15.0 / 20.0)
                var energy = 0.0
                for index in dry.indices {
                    energy = energy * keep * keep + dry[index] * dry[index] * (1 - keep * keep)
                    out[index] += start * energy.squareRoot() * noise() * 1.7
                }
            }
            return out.map { Float($0 + hiss * noise()) }
        }
        let dryRoom = EchoMeter.reading(EchoMeter.levels(phrases(tail: 0), rate: 48_000))
        let echoRoom = EchoMeter.reading(EchoMeter.levels(phrases(tail: 0.6), rate: 48_000))
        let shop = EchoMeter.reading(EchoMeter.levels(phrases(tail: 0, hiss: 0.014), rate: 48_000))
        expect(dryRoom.endings.count >= 15 && echoRoom.endings.count >= 15, "every phrase ending is found (\(dryRoom.endings.count), \(echoRoom.endings.count))")
        expect(dryRoom.fall != nil && dryRoom.fall! < -50 && EchoPlanner.verdict(dryRoom) == .dry, "a dry recording falls fast and needs nothing (\(dryRoom.fall ?? 0))")
        expect(echoRoom.fall != nil && (-40 ... -22).contains(echoRoom.fall!), "an echoey room holds the level up (\(echoRoom.fall ?? 0))")
        if case .echo(let amount) = EchoPlanner.verdict(echoRoom) { expect(amount == 25 || amount == 45, "and gets a preset (\(amount))") } else { expect(false, "an echoey room is called echo (\(EchoPlanner.verdict(echoRoom)))") }
        expect(EchoPlanner.verdict(shop) == .background, "steady background sound is not echo (\(shop.fall ?? 0), slide \(shop.slide ?? 0))")
        expect(EchoPlanner.verdict(EchoReading()) == .unknown && EchoReading().fall == nil, "no phrase endings, no verdict")
        expect(abs(dryRoom.talk - 12) < 2.5 && EchoPlanner.isTalk(dryRoom) && !EchoPlanner.isTalk(EchoReading(endings: [], speech: 40, seconds: 60, talk: 2)), "a recording that is mostly speech is talk (\(dryRoom.talk))")
        // The Amount follows from the shortfall: a quarter of the sound left in takes 12 dB off the room.
        expect(EchoPlanner.amount(for: -46) == 0 && EchoPlanner.amount(for: -42) == 0 && EchoPlanner.amount(for: -40.5) == 25 && EchoPlanner.amount(for: -37.2) == 45 && EchoPlanner.amount(for: -34.5) == 45 && EchoPlanner.amount(for: -10) == 45, "none for a dry or nearly dry room, light for a mildly echoey one, medium from there on")
        expect(EchoDialog.presets.map(\.amount) == [25, 45, 70] && EchoDialog.opening(45).preset == 1 && EchoDialog.opening(25).preset == 0 && EchoDialog.opening(0).preset == nil && EchoDialog.opening(0).typed == "" && EchoDialog.opening(30).typed == "30", "the screen opens on the suggested preset, or on an empty Custom field")
        expect(abs(EchoPlanner.gain(amount: 25) - 3.5) < 0.2 && abs(EchoPlanner.gain(amount: 45) - 6.8) < 0.2 && abs(EchoPlanner.gain(amount: 70) - 9.5) < 0.2 && EchoPlanner.gain(amount: 0) == 0, "what Voice Isolation takes off, as measured through Final Cut")
        expect(abs(EchoPlanner.expected(-34.5, amount: 70) + 44) < 0.5 && EchoPlanner.expected(-34, amount: 0) == -34, "what to expect afterwards")
        // The Amount the inspector shows against the mix Final Cut stores, as measured.
        for (amount, mix) in [(0.0, 0.0), (5, 5), (10, 16.9518), (20, 41.9518), (30, 56.5759), (50, 75), (70, 87.1357), (90, 96.1999), (100, 100)] {
            expect(abs(MixTimeline.isolationMix(amount: amount) - mix) < 0.01 && abs(MixTimeline.isolationAmount(mix: mix) - amount) < 0.01, "Amount \(amount) is a mix of \(mix)")
        }
        // A piece cut from a clip the echo command set is known by its recording, its place in it and the Amount it carries.
        var echoEntry = MixUndoEntry(id: "a", name: "A", volume: 0, gain: nil, loudness: false)
        echoEntry.isolated = true; echoEntry.isolation = false; echoEntry.isolationSet = 45; echoEntry.isolationMedia = "m"; echoEntry.isolationStart = 10; echoEntry.isolationSeconds = 8; echoEntry.echoOnly = true
        func adopted(_ media: String, from start: Double, seconds: Double, amount: Double?) -> MixUndoEntry? {
            var record = MixUndoRecord(project: "p", date: Date(), entries: [echoEntry]), clip = MixClip(id: "b", name: "B", row: .main, start: 90, frames: Int(seconds * 30))
            clip.media = MediaReference(relativePath: media, fileSize: 1)
            (clip.sourceStart, clip.voiceIsolation, clip.isolationAmount) = (start, amount != nil, amount)
            record.adopt([clip], frameSeconds: 1.0 / 30)
            return record.entries.first { $0.id == "b" }
        }
        echoEntry.isolationMedia = "m|1"
        let taken = adopted("m", from: 12, seconds: 3, amount: 45)
        expect(taken?.isolated == true && taken?.isolation == false && taken?.isolationSet == 45 && taken?.echoOnly == true, "a piece inside the stretch, with the Amount, is the command's")
        expect(adopted("m", from: 12, seconds: 3, amount: 30) == nil && adopted("m", from: 12, seconds: 3, amount: nil) == nil && adopted("m", from: 17, seconds: 3, amount: 45) == nil && adopted("x", from: 12, seconds: 3, amount: 45) == nil, "another Amount, none, another stretch and another recording are not")
        // Voice Isolation as Final Cut stores it.
        let isolation = "<parameter name=\"AUSoundIsolation\" id=\"1\"><flags>4263984</flags><parameter name=\"Parameters\" id=\"2\"><parameter name=\"Wet/Dry Mix\" id=\"0\"><flags>16</flags><curve type=\"1\" default=\"100\" value=\"75\" round=\"0\"><min>-100</min></curve></parameter></parameter></parameter>"
        expect(MixTimeline.isolationAmount(Data(isolation.utf8)) == 50 && MixTimeline.isolationAmount(Data("<parameter name=\"Compressor\"/>".utf8)) == nil, "the Voice Isolation Amount is read from its settings")
        expect(EchoDialog.parse("70") == 70 && EchoDialog.parse(" 62.6 % ") == 63 && EchoDialog.parse("0") == 0 && EchoDialog.parse("101") == nil && EchoDialog.parse("lots") == nil, "the Amount is read as typed")

        // The accuracy mode's second opinion: when to ask, what Whisper's answer holds, and how its words are timed.
        func said(_ confidence: Double) -> [SpokenWord] { [SpokenWord(text: "oh", start: 0, end: 0.3, confidence: confidence)] }
        expect(SecondOpinion.needed([]) && SecondOpinion.needed(said(0.4)) && !SecondOpinion.needed(said(0.7)) && SecondOpinion.needed(said(0.9)), "Whisper's words are used when nothing was heard, without conviction, or with full conviction: not in between")
        let whisper = #"{"transcription":[{"offsets":{"from":0,"to":30000},"text":" [BLANK_AUDIO] Not how it works, dawg. (laughs)"},{"text":" *sighs* Yeah. ♪"}]}"#
        expect(SecondOpinion.parse(Data(whisper.utf8)) == ["Not", "how", "it", "works,", "dawg.", "Yeah."], "Whisper's words, without its remarks: \(SecondOpinion.parse(Data(whisper.utf8)))")
        expect(SecondOpinion.parse(Data("{}".utf8)).isEmpty && SecondOpinion.parse(Data("no".utf8)).isEmpty, "nothing to read, no words")
        let timed = SecondOpinion.spread(["Not", "how", "it", "works"], from: 10, to: 12)
        expect(timed.count == 4 && timed[0].start == 10 && abs(timed[3].end - 12) < 0.001 && timed[0].text == "Not" && timed[1].text == " how" && timed[3].end - timed[3].start > timed[2].end - timed[2].start, "words are spread over the stretch by their length")
        // Whisper's words take the times of the words Apple heard the same.
        let apple = [SpokenWord(text: "all", start: 20.0, end: 20.2), SpokenWord(text: " those", start: 20.2, end: 20.5), SpokenWord(text: " bricks", start: 20.5, end: 21.0),
                     SpokenWord(text: " with,", start: 21.0, end: 21.3), SpokenWord(text: " uh,", start: 21.3, end: 21.6), SpokenWord(text: " this", start: 22.0, end: 22.2),
                     SpokenWord(text: " porn", start: 22.2, end: 22.6), SpokenWord(text: " works", start: 22.6, end: 23.0)]
        let fitted = SecondOpinion.timed(["All", "those", "bricks", "with", "you,", "this", "port", "works."], beside: apple, from: 20, to: 23.5)
        expect(fitted.map(\.text).joined() == "All those bricks with you, this port works." && fitted[2].start == 20.5 && fitted[5].start == 22.0 && fitted[7].start == 22.6, "words both heard keep Apple's times: \(fitted.map { String(format: "%@@%.2f", $0.text, $0.start) })")
        expect(fitted[4].start >= 21.3 - 0.001 && fitted[4].end <= 22.0 + 0.001 && fitted[6].start >= 22.2 - 0.001 && fitted[6].end <= 22.6 + 0.001, "a word only Whisper heard sits between its neighbours")
        expect(zip(fitted, fitted.dropFirst()).allSatisfy { $0.end <= $1.start + 0.001 && $0.start < $0.end }, "and the times run forward")
        // At a tight cut Apple's last word ends on the clip's end. Words only Whisper heard after it must stay inside.
        let cut = [SpokenWord(text: "this", start: 30.0, end: 30.3), SpokenWord(text: " port", start: 30.3, end: 30.7), SpokenWord(text: " works", start: 30.7, end: 31.0)]
        let squeezed = SecondOpinion.timed(["This", "port", "works", "both", "ways."], beside: cut, from: 30, to: 31)
        expect(squeezed.count == 5 && squeezed.allSatisfy { $0.start >= 30 - 0.001 && $0.end <= 31 + 0.001 && $0.end > $0.start }, "no word runs past the clip's end: \(squeezed.map { String(format: "%.2f-%.2f", $0.start, $0.end) })")
        expect(CaptionBuilder.words(squeezed, from: 30, to: 31).count == 5, "so none is dropped from the caption")
        // Words only Whisper heard before Apple's first word, or after its last, use the room the clip has there.
        let heardHalf = [SpokenWord(text: "hello", start: 12.0, end: 12.4), SpokenWord(text: " there", start: 12.4, end: 12.8)]
        let roomy = SecondOpinion.timed(["Well", "now,", "hello", "there", "my", "old", "friend."], beside: heardHalf, from: 10, to: 16)
        expect(roomy[0].start == 10 && roomy[1].end <= 12.001 && roomy[2].start == 12.0 && abs(roomy[6].end - 16) < 0.001 && roomy[4].end - roomy[4].start > 0.5, "the words before and after take the room there is: \(roomy.map { String(format: "%.2f", $0.start) })")
        expect(SecondOpinion.words(in: "f*** you, you piece of s*** *sighs* okay") == ["f***", "you,", "you", "piece", "of", "s***", "okay"], "starred-out words are words, a starred remark is not: \(SecondOpinion.words(in: "f*** you, you piece of s*** *sighs* okay"))")
        expect(SecondOpinion.code(for: "en-US") == "en" && SecondOpinion.code(for: "fr-FR") == "fr" && SecondOpinion.code(for: "yue-CN") == "yue", "the language as Whisper names it")
        let alone = SecondOpinion.timed(["Yeah."], beside: [], from: 5, to: 6)
        expect(alone.count == 1 && alone[0].start == 5 && abs(alone[0].end - 6) < 0.001, "with nothing from Apple the words fill the clip")
        expect(SecondOpinion.spread([], from: 0, to: 1).isEmpty && SecondOpinion.spread(["a"], from: 1, to: 1).isEmpty, "nothing to spread")

        // A sound file the editor gave a voice enhancement is a voice, never music, whatever its length.
        var markedClip = clip(); markedClip.audioOnly = true; markedClip.role = "dialogue"
        expect(!MixPlanner.markedAsVoice(markedClip), "a bare sound file is not marked as a voice")
        markedClip.loudness = true
        expect(MixPlanner.markedAsVoice(markedClip), "a sound file with Loudness on is a voice")
        markedClip.loudness = false; markedClip.voiceIsolation = true
        expect(MixPlanner.markedAsVoice(markedClip), "and so is one with Voice Isolation on")
        markedClip.role = "music"
        expect(!MixPlanner.markedAsVoice(markedClip), "but not one the editor gave the Music role")
        var withPicture = clip(); withPicture.loudness = true
        expect(!MixPlanner.markedAsVoice(withPicture), "a clip with picture is not a sound file")

        // The caption style: saved and read back, and the face kept when the family changes. What is set here stays in memory. macOS
        // keeps the settings of a program like this one in the real home folder, whatever HOME says, and up to 3.4.2 these checks
        // left an empty file there.
        var settings = [String: Any]()
        func keep(_ value: Any?, _ key: NSString) { settings[key as String] = value; UserDefaults.standard.setVolatileDomain(settings, forName: UserDefaults.argumentDomain) }
        let set: @convention(block) (AnyObject, AnyObject?, NSString) -> Void = { keep($1, $2) }, remove: @convention(block) (AnyObject, NSString) -> Void = { keep(nil, $1) }
        for (name, work) in [("setObject:forKey:", imp_implementationWithBlock(set)), ("removeObjectForKey:", imp_implementationWithBlock(remove))] {
            method_setImplementation(class_getInstanceMethod(UserDefaults.self, NSSelectorFromString(name))!, work)
        }
        CaptionStyle(font: "AvenirNext-Heavy", size: 125).save()
        expect(CaptionStyle.saved == CaptionStyle(font: "AvenirNext-Heavy", size: 125), "a chosen style is kept")
        expect(CFPreferencesCopyValue("captionFont" as CFString, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) == nil, "and these checks leave no settings behind")
        CaptionStyle().save()
        expect(CaptionStyle.saved == CaptionStyle() && UserDefaults.standard.object(forKey: "captionFont") == nil && UserDefaults.standard.object(forKey: "captionSize") == nil, "the standard style leaves no setting behind")
        CaptionStyle(font: CaptionStyle.titleFont, size: 100).save()
        expect(UserDefaults.standard.object(forKey: "captionFont") == nil, "nor does choosing the title's own font")
        UserDefaults.standard.set(9999, forKey: "captionSize")
        expect(CaptionStyle.saved.size == 100, "a size out of all reason is taken as standard")
        CaptionStyle().save()
        let avenir = [CaptionFonts.Face(name: "AvenirNext-Regular", style: "Regular", weight: 5), CaptionFonts.Face(name: "AvenirNext-Italic", style: "Italic", weight: 5),
                      CaptionFonts.Face(name: "AvenirNext-DemiBold", style: "Demi Bold", weight: 8), CaptionFonts.Face(name: "AvenirNext-Bold", style: "Bold", weight: 9),
                      CaptionFonts.Face(name: "AvenirNext-Heavy", style: "Heavy", weight: 11)]
        expect(CaptionFonts.nearest(to: CaptionFonts.Face(name: "SFProDisplay-Bold", style: "Bold", weight: 9), in: avenir)?.name == "AvenirNext-Bold", "Bold stays Bold in another family")
        expect(CaptionFonts.nearest(to: CaptionFonts.Face(name: "X-Black", style: "Black", weight: 12), in: avenir)?.name == "AvenirNext-Heavy", "with no such style, the nearest weight")
        expect(CaptionFonts.nearest(to: CaptionFonts.Face(name: "X-Book", style: "Book", weight: 5), in: avenir)?.name == "AvenirNext-Regular", "upright before italic")
        let standard = CaptionFonts.missingNote(CaptionStyle.titleFont, standardInstalled: false)
        expect(standard.contains("SF Pro is not on this Mac") && !standard.contains("Captions get"), "a missing SF Pro is not promised as its own replacement: \(standard)")
        expect(CaptionFonts.missingNote("Gone-Bold", standardInstalled: true).contains("Captions get SF Pro Display Bold") && CaptionFonts.missingNote("Gone-Bold", standardInstalled: false).contains("neither is SF Pro"), "nor for another font when it is missing too")
        expect(CaptionFonts.nearest(to: nil, in: avenir)?.name == "AvenirNext-Bold" && CaptionFonts.nearest(to: nil, in: []) == nil, "a new family starts on Bold")
        expect(CaptionFonts.installed("Helvetica-Bold") && !CaptionFonts.installed("NoSuchFont-Nowhere"), "which fonts are on this Mac")
        for (font, here, wanted) in [(nil, [CaptionStyle.titleFont], "SF Pro Display Bold, 90 %"), (nil, [], "SF Pro Display Bold, 90 % (not on this Mac: SF Pro Display Bold)"), ("Gone-Heavy", [CaptionStyle.titleFont], "SF Pro Display Bold, 90 % (not on this Mac: Gone-Heavy)"),
                                     ("Gone-Heavy", [], "SF Pro Display Bold, 90 % (not on this Mac: Gone-Heavy, SF Pro Display Bold)"), ("Helvetica-Bold", ["Helvetica-Bold"], "Helvetica Bold, 90 %")] as [(String?, [String], String)] {
            let said = CaptionFonts.inUse(CaptionStyle(font: font, size: 90), installed: here.contains)
            expect(said == wanted, "the font in use: \(said), not \(wanted)")
        }
        expect(CaptionFonts.place(of: "Helvetica-Bold")?.family == "Helvetica" && CaptionFonts.place(of: "NoSuchFont-Nowhere") == nil, "a font's family")

        // The window's own logic, without showing it: what it opens on, and what changing the family does.
        _ = NSApplication.shared
        MainActor.assumeIsolated {
            let (_, chosen) = CaptionStyleDialog.screen(CaptionStyle(font: "AvenirNext-Heavy", size: 125))
            expect(chosen.family.titleOfSelectedItem == "Avenir Next" && chosen.face.titleOfSelectedItem == "Heavy" && chosen.font == "AvenirNext-Heavy" && chosen.percent == 125, "it opens on the saved font and size")
            chosen.family.selectItem(withTitle: "Helvetica")
            chosen.familyChanged(nil)
            expect(chosen.font == "Helvetica-Bold" && chosen.preview.font == "Helvetica-Bold", "another family keeps a heavy style as near as it has: \(chosen.font ?? "nil")")
            chosen.size.selectItem(withTag: 70)
            chosen.changed(nil)
            expect(chosen.percent == 70 && chosen.preview.size == 70, "the size follows the menu")
            let (_, standard) = CaptionStyleDialog.screen(CaptionStyle())
            expect(standard.percent == 100 && (standard.font == CaptionStyle.titleFont || standard.missing == CaptionStyle.titleFont), "the standard style opens on the title's own font")
            let (_, gone) = CaptionStyleDialog.screen(CaptionStyle(font: "NoSuchFont-Nowhere", size: 100))
            expect(gone.font == "NoSuchFont-Nowhere" && gone.family.titleOfSelectedItem?.hasSuffix("(not installed)") == true && !gone.face.isEnabled, "a font that is not installed stays chosen, and says so")
            gone.family.selectItem(withTitle: "Helvetica")
            gone.familyChanged(nil)
            expect(gone.font?.hasPrefix("Helvetica") == true && gone.missing == nil && gone.family.itemArray.allSatisfy { !$0.title.hasSuffix("(not installed)") }, "until another is picked: \(gone.font ?? "nil")")
            let (_, odd) = CaptionStyleDialog.screen(CaptionStyle(font: "Helvetica", size: 85))
            expect(odd.percent == 85 && odd.size.titleOfSelectedItem == "85 %", "a size from elsewhere is kept and listed")
            captionReviewChoices()
            captionSpellingChoices()
        }

        // Timecode to frames, including drop-frame.
        expect(MixDriver.frame(of: "00:27:13:36", rate: 60) == 98016, "60 fps timecode")
        expect(MixDriver.frame(of: "00:01:00;02", rate: 30) == 1800, "drop-frame minute")
        expect(MixDriver.frame(of: "00:10:00;00", rate: 30) == 17982, "drop-frame ten minutes")

        // The clipboard goes back to what it was, and only once: a command that was overtaken by a newer one leaves it alone.
        MainActor.assumeIsolated {
            let board = NSPasteboard.withUniqueName(), clipType = NSPasteboard.PasteboardType(finalCutClipboardType)
            func put(_ text: String) { board.clearContents(); board.setString(text, forType: .string) }
            func putClip(_ name: String) { board.clearContents(); board.setData(Data(name.utf8), forType: clipType) }
            let desk = ClipboardLoan(board)
            put("the editor's")
            let only = desk.begin(); putClip("a clip"); desk.end(only)
            expect(board.string(forType: .string) == "the editor's" && board.data(forType: clipType) == nil, "the clipboard is put back after a command")
            let first = desk.begin(); putClip("first clip")
            let second = desk.begin(); putClip("second clip")
            desk.end(first)
            expect(board.data(forType: clipType) == Data("second clip".utf8), "a command that was overtaken does not touch the newer one's clipboard")
            desk.end(second)
            expect(board.string(forType: .string) == "the editor's", "and the newer one puts back what was there before the first")
            putClip("copied in Final Cut")
            let third = desk.begin(); putClip("a timeline"); desk.end(third); desk.end(third); desk.end(first)
            expect(board.data(forType: clipType) == Data("copied in Final Cut".utf8), "a clip the editor had copied comes back too")
            let long = desk.begin(); putClip("a timeline"); put("copied meanwhile"); desk.end(long)
            expect(board.string(forType: .string) == "copied meanwhile", "what the editor copies in another app during a long run stays")
            let empty = desk.begin(); board.clearContents(); desk.end(empty)
            expect(board.string(forType: .string) == "copied meanwhile", "an emptied clipboard is filled again")
            board.releaseGlobally()
        }

        // A timeline copy, read back. A voice-over hung under a clip is the clip the timeline shows: its own name, its
        // length and place, and the Loudness set on it. Until 3.2 the piece of recording inside it was read in its place.
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov", origin: 100), recording = copy.media("Original Media/vo.caf")
        let level = copy.loudness(amount: 31)
        let voice = copy.voiceOver("vo1", media: recording, from: 6, seconds: 3, at: (own: 6, parent: 13), extra: ["audioEffects": level])
        let first = copy.clip("Talk", media: camera, from: 12, seconds: 4, origin: 100, hung: [voice]), second = copy.clip("More talk", media: camera, from: 30, seconds: 2, origin: 100)
        do {
            let timeline = try MixTimeline(clipboard: copy.timeline([first, second], seconds: 6))
            expect(timeline.clips.map(\.name) == ["Talk", "vo1", "More talk"] && timeline.totalFrames == 150, "three clips, in order: \(timeline.clips.map(\.name)), \(timeline.totalFrames) frames")
            if let vo = timeline.clips.first(where: { $0.name == "vo1" }) {
                expect(vo.row == .connected && vo.start == 25 && vo.frames == 75, "the voice-over stands one second into the clip above it, three seconds long: \(vo.start), \(vo.frames)")
                expect(vo.audioOnly && vo.hasAudio && vo.sourceStart == 6 && vo.media?.relativePath == "Original Media/vo.caf", "it plays its recording from the sixth second: \(vo.sourceStart)")
                expect(vo.loudness && vo.loudnessAmount == 31 && vo.loudnessUniformity == 100, "its Loudness is the clip's own: \(vo.loudness) \(vo.loudnessAmount ?? -1) \(vo.loudnessUniformity ?? -1)")
            }
            expect(timeline.clips.first?.sourceStart == 12 && timeline.clips.last?.start == 100, "and the clips of the main storyline are where they were")
        } catch { expect(false, "the timeline copy is read: \(error.localizedDescription)") }

        print(failures == 0 ? "All audio balance checks passed." : "\(failures) audio balance checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
