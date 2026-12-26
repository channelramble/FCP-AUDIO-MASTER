import AppKit

/// Checks for the captions that Edit Vlog puts on quiet lines, and for the rules that decide on this Mac when no AI tool does.
/// Run: tests/run.zsh lines
@main struct EditCaptionTests {
    static var failures = 0
    static let fps = 60.0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    /// Random numbers that come out the same in every run.
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
    }

    /// A made-up recording: a room at -60 dB, and lines in it at the loudness given.
    static func sound(_ seconds: Double, _ lines: [(start: Double, end: Double, level: Float)]) -> EditSound {
        var levels = [Float](repeating: -60, count: Int(seconds * 100))
        for line in lines { for index in Int(line.start * 100)..<min(levels.count, Int(line.end * 100)) { levels[index] = line.level } }
        return EditSound(levels: levels)
    }

    /// A line as words of equal length, one right after the other.
    static func said(_ text: String, from start: Double, to end: Double) -> [SpokenWord] {
        let words = text.split(separator: " ").map(String.init), length = (end - start) / Double(max(1, words.count))
        return words.enumerated().map { SpokenWord(text: $0.element, start: start + Double($0.offset) * length, end: start + Double($0.offset + 1) * length) }
    }

    /// The captions of one quiet line between two loud ones, in a piece that holds all three.
    static func quiet(_ text: String, opening: Bool = false, seconds: Double = 2) -> [EditCaption] {
        let room = sound(20, [(1, 4, -20), (6, 6 + seconds, -46), (12, 15, -20)])
        let words = said("This one is loud enough.", from: 1, to: 4) + said(text, from: 6, to: 6 + seconds) + said("And so is this one.", from: 12, to: 15)
        let phrases = EditPhrase.phrases(of: room, words: words, recording: 0, from: 1)
        var piece = EditPiece(recording: 0, first: 30, end: 1000, phrases: phrases.map(\.id))
        piece.isOpening = opening
        return EditCaptions.captions(for: [piece], phrases: phrases, sounds: [0: room], words: [0: words], fps: fps)
    }

    static func main() throws {
        captions()
        random()
        titles()
        try rules(URL(fileURLWithPath: CommandLine.arguments[1]))
        guard failures == 0 else { print("\(failures) checks of the captions and rules failed."); exit(1) }
        print("All checks of the captions and rules passed.")
    }

    // MARK: Captions

    static func captions() {
        let saved = CaptionBuilder.spellings
        CaptionBuilder.spellings = ["eyephone": "iPhone", "bleep": "do not substitute"]
        expect(quiet("Eyephone cases are slippery.").first?.text == "\"iPhone cases are slippery.\"", "spelling in an ordinary caption")
        expect(EditCaptions.quoted("Eyephone or [bleep]?", inOpening: false) == "\"iPhone or [bleep]?\"", "reviewed wording uses spellings and respects a mask")
        CaptionBuilder.spellings = saved
        // Only the quiet line gets one, from a moment before its first word to a moment after its last.
        let one = quiet("Can we go home now?")
        expect(one.map(\.text) == ["\"Can we go home now?\""], "one quiet line: \(one)")
        if let caption = one.first {
            expect(abs(Double(caption.first) / fps - 5.95) < 0.02 && abs(Double(caption.end) / fps - 8.2) < 0.02, "its time: \(Double(caption.first) / fps) to \(Double(caption.end) / fps)")
        }
        for (heard, wanted) in [
            // A sentence begins with a capital, and one that breaks off ends in dots. A comma that nothing follows is a full stop.
            ("where did he go?", ["\"Where did he go?\""]), ("iPhone cases are slippery.", ["\"iPhone cases are slippery.\""]), ("I was about to-", ["\"I was about to...\""]), ("all right,", ["\"All right.\""]),
            // A try that is said again at once goes.
            ("We- we found it.", ["\"We found it.\""]), ("I want the- I want the red one.", ["\"I want the red one.\""]), ("The- The red one is here.", ["\"The red one is here.\""]),
            // Somebody else cuts in. "I" has a capital wherever it stands.
            ("I was gonna put the- Who wants a drink?", ["\"I was gonna put the...\"", "\"Who wants a drink?\""]), ("I was gonna- I'm going home.", ["\"I was gonna- I'm going home.\""]),
            // Or a full stop is missing. A capital of a name or of short forms begins no sentence.
            ("It's great The butt is mine.", ["\"It's great\"", "\"The butt is mine.\""]), ("She works in IT now.", ["\"She works in IT now.\""]), ("The Galaxy A series is fine.", ["\"The Galaxy A series is fine.\""]), ("We live in Miami now.", ["\"We live in Miami now.\""]),
            // Nothing is said in these. A question of one syllable is one, and so is an answer.
            ("uh, um.", []), ("Okay.", []), ("Uh, okay, okay.", []), ("Thank you.", []), ("The.", []), ("It's-", []), ("This?", ["\"This?\""]), ("IT.", ["\"IT.\""]), ("Hm?", ["\"Hm?\""]), ("Okay?", ["\"Okay?\""]), ("Yes.", ["\"Yes.\""]), ("Okay, yes.", ["\"Okay, yes.\""]),
            // What a program hears in a language with letters of its own is taken as it is.
            ("Où est la gare ?", ["\"Où est la gare?\""]),
        ] {
            let made = quiet(heard).map(\.text)
            expect(made == wanted, "\(heard) became \(made), not \(wanted)")
        }
        // A quick reply with a real pause gets more reading time. Where the next speaker
        // starts straight away, it should not stay over their line.
        let quick = quiet("No!", seconds: 0.17)
        expect(quick.count == 1 && quick[0].end - quick[0].first == 54, "a short reply in a pause: \(quick)")
        let voices = sound(12, [(0, 3, -20), (6, 6.2, -46), (6.45, 10, -20)])
        let short = said("Right!", from: 6, to: 6.2) + said("I can take it.", from: 6.45, to: 10)
        let together = EditCaptions.captions(for: [EditPiece(recording: 0, first: 0, end: 720, phrases: [])], phrases: [], sounds: [0: voices], words: [0: short], fps: fps)
        expect(together.count == 1 && together[0].end <= Int(6.45 * fps), "no extension over the loud speaker: \(together)")
        // A word that gets a tone is not spelled out, and in the teaser the F-word is one of them.
        let swear = String("shpxvat".unicodeScalars.map { Character(UnicodeScalar(($0.value - 97 + 13) % 26 + 97)!) })
        expect(quiet("That is \(swear) cold.").first?.text.contains(swear) == true, "swearing in the video stays")
        let hidden = quiet("That is \(swear) cold.", opening: true).first?.text ?? ""
        expect(!hidden.contains(swear) && hidden.contains("f*****g"), "swearing in the teaser: \(hidden)")
        // A long line is divided, and each part is there while it is said.
        let long = quiet("If we walk down to the harbor first and eat there, we can still catch the last boat back.", seconds: 5)
        expect(long.count >= 2 && zip(long, long.dropFirst()).allSatisfy { $0.end <= $1.first }, "a long line: \(long)")
        // The first word of a sentence that a cut takes away says nothing. Two do, and so does one that nothing follows.
        for (heard, end, wanted) in [(said("Can we go home now?", from: 6, to: 8), 6.4, []), (said("Can we go home now?", from: 6, to: 8), 6.8, ["\"Can we\""]), (said("Well? We go home now.", from: 6, to: 8), 6.4, ["\"Well?\""]),
                                     (said("Water", from: 6, to: 6.4) + said("is all we have.", from: 7.5, to: 10), 7, ["\"Water\""])] as [([SpokenWord], Double, [String])] {
            let room = sound(20, [(1, 4, -20), (6, 10, -46), (12, 15, -20)]), words = said("This one is loud enough.", from: 1, to: 4) + heard + said("And so is this one.", from: 12, to: 15)
            let made = EditCaptions.captions(for: [EditPiece(recording: 0, first: 30, end: Int(end * fps), phrases: [1])], phrases: [], sounds: [0: room], words: [0: words], fps: fps).map(\.text)
            expect(made == wanted, "\(heard.map(\.text)) up to \(end): \(made), not \(wanted)")
        }
        // A silent room makes no captions, whatever a program claims to have heard there.
        let room = sound(20, [(1, 4, -20)]), words = said("Loud and clear.", from: 1, to: 4) + said("Nobody said this.", from: 10, to: 11)
        let piece = EditPiece(recording: 0, first: 0, end: 1200, phrases: [1])
        expect(EditCaptions.captions(for: [piece], phrases: [], sounds: [0: room], words: [0: words], fps: fps).isEmpty, "words made up in silence")
        // A piece without a recording that was heard, and a rate of nothing.
        expect(EditCaptions.captions(for: [piece], phrases: [], sounds: [:], words: [0: words], fps: fps).isEmpty, "a recording nobody listened to")
        expect(EditCaptions.captions(for: [piece], phrases: [], sounds: [0: room], words: [0: words], fps: 0).isEmpty, "no frame rate")
    }

    /// Captions never leave their piece, never overlap in it and can be read, wherever the blade fell.
    static func random() {
        var dice = Dice(state: 41)
        let vocabulary = ["so", "we", "went", "over", "there,", "uh", "and", "he's", "like,", "no", "way.", "What?", "I-", "I", "mean", "3,500", "dollars!", "okay", "&", "extraordinarily", "right?", "…", "look"]
        for round in 0..<600 {
            let rate = [23.976, 25, 29.97, 50, 59.94, 60].randomElement(using: &dice)!
            var words = [SpokenWord](), at = Double.random(in: 0...1, using: &dice), lines = [(start: Double, end: Double, level: Float)]()
            while at < 28 {
                let start = at
                for _ in 0..<Int.random(in: 1...14, using: &dice) {
                    let length = Double.random(in: 0.05...0.6, using: &dice)
                    words.append(SpokenWord(text: vocabulary.randomElement(using: &dice)!, start: at, end: at + length))
                    at += length + (Int.random(in: 0..<6, using: &dice) == 0 ? Double.random(in: 0...0.4, using: &dice) : 0)
                }
                lines.append((start, at, [-20, -44, -48, -52].randomElement(using: &dice)!))
                at += Double.random(in: 0.1...2.5, using: &dice)
            }
            let room = sound(32, lines + [(30, 31, -20)])
            var pieces = [EditPiece](), frame = 0
            while frame < Int(30 * rate) {
                let length = Int.random(in: 6...Int(6 * rate), using: &dice)
                pieces.append(EditPiece(recording: 0, first: frame, end: frame + length, isOn: Bool.random(using: &dice), phrases: []))
                frame += length + Int.random(in: 0...Int(rate), using: &dice)
            }
            let made = EditCaptions.captions(for: pieces, phrases: [], sounds: [0: room], words: [0: words], fps: rate)
            for (index, caption) in made.enumerated() {
                let piece = pieces[caption.piece], together = made.filter { $0.piece == caption.piece }.count
                expect(caption.first >= piece.first && caption.end <= piece.end && caption.end > caption.first, "round \(round): \(caption) leaves \(piece.first)-\(piece.end)")
                let least = min(0.4, Double(piece.frames) / rate / Double(together))
                expect(Double(caption.end - caption.first) / rate >= least - 1.01 / rate, "round \(round): \(caption) is there for \(caption.end - caption.first) frames")
                if index > 0, made[index - 1].piece == caption.piece { expect(made[index - 1].end <= caption.first, "round \(round): \(made[index - 1]) and \(caption) overlap") }
                expect(caption.text.hasPrefix("\"") && caption.text.hasSuffix("\"") && caption.text.count > 2, "round \(round): \(caption.text)")
            }
        }
    }

    // MARK: The title in the project file

    static func titles() {
        func read(_ text: String) -> XMLElement? {
            let document = try? XMLDocument(xmlString: "<spine>\(text)</spine>", options: [])
            return document?.rootElement()?.elements(forName: "title").first
        }
        let caption = EditCaption(piece: 0, first: 0, end: 60, text: "\"Salt & <pepper>\"")
        let shown = read(EditCaptions.title(caption, id: 3, look: .init(CaptionStyle()), offset: "5s", start: "3600s", duration: "1s", isOn: true))
        expect(shown?.attribute(forName: "lane")?.stringValue == "1" && shown?.attribute(forName: "enabled") == nil && shown?.attribute(forName: "offset")?.stringValue == "5s", "a caption: \(String(describing: shown))")
        expect(shown?.elements(forName: "text").first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == caption.text, "its words: \(String(describing: shown?.elements(forName: "text").first?.stringValue))")
        let hidden = read(EditCaptions.title(caption, id: 4, look: .init(CaptionStyle(font: "NoSuchFont-Bold", size: 150)), offset: "5s", start: "3600s", duration: "1s", isOn: false))
        expect(hidden?.attribute(forName: "enabled")?.stringValue == "0", "a caption on what is switched off")
        let look = hidden?.elements(forName: "text-style-def").first?.elements(forName: "text-style").first
        expect(look?.attribute(forName: "fontSize")?.stringValue == "231.25" && look?.attribute(forName: "font")?.stringValue != "NoSuchFont-Bold", "one and a half times the size, and a font that is there: \(String(describing: look))")
        let wide = EditCaption(piece: 0, first: 0, end: 60, text: "\"One more window, one more window.\"")
        let balanced = read(EditCaptions.title(wide, id: 8, look: .init(CaptionStyle(font: "Menlo-Bold", size: 115)), offset: "0s", start: "3600s", duration: "1s", isOn: true))
        let styled = balanced?.elements(forName: "text").first?.elements(forName: "text-style").first
        expect(styled?.stringValue == "\"One more window,\none more window.\"", "FCPXML retains the paragraph break")
        expect(balanced?.attribute(forName: "name")?.stringValue == wide.text + " - SF Outline", "the name stays on one line")
        let type = balanced?.elements(forName: "text-style-def").first?.elements(forName: "text-style").first
        let gap = balanced?.elements(forName: "param").first { $0.attribute(forName: "name")?.stringValue == "Line Spacing" }
        expect(type?.attribute(forName: "lineSpacing")?.stringValue == "6" && gap?.attribute(forName: "value")?.stringValue == "6", "both spacing values leave room for the outline")
        // In a storyline a title has no lane, and it can be moved. What moves it comes after its text styles: Final Cut refuses
        // a file where the order is another.
        let placed = read(EditCaptions.title(caption, id: 5, look: .init(CaptionStyle()), lane: nil, place: ("-58.7 98.2", "1.33 1.33"), offset: "0s", start: "3600s", duration: "1s", isOn: true))
        expect(placed?.attribute(forName: "lane") == nil, "no lane in a storyline")
        expect(placed?.elements(forName: "adjust-transform").count == 1 && placed?.children?.last?.name == "adjust-transform" && (placed?.children?.last as? XMLElement)?.attribute(forName: "position")?.stringValue == "-58.7 98.2", "its place: \(String(describing: placed?.children?.last))")
    }

    // MARK: The rules on this Mac

    static func rules(_ file: URL) throws {
        let model = try Data(contentsOf: file), learned = try EditModel.Learned(model)
        expect(learned.rows.count == 80 && learned.features.count == 10 && (0.2...0.8).contains(learned.keep), "the file: \(learned.rows.count) rows, \(learned.features)")

        // A line that is said until it is right: only the last time stays. The one after it was said once.
        let takes = [("The battery in this one lasts for two whole", 3.0), ("The battery in this one lasts for two whole-", 3.0), ("The battery in this one lasts for two whole days and a half.", 4.5), ("I did not expect that from a phone this thin.", 3.5)]
        var words = [SpokenWord](), lines = [(start: Double, end: Double, level: Float)](), at = 1.0
        for (text, seconds) in takes { words += said(text, from: at, to: at + seconds); lines.append((at, at + seconds, -20)); at += seconds + 1.6 }
        let room = sound(at + 2, lines), phrases = EditPhrase.phrases(of: room, words: words, recording: 0, from: 1)
        let recordings = [EditTranscript.Recording(name: "A", seconds: at + 2)]
        expect(phrases.count == 4, "four phrases: \(phrases.count)")
        let decision = try EditModel.decision(phrases, recordings: recordings, model: model)
        expect(decision.keep == [3, 4], "the last take and the line after it: \(decision.keep.sorted())")
        let second = try EditModel.decision(phrases, recordings: recordings, model: model)
        expect(second == decision, "the same footage is decided the same way")

        // Every measure the file asks about is taken, for wordless sounds too.
        var silent = phrases[1]
        silent.words = []
        let measures = EditModel.measures([phrases[0], silent, phrases[2]], recordings: recordings)
        for measure in measures { for name in learned.features { expect(measure[name].map(\.isFinite) == true, "\(name) is missing") } }
        let likely = try learned.likelihoods(measures)
        expect(likely.count == 3 && likely.allSatisfy((0...1).contains), "likelihoods are between 0 and 1: \(likely)")

        // What breaks off goes with what it leads into, a sentence in three parts as a whole. After a long pause it counts by itself.
        func line(_ id: Int, _ text: String, _ start: Double) -> EditPhrase {
            EditPhrase(id: id, recording: 0, stretch: EditStretch(start: start, end: start + 1), words: said(text, from: start, to: start + 1), before: 0.5, after: 0.5, level: -8, peak: -2)
        }
        let broken = [line(1, "And if you-", 0), line(2, "turn it around then-", 1.5), line(3, "there is nothing.", 3), line(4, "Well-", 12), line(5, "It works.", 30)]
        expect(EditModel.mended([true, true, false, true, false], broken) == [false, false, false, true, false], "a broken-off line: \(EditModel.mended([true, true, false, true, false], broken))")
        expect(EditModel.mended([true, true, true, false, true], broken) == [true, true, true, false, true], "a sentence that stays whole")
        // A "so" by itself is nothing.
        let lone = [line(1, "That was it.", 0), line(2, "So", 1.5), line(3, "Next one.", 3)]
        expect(EditModel.mended([false, true, false], lone) == [false, false, false] && EditModel.mended([true, true, false], lone) == [true, true, false], "a lone word")

        // A damaged file says that the app is damaged, and does not crash.
        for text in ["", "{}", "{\"features\":[\"len\"],\"keep\":0.5,\"start\":0,\"trees\":[[0,1]]}", "{\"features\":[\"len\"],\"keep\":0.5,\"start\":0,\"trees\":[[7,1,-1,0,-1,0]]}", "{\"features\":[\"nothing\"],\"keep\":0.5,\"start\":0,\"trees\":[[0,1,-1,0,-1,0]]}"] {
            do { _ = try EditModel.decision(phrases, recordings: recordings, model: Data(text.utf8)); expect(false, "a damaged file was taken: \(text)") } catch { expect(error.localizedDescription.contains("Reinstall"), "\(error.localizedDescription)") }
        }
        // Nothing to decide.
        let nothing = try EditModel.decision([], recordings: [], model: model)
        expect(nothing == EditDecision(), "no phrases")
    }
}
