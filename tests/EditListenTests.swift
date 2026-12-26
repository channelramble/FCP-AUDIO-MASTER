import AVFoundation

/// Checks for the way from a media file to numbered phrases: where something sounds, which words belong there, what Whisper is
/// asked and when its words are said, what is kept of a hearing, and films of every shape, made here. A small program takes
/// Whisper's place, and Apple's recognizer is not needed. Nothing is shown and nothing is played. It takes a quarter of a minute.
/// Run: tests/run.zsh phrases
///
/// The built program checks as much made-up footage as wanted with: --random <seed> <count>
@main struct EditListenTests {
    static var failures = 0
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("edit-listen-tests-\(UUID().uuidString)")

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    static func main() async throws {
        // The helper's own program holds the Whisper server on a leash. Here this program does.
        Leash.runIfAsked()
        let arguments = CommandLine.arguments
        if arguments.count == 4, arguments[1] == "--random", let seed = UInt64(arguments[2]), let count = Int(arguments[3]) {
            random(seed: seed, count: count)
        } else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            Transcriber.folder = folder.appendingPathComponent("sound")
            try FileManager.default.createDirectory(at: Transcriber.folder, withIntermediateDirectories: true)
            sound()
            phrases()
            parts()
            noise()
            random(seed: 1, count: 1500)
            windows()
            times()
            gaps()
            speed()
            try cache()
            try await films()
            try await listening()
            try FileManager.default.removeItem(at: folder)
        }
        print(failures == 0 ? "All checks of sound and phrases passed." : "\(failures) checks of sound and phrases failed.")
        exit(failures == 0 ? 0 : 1)
    }

    /// Random numbers that come out the same in every run.
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            let once = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9, twice = (once ^ (once >> 27)) &* 0x94D0_49BB_1331_11EB
            return twice ^ (twice >> 31)
        }
        mutating func between(_ low: Double, _ high: Double) -> Double { low < high ? Double.random(in: low...high, using: &self) : low }
        /// True so many times in a hundred.
        mutating func percent(_ share: Double) -> Bool { between(0, 100) < share }
    }

    // MARK: Made-up recordings

    /// A room at -60 dB, and lines in it at the loudness given.
    static func room(_ seconds: Double, _ lines: [(start: Double, end: Double, level: Float)], quiet: Float = -60) -> EditSound {
        var levels = [Float](repeating: quiet, count: Int((seconds * 100).rounded()))
        for line in lines { for index in Int((line.start * 100).rounded())..<min(levels.count, Int((line.end * 100).rounded())) { levels[index] = line.level } }
        return EditSound(levels: levels)
    }

    /// A line as words of equal length, one right after the other.
    static func said(_ text: String, from start: Double, to end: Double) -> [SpokenWord] {
        let words = text.split(separator: " ").map(String.init), length = (end - start) / Double(max(1, words.count))
        return words.enumerated().map { SpokenWord(text: $0.element, start: start + Double($0.offset) * length, end: start + Double($0.offset + 1) * length) }
    }

    /// Phrases for reading: "1.00-4.00 the words".
    static func shown(_ phrases: [EditPhrase]) -> [String] { phrases.map { String(format: "%.2f-%.2f ", $0.stretch.start, $0.stretch.end) + $0.text } }
    static func times(_ words: [SpokenWord]) -> [String] { words.map { String(format: "%@ %.2f-%.2f", $0.text, $0.start, $0.end) } }
    static func near(_ a: Double, _ b: Double, _ within: Double = 0.011) -> Bool { abs(a - b) <= within }
    /// What is in a folder.
    static func names(in folder: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }

    // MARK: Sound

    static func sound() {
        // The line between sound and silence lies halfway, never more than 24 dB under the voice and at least 8 dB over the quiet.
        for (quiet, voice, line) in [(-60, -20, -40), (-90, -20, -44), (-50, -40, -42)] as [(Float, Float, Float)] {
            let made = room(20, [(2, 5, voice), (8, 9, voice)], quiet: quiet)
            expect(made.quiet == quiet && made.voice == voice && made.threshold == line, "a room at \(quiet) and a voice at \(voice): the line is at \(made.threshold), not \(line)")
            expect(made.runs() == [EditStretch(start: 2, end: 5), EditStretch(start: 8, end: 9)], "and the voice is what sounds: \(made.runs())")
        }
        // A pause of less than three tenths of a second does not divide a line, and a click is not a sound.
        let close = room(10, [(1, 2, -20), (2.29, 3, -20), (3.3, 4, -20), (6, 6.03, -20), (8, 8.04, -20)])
        expect(close.runs() == [EditStretch(start: 1, end: 3), EditStretch(start: 3.3, end: 4), EditStretch(start: 8, end: 8.04)], "short pauses and clicks: \(close.runs())")
        // The sound of a film can begin after its picture. Nothing at all is not the quiet of a room.
        let late = EditSound(levels: [Float](repeating: -100, count: 200) + room(3, [(1, 2, -20)]).levels)
        expect(late.quiet == -60 && late.runs() == [EditStretch(start: 3, end: 4)], "sound that begins late: quiet \(late.quiet), \(late.runs())")
        // Nothing here divides into sound and silence.
        for (what, levels) in [("a tone from end to end", [Float](repeating: -20, count: 1000)), ("nothing at all", [Float](repeating: -100, count: 1000)), ("no levels", [])] {
            let made = EditSound(levels: levels), words = said("Somebody made this up.", from: 0, to: 0.1)
            expect(made.runs().isEmpty && made.faint(words, beside: []).isEmpty && made.settled(words) == words && EditPhrase.phrases(of: made, words: words, recording: 0, from: 1).isEmpty, "\(what): \(made.runs())")
        }
        let short = EditPhrase.phrases(of: EditSound(levels: [Float](repeating: -20, count: 10)), words: said("Hey", from: 0, to: 0.3), recording: 0, from: 1)
        expect(shown(short) == ["0.00-0.10 Hey"], "a recording of a tenth of a second: \(shown(short))")
    }

    // MARK: Phrases

    static func phrases() {
        // A phrase is a run of sound. Its words are those said there, placed a little loosely, as recognizers do.
        let talk = room(20, [(1, 4, -20), (6, 8, -24), (12, 15, -20)])
        var words = said("This is the first line.", from: 0.9, to: 4.1) + said("Second one.", from: 6.3, to: 8.4) + said("The end, or so.", from: 12, to: 14.8)
        var made = EditPhrase.phrases(of: talk, words: words, recording: 3, from: 41)
        expect(shown(made) == ["1.00-4.00 This is the first line.", "6.00-8.00 Second one.", "12.00-15.00 The end, or so."], "three lines: \(shown(made))")
        expect(made.map(\.id) == [41, 42, 43] && made.allSatisfy { $0.recording == 3 }, "numbered from 41 on: \(made.map(\.id))")
        expect(made.map(\.before) == [1, 2, 4] && made.map(\.after) == [2, 4, 5], "the pauses: \(made.map(\.before)), \(made.map(\.after))")
        expect(made.map(\.level) == [0, -4, 0] && made.allSatisfy { !$0.isQuiet && !$0.isSilent }, "the loudness against the voice: \(made.map(\.level))")

        // The last word before a pause often gets the whole pause as well, and now and then the first one after it does.
        for (what, start, end, line) in [("over the pause after it", 3.6, 5.95, 0), ("over the pause before it", 8.2, 12.5, 2), ("over a line in between and into the next", 5.0, 9.0, 1)] {
            let drawn = talk.settled([SpokenWord(text: "fine", start: start, end: end)])
            made = EditPhrase.phrases(of: talk, words: drawn, recording: 0, from: 1)
            expect(made.indices.allSatisfy { made[$0].text == ($0 == line ? "fine" : "") }, "a word drawn out \(what): \(times(drawn)), \(shown(made))")
        }
        let brief = room(20, [(1, 4, -20), (6, 6.5, -20), (12, 15, -20)])
        made = EditPhrase.phrases(of: brief, words: brief.settled([SpokenWord(text: "fine", start: 5, end: 11.5)]), recording: 0, from: 1)
        expect(made.map(\.text) == ["", "fine", ""], "a word drawn out over a short line: \(shown(made))")
        // Words are placed a little loosely, by half a second at most. What lies further from any sound was made up there, also
        // where the silence goes up and down a little.
        let fan = EditSound(levels: talk.levels.enumerated().map { $0.offset / 7 % 2 == 0 ? $0.element : $0.element + 3.5 })
        for sound in [talk, fan] {
            for (start, end, texts) in [(4.3, 4.5, ["fine", "", ""]), (5.5, 5.7, ["", "fine", ""]), (4.5, 4.7, ["", "", ""]), (9.3, 10.6, ["", "", ""]), (4.6, 5.2, ["", "", ""])] {
                made = EditPhrase.phrases(of: sound, words: sound.settled([SpokenWord(text: "fine", start: start, end: end)]), recording: 0, from: 1)
                expect(made.map(\.text) == texts, "a word at \(start): \(shown(made))")
            }
        }

        // A friend across the room, too quiet for the recording's own measure, has a line of their own.
        let friends = room(20, [(1, 4, -20), (6, 8, -47), (12, 15, -20)])
        words = said("Are you coming with us?", from: 1, to: 4) + said("In a minute, okay?", from: 6, to: 8) + said("We can wait.", from: 12, to: 15)
        made = EditPhrase.phrases(of: friends, words: friends.settled(words), recording: 0, from: 1)
        expect(shown(made) == ["1.00-4.00 Are you coming with us?", "6.00-8.00 In a minute, okay?", "12.00-15.00 We can wait."] && made.map(\.isQuiet) == [false, true, false] && made.map(\.level) == [0, -27, 0], "a quiet line: \(shown(made)), \(made.map(\.level))")
    }

    // MARK: Only parts of a file

    static func parts() {
        let talk = room(30, [(1, 4, -20), (6, 9, -20), (20, 23, -20)]), whole = [EditStretch(start: 0, end: 30)]
        let words = said("one two three", from: 1, to: 4) + said("four five six", from: 6, to: 9) + said("seven eight nine", from: 20, to: 23)
        func cut(_ parts: [(Double, Double)], of sound: EditSound = talk, _ words: [SpokenWord] = words) -> [EditPhrase] {
            EditPhrase.phrases(of: sound, words: sound.settled(words), recording: 0, within: parts.map { EditStretch(start: $0.0, end: $0.1) }, from: 1)
        }
        let all = EditPhrase.phrases(of: talk, words: words, recording: 0, within: whole, from: 1)
        expect(all == EditPhrase.phrases(of: talk, words: words, recording: 0, from: 1), "a file that is in the project whole")
        // The blade falls in the middle of "five", or right behind it, and nothing is thrown away: it is all one.
        for blade in [7.5, 8.0, 6.0, 5.0, 9.0] { expect(cut([(0, blade), (blade, 30)]) == all, "touching parts, parted at \(blade): \(shown(cut([(0, blade), (blade, 30)])))") }
        // What is behind the blade is not in the project, and neither are its words.
        let first = cut([(0, 7.4)])
        expect(shown(first) == ["1.00-4.00 one two three", "6.00-7.40 four"] || shown(first) == ["1.00-4.00 one two three", "6.00-7.40 four five"], "a part that ends in the middle of a word: \(shown(first))")
        expect(near(first.last?.after ?? 9, 0) && near(first[0].before, 1), "the pauses end where the part does: \(first.map(\.before)), \(first.map(\.after))")
        let second = cut([(8.05, 21)])
        expect(shown(second) == ["8.05-9.00 six", "20.00-21.00 seven"] && near(second[0].before, 0) && near(second[1].after, 0), "a part that begins and ends inside a line: \(shown(second)), \(second.map(\.before))")
        // A piece out of the middle of a line: both sides of it stay, each with its own words.
        let gap = cut([(0, 7.0), (8.0, 30)])
        expect(shown(gap) == ["1.00-4.00 one two three", "6.00-7.00 four", "8.00-9.00 six", "20.00-23.00 seven eight nine"], "a word cut out of a line: \(shown(gap))")
        expect(cut([(10, 19)]).isEmpty && cut([]).isEmpty, "parts with nothing in them")
        expect(shown(cut([(3.98, 6.02)])).isEmpty, "two hundredths of a second of a line are not one")
        // A quiet line across the edge of a part.
        let friends = room(30, [(1, 4, -20), (10, 14, -47), (20, 23, -20)]), low = said("one two three", from: 1, to: 4) + said("four five six seven", from: 10, to: 14) + said("eight nine", from: 20, to: 23)
        for (what, parts, wanted) in [("its beginning", [(0, 12)], ["1.00-4.00 one two three", "10.00-12.00 four five"]), ("its end", [(12, 30)], ["12.00-14.00 six seven", "20.00-23.00 eight nine"]),
                                      ("all but its middle", [(0, 11), (13, 15)], ["1.00-4.00 one two three", "10.00-11.00 four", "13.00-14.00 seven"]), ("neither side", [(0, 9), (15, 19)], ["1.00-4.00 one two three"])] as [(String, [(Double, Double)], [String])] {
            expect(shown(cut(parts, of: friends, low)) == wanted, "a quiet line of which \(what) is in the project: \(shown(cut(parts, of: friends, low)))")
        }
    }

    // MARK: Places without a pause

    static func noise() {
        // A street: one run of sound for a minute. It is cut at the ends of the sentences, and where nobody talks for long, the
        // noise is parted from them, or an "Okay." would keep a minute of engine.
        let street = room(62, [(1, 61, -30)]), text = "We walked down to the harbor and it was closed. So we went back up again, and found this place. "
        let words = said(text + text, from: 2, to: 20) + said("Okay.", from: 21, to: 21.4) + said("Look at that.", from: 45, to: 46.5)
        let made = EditPhrase.phrases(of: street, words: words, recording: 0, from: 1)
        expect(made.flatMap(\.words) == words, "every word once and in order: \(shown(made))")
        expect(made.first?.stretch.start == 1 && made.last?.stretch.end == 61 && zip(made, made.dropFirst()).allSatisfy { $0.stretch.end == $1.stretch.start && $0.after == 0 && $1.before == 0 }, "and nothing of the street is lost: \(shown(made))")
        expect(made.filter { !$0.isSilent }.allSatisfy { $0.stretch.length < 11 }, "no line is longer than eleven seconds: \(shown(made))")
        let empty = made.filter(\.isSilent).map(\.stretch)
        expect(empty.count == 2 && empty.allSatisfy { stretch in !words.contains { stretch.shared(with: EditStretch(start: $0.start, end: $0.end)) > 0.05 } } && empty.reduce(0) { $0 + $1.length } > 34, "the noise where nobody talks stands by itself: \(empty)")
        // Somebody who never comes to a full stop is cut after ten seconds, where they stopped for the longest time.
        let chatter = said("and then we went and got the tent and the car was full and so we had to", from: 1, to: 7) + said(String(repeating: "walk and walk and ", count: 14), from: 7.6, to: 30.9)
        let walk = EditPhrase.phrases(of: room(32, [(1, 31, -30)]), words: chatter, recording: 0, from: 1)
        expect(walk.count == 4 && walk[0].stretch.end > 6.9 && walk[0].stretch.end < 7.7 && walk.allSatisfy { $0.stretch.length < 10.1 } && walk.flatMap(\.words) == chatter, "a talk without a full stop: \(shown(walk))")
        // Full stops of other languages end a sentence as well.
        let abroad = room(20, [(1, 19, -30)])
        for (lines, wanted) in [(["駅 は どこ です か 。", "すぐ そこ です 。", "ありがとう ございます 。"], [5, 3, 2]), (["स्टेशन कहाँ है?", "वह सामने है।", "बहुत बहुत धन्यवाद।"], [3, 3, 3]), (["اسٹیشن کہاں ہے؟", "وہ سامنے ہے۔", "بہت بہت شکریہ۔"], [3, 3, 3])] {
            let words = CaptionBuilder.tidy(zip(lines, [1.0, 6, 11]).flatMap { said($0, from: $1, to: $1 < 11 ? $1 + 5 : 19) }), made = EditPhrase.phrases(of: abroad, words: words, recording: 0, from: 1)
            expect(made.map(\.words.count) == wanted, "sentences in another language: \(shown(made))")
        }
        // Hands at work before a line and after it. At the desk two seconds of that are no part of the line, with friends five.
        expect(EditPhrase.ends(.tech) == 2 && EditPhrase.ends(.vlog) == 5, "the noise a line may have at its ends")
        func desk(_ end: Double, _ words: [SpokenWord], ends: Double = 2) -> [EditPhrase] { EditPhrase.phrases(of: room(20, [(1, end, -30)]), words: words, recording: 0, ends: ends, from: 1) }
        func isParted(_ made: [EditPhrase], _ parts: [(Double, Double, String)]) -> Bool {
            made.count == parts.count && zip(made, parts).allSatisfy { near($0.stretch.start, $1.0, 0.65) && near($0.stretch.end, $1.1, 0.65) && $0.text == $1.2 }
        }
        let line = said("There we go, look.", from: 4, to: 6)
        for (what, end, words, wanted) in [
            ("on both sides", 10, line, [(1, 4, ""), (4, 6, "There we go, look."), (6, 10, "")]),
            ("before it only", 7.5, line, [(1, 4, ""), (4, 7.5, "There we go, look.")]),
            ("after it only", 10, said("There we go, look.", from: 2.5, to: 6), [(1, 6, "There we go, look."), (6, 10, "")]),
            // Recognizers draw a word out over it, the last one of a line as well as the first.
            ("under its last word", 10, said("Look at", from: 1, to: 2) + [SpokenWord(text: "this.", start: 2, end: 9.8)], [(1, 2.6, "Look at this."), (2.6, 10, "")]),
            ("under its first word", 10, [SpokenWord(text: "So", start: 1, end: 6)] + said("now it works again.", from: 6, to: 9.5), [(1, 5.4, ""), (5.4, 10, "So now it works again.")]),
        ] as [(String, Double, [SpokenWord], [(Double, Double, String)])] {
            let made = desk(end, words)
            expect(isParted(made, wanted), "noise \(what): \(shown(made))")
        }
        // A little less is a breath, and so is all of it with friends around. A long word by itself is a long word.
        for (what, end, words, ends) in [("less than two seconds", 7.9, said("There we go, look.", from: 2.9, to: 6), 2), ("with friends", 10, line, 5), ("one long word with a pause after it", 5.4, [SpokenWord(text: "So", start: 1, end: 3)] + said("it works.", from: 4, to: 5), 2)] as [(String, Double, [SpokenWord], Double)] {
            let made = desk(end, words, ends: ends)
            expect(made.count == 1 && made[0].words == words, "\(what): \(shown(made))")
        }
        // A breath of four seconds in a loud place still belongs to the line.
        let breath = room(20, [(1, 15, -30)]), talk = said("Hold on for a moment", from: 1, to: 5) + said("while I open this.", from: 9, to: 14)
        expect(!EditPhrase.phrases(of: breath, words: talk, recording: 0, from: 1).contains(where: \.isSilent), "four seconds without a word: \(shown(EditPhrase.phrases(of: breath, words: talk, recording: 0, from: 1)))")
    }

    // MARK: Made-up footage against the rules

    /// Something like a recording, with the words a recognizer would give for it: loud and quiet lines, knocks, streets, words
    /// drawn out over a silence in both directions, words where nothing sounds, and often only parts of it in the project.
    struct Footage {
        var levels: [Float], words = [SpokenWord](), within: [EditStretch]?
        /// How much noise a line may have at its ends.
        var ends = EditPhrase.wordless

        init(_ dice: inout Dice) {
            let seconds = dice.percent(10) ? dice.between(0.05, 1) : dice.between(2, 60), quiet = dice.between(-75, -45), voice = quiet + dice.between(6, 50)
            levels = (0..<max(1, Int(seconds * 100))).map { _ in Float(quiet + dice.between(-2, 2)) }
            if dice.percent(20) { for index in 0..<min(levels.count, Int(dice.between(0, 100))) { levels[index] = -100 } }
            if dice.percent(15) { for index in levels.indices { levels[index] = Float(voice - dice.between(4, 9)) } }
            func fill(_ start: Double, _ length: Double, _ level: Double, _ dice: inout Dice) {
                for index in Int(start * 100)..<max(Int(start * 100), min(levels.count, Int((start + length) * 100))) where dice.percent(90) { levels[index] = Float(level + dice.between(-6, 3)) }
            }
            var at = dice.between(0, 1)
            while at < seconds {
                let kind = dice.between(0, 100)
                if kind < 75 {
                    let level = dice.percent(75) ? voice : quiet + dice.between(2, max(3, (voice - quiet) / 2))
                    for _ in 0..<Int(dice.between(1, 14)) {
                        let length = dice.between(0.06, 0.5)
                        guard at + length < seconds else { break }
                        fill(at, length, level, &dice)
                        words.append(SpokenWord(text: "w\(words.count)" + (dice.percent(15) ? "." : ""), start: max(0, at + dice.between(-0.12, 0.12)), end: at + length + dice.between(-0.05, 0.12)))
                        at += length + (dice.percent(10) ? dice.between(0.1, 0.5) : dice.between(0, 0.05))
                    }
                } else if kind < 90 {
                    let length = dice.between(0.02, 0.4)
                    fill(at, length, voice, &dice)
                    at += length
                } else if kind < 95 { words.append(SpokenWord(text: "w\(words.count)", start: at, end: at + dice.between(0.05, 2))) }
                at += dice.percent(30) ? dice.between(0.02, 0.35) : dice.between(0.3, 4)
            }
            for index in words.indices where dice.percent(12) {
                if dice.percent(60) { words[index].end = index + 1 < words.count ? words[index + 1].start : words[index].end + dice.between(0, 5) } else { words[index].start = index > 0 ? words[index - 1].end : max(0, words[index].start - dice.between(0, 5)) }
            }
            // One after the other, as a recognizer gives them.
            for index in words.indices {
                if index > 0 { words[index].start = max(words[index].start, words[index - 1].start + 0.02) }
                words[index].end = max(words[index].end, words[index].start + 0.02)
                if index > 0 { words[index - 1].end = min(words[index - 1].end, words[index].start) }
            }
            if dice.percent(50) { ends = EditPhrase.ends(.tech) }
            guard dice.percent(60) else { return }
            var parts = [EditStretch](), start = dice.percent(40) ? 0 : dice.between(0, seconds / 2)
            while start < seconds, parts.count < 12 {
                parts.append(EditStretch(start: start, end: min(seconds + (dice.percent(10) ? 0.5 : 0), start + dice.between(0.03, 15))))
                start = parts[parts.count - 1].end + (dice.percent(25) ? 0 : dice.percent(30) ? dice.between(0.01, 0.2) : dice.between(0, 8))
            }
            within = parts
        }
    }

    static func random(seed: UInt64, count: Int) {
        for round in 0..<count {
            var dice = Dice(state: seed &+ UInt64(round))
            let footage = Footage(&dice)
            guard let broken = broken(footage) else { continue }
            failures += 1
            print("FAILED with --random \(seed &+ UInt64(round)) 1: \(broken)")
            if failures > 20 { return }
        }
    }

    /// The first rule that the phrases of a recording break.
    static func broken(_ footage: Footage) -> String? {
        let sound = EditSound(levels: footage.levels), words = sound.settled(footage.words)
        func text(_ word: SpokenWord) -> String { String(format: "%@ %.3f-%.3f", word.text, word.start, word.end) }
        func text(_ phrase: EditPhrase) -> String { String(format: "#%d %.3f-%.3f ", phrase.id, phrase.stretch.start, phrase.stretch.end) + phrase.text }

        guard words.count == footage.words.count else { return "words are lost when their times are put right" }
        for (word, before) in zip(words, footage.words) where word.end <= word.start || word.start < before.start - 1e-9 || word.end > before.end + 1e-9 { return "\(text(before)) became \(text(word))" }
        for (word, next) in zip(words, words.dropFirst()) where next.start < word.start - 1e-9 { return "\(text(word)) comes after \(text(next))" }
        guard sound.settled(words) == words else { return "times that were put right are changed again" }

        let ends = footage.ends, made = EditPhrase.phrases(of: sound, words: words, recording: 3, within: footage.within, ends: ends, from: 7)
        // Parts that touch are one.
        let parts = (footage.within ?? [EditStretch(start: 0, end: sound.seconds + 60)]).reduce(into: [EditStretch]()) { parts, part in
            if let last = parts.last, part.start - last.end < 0.01 { parts[parts.count - 1].end = part.end } else { parts.append(part) }
        }
        for (index, phrase) in made.enumerated() {
            guard phrase.id == 7 + index, phrase.recording == 3 else { return "the numbers are not in a row at \(text(phrase))" }
            guard phrase.stretch.end - phrase.stretch.start > 0.02, phrase.stretch.end <= sound.seconds + 1e-6, phrase.level.isFinite, phrase.peak.isFinite else { return "no phrase at all: \(text(phrase))" }
            guard parts.contains(where: { phrase.stretch.start >= $0.start - 1e-6 && phrase.stretch.end <= $0.end + 1e-6 }) else { return "\(text(phrase)) is not in the project" }
            guard phrase.before >= 0, phrase.after >= 0 else { return "a pause before or after \(text(phrase)) is less than nothing" }
            if index > 0 {
                guard phrase.stretch.start >= made[index - 1].stretch.end - 1e-9 else { return "\(text(made[index - 1])) lies over \(text(phrase))" }
                guard abs(phrase.before - made[index - 1].after) < 1e-9 else { return "two pauses for one before \(text(phrase))" }
            }
            guard let first = phrase.words.first, let last = phrase.words.last else { continue }
            // Where a pause begins or ends, the line does too, and at most so much noise belongs to it.
            if phrase.stretch.length > min(8, ends) {
                guard phrase.before == 0 || min(first.start, phrase.stretch.end) - phrase.stretch.start < ends + 0.1 else { return "a long noise before \(text(phrase))" }
                guard phrase.after == 0 || phrase.stretch.end - max(last.end, phrase.stretch.start) < ends + 0.1 else { return "a long noise after \(text(phrase))" }
            }
            guard phrase.stretch.length > 8 else { continue }
            var end = phrase.stretch.start, longest = 0.0
            for word in phrase.words { longest = max(longest, word.start - end); end = max(end, word.end) }
            guard max(longest, phrase.stretch.end - end) < 5.7, phrase.stretch.length < 22 else { return "a long noise is kept by \(text(phrase))" }
        }
        // A word is in one phrase or in none. It is in none when nothing sounds near it, or when that is not in the project.
        let places = Dictionary(grouping: made.flatMap { phrase in phrase.words.map { ($0.text, phrase) } }, by: \.0)
        if let twice = places.first(where: { $0.value.count > 1 }) { return "\(twice.key) is in \(twice.value.count) phrases" }
        let runs = sound.runs()
        func away(_ moment: Double, _ stretch: EditStretch) -> Double { max(stretch.start - moment, moment - stretch.end, 0) }
        for word in words {
            let middle = (word.start + word.end) / 2, phrase = places[word.text]?.first?.1
            guard let run = runs.min(by: { away(middle, $0) < away(middle, $1) }), away(middle, run) < EditSound.reach else {
                if let phrase, away(middle, phrase.stretch) > 8 { return "\(text(word)) is far from \(text(phrase))" }
                continue
            }
            let place = min(max(middle, run.start), run.end)
            let apart = parts.map { EditStretch(start: max($0.start, run.start), end: min($0.end, run.end)) }.filter { $0.end - $0.start >= 0.04 - 1e-9 }.map { away(place, $0) }.min() ?? 99
            if let phrase, apart > 0.15 + 1e-9 { return "\(text(word)) is not in the project and shows in \(text(phrase))" }
            if phrase == nil, apart < 0.149 { return "\(text(word)) is lost, though it sounds" }
        }
        if footage.within == nil, EditPhrase.phrases(of: sound, words: words, recording: 3, within: [EditStretch(start: 0, end: sound.seconds)], ends: ends, from: 7) != made { return "a file asked for whole comes out differently" }
        return nil
    }

    // MARK: Windows

    static func windows() {
        var dice = Dice(state: 5)
        for round in 0..<600 {
            // Lines with pauses of every length between them, now and then a minute without one.
            var runs = [EditStretch](), words = [SpokenWord](), at = dice.between(0, 3)
            while at < 200 {
                let start = at, length = dice.percent(8) ? dice.between(5, 90) : dice.between(0.06, 6)
                while at < start + length - 0.1 { let end = min(start + length, at + dice.between(0.08, 0.6)); words.append(SpokenWord(text: "word", start: at, end: end)); at = end + (dice.percent(20) ? dice.between(0, 0.4) : 0) }
                runs.append(EditStretch(start: start, end: start + length))
                at = start + length + (dice.percent(10) ? 0 : dice.between(0.01, dice.percent(50) ? 0.8 : 6))
            }
            let length = (runs.last?.end ?? 0) + dice.between(0, 1), made = EditListener.windows(runs, words: words, length: length), all = made.flatMap { $0 }
            expect(made.allSatisfy { $0.reduce(0) { $0 + $1.length } <= 28.0001 }, "round \(round): a window is longer than Whisper hears")
            expect(all.allSatisfy { $0.start >= 0 && $0.end > $0.start && $0.end <= length } && zip(all, all.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-9 }, "round \(round): the windows are in order, and nothing is heard twice")
            let sounding = runs.reduce(0) { $0 + $1.length }, heard = runs.reduce(0) { sum, run in sum + all.reduce(0) { $0 + $1.shared(with: run) } }
            expect(near(sounding, heard, 1e-6), "round \(round): \(sounding) s sound and \(heard) s are heard")
            expect(all.reduce(0) { $0 + $1.length } < sounding + 1.41 * Double(runs.count), "round \(round): long silences are left out")
            let borders = made.flatMap { [$0[0].start, $0[$0.count - 1].end] }
            if let border = borders.first(where: { border in words.contains { $0.start < border - 1e-6 && $0.end > border + 1e-6 } }) { expect(false, "round \(round): the word at \(border) is cut in two") }
        }
        // Without a word to go by, a minute of noise is cut anywhere.
        let noise = EditListener.windows([EditStretch(start: 1, end: 70)], length: 71)
        expect(noise.count == 3 && noise.allSatisfy { $0.count == 1 && $0[0].length > 7 && $0[0].length <= 28 }, "a minute of noise: \(noise)")
        expect(EditListener.windows([], length: 10).isEmpty, "nothing to hear, nothing to ask")
        // What is read of a file: twenty seconds before each part of it, as one where the parts are near each other.
        func read(_ parts: [(Double, Double)]) -> [EditStretch] { EditListener.stretches(around: parts.map { EditStretch(start: $0.0, end: $0.1) }, before: 20) }
        func made(_ parts: [(Double, Double)]) -> [EditStretch] { parts.map { EditStretch(start: $0.0, end: $0.1) } }
        for (parts, wanted) in [([(0, 90)], [(0, 91)]), ([(39.5, 60)], [(0, 61)]), ([(100.7, 110)], [(80, 111)]), ([(100, 110), (145, 150)], [(80, 151)]), ([(100, 110), (300, 310)], [(80, 111), (280, 311)]), ([(300, 310), (100, 110)], [(80, 111), (280, 311)])] as [([(Double, Double)], [(Double, Double)])] {
            expect(read(parts) == made(wanted), "for \(parts) this is read: \(read(parts))")
        }
    }

    // MARK: The times of Whisper's words

    static func times() {
        let window = [EditStretch(start: 9.8, end: 14.2), EditStretch(start: 18, end: 22.2)], sounds = [EditStretch(start: 10, end: 14), EditStretch(start: 18.5, end: 19), EditStretch(start: 20, end: 22)]
        let apple = said("so today we are", from: 10.4, to: 12) + said("looking at the phones", from: 12.4, to: 14) + said("okay", from: 18.5, to: 19) + said("moving on", from: 20, to: 22)
        func timed(_ text: String, beside heard: [SpokenWord] = apple) -> [SpokenWord] { EditListener.timed(text.split(separator: " ").map(String.init), beside: heard, sounds: sounds, in: window) }
        // A word both heard is said when Apple heard it, also when the two write it a little differently.
        let same = timed("So today, we are looking at the phone. Okay! Moving on.")
        expect(same.count == 11 && zip(same, apple).allSatisfy { near($0.start, $1.start) && near($0.end, $1.end) }, "the same words: \(times(same))")
        // A try that broke off lies before the word it is said again with, and not in a silence.
        let again = timed("So- so- so today we are looking at the- at the phones. Okay, moving on.")
        expect(again.count == 15 && again[0].start >= 10 && near(again[3].end, 11.2) && near(again[12].start, 18.5) && again.allSatisfy { $0.end - $0.start > 0.08 }, "with its false starts: \(times(again))")
        // "Phone" is "phones", also where the word after it is another one, and what Apple did not hear gets what is left.
        let other = timed("the phone, correct", beside: said("the", from: 12, to: 12.2) + said("phones", from: 12.2, to: 13.4) + said("right", from: 13.4, to: 13.6))
        expect(other.count == 3 && near(other[1].start, 12.2) && near(other[1].end, 13.4) && other[2].start >= 13.39, "a word that both wrote a little differently: \(times(other))")
        // One that has a sound of its own, in which Apple heard no word, lies there, and not in the line after it.
        let tries = [EditStretch(start: 1, end: 1.5), EditStretch(start: 3, end: 3.4), EditStretch(start: 5, end: 7)], nice = said("it would be nice", from: 5, to: 7)
        for (text, wanted) in [("It would- it would be nice.", [1.0, 0, 5, 5.5, 6, 6.5]), ("It- it- it would be nice.", [1.0, 0, 5, 5.5, 6, 6.5]), ("It would be nice.", [5, 5.5, 6, 6.5])] as [(String, [Double])] {
            let made = EditListener.timed(text.split(separator: " ").map(String.init), beside: nice, sounds: tries, in: [EditStretch(start: 0.8, end: 7.2)])
            expect(made.count == wanted.count && zip(made, wanted).allSatisfy { $1 == 0 || near($0.start, $1) } && made.allSatisfy { $0.start >= 5 || $0.end <= 3.41 }, "“\(text)” \(times(made))")
        }
        // A sentence begins after the pause and ends before it. What still sounds of the word before, or already of the word after, is
        // too short for one more. Where nothing sounds at all, the word stands beside its own sentence.
        for (text, heard, sounds, number, from, to) in [
            ("All the packages. I was planning.", said("all the packages", from: 1, to: 3) + said("was planning", from: 8.4, to: 10), [EditStretch(start: 1, end: 3.15), EditStretch(start: 8, end: 10)], 3, 8.0, 8.4),
            ("All the packages I was planning.", said("all the packages", from: 1, to: 3) + said("was planning", from: 8.4, to: 10), [EditStretch(start: 1, end: 3.15), EditStretch(start: 8, end: 10)], 3, 3.0, 8.4),
            ("All the packages. I was planning.", said("all the packages", from: 1, to: 3) + said("was planning", from: 8.4, to: 10), [EditStretch(start: 1, end: 3.6), EditStretch(start: 8, end: 10)], 3, 3.0, 8.4),
            ("All the packages. I was planning.", said("all the packages", from: 1, to: 3) + said("was planning", from: 8, to: 10), [EditStretch(start: 1, end: 3), EditStretch(start: 8, end: 10)], 3, 7.88, 8.0),
            ("We found it. Okay, moving on.", said("we found", from: 1, to: 2.8) + said("okay moving on", from: 8.2, to: 10), [EditStretch(start: 1, end: 3.1), EditStretch(start: 8, end: 10)], 2, 2.8, 3.1),
            ("We found it. Okay, moving on.", said("we found", from: 1, to: 2.8) + said("okay moving on", from: 8, to: 10), [EditStretch(start: 1, end: 2.8), EditStretch(start: 8, end: 10)], 2, 2.8, 2.98),
        ] as [(String, [SpokenWord], [EditStretch], Int, Double, Double)] {
            let made = EditListener.timed(text.split(separator: " ").map(String.init), beside: heard, sounds: sounds, in: [EditStretch(start: 0.5, end: 10.5)])
            expect(made.count > number && near(made[number].start, from) && near(made[number].end, to), "“\(text)” with \(sounds.map { "\($0.start)-\($0.end)" }): \(times(made))")
        }
        // Without Apple the words share the sound by their length. The silence in between gets none.
        let alone = timed("So today we are looking at the phones. Okay, moving on.", beside: [])
        expect(alone.count == 11 && near(alone[0].start, 10) && near(alone[10].end, 22) && alone.allSatisfy { word in sounds.contains { word.start >= $0.start - 1e-6 && word.start <= $0.end } }, "without Apple's words: \(times(alone))")
        expect(timed("").isEmpty && EditListener.timed(["Hi."], beside: [], sounds: [], in: []).isEmpty, "nothing said, or no window")
        // Other alphabets are compared as well.
        for (theirs, ours) in [("오늘은 이 전화기를 봅니다", "오늘은 이 전화기를 봅니다."), ("сегодня мы смотрим телефон", "Сегодня мы смотрим телефоны."), ("आज हम यह फ़ोन देखेंगे", "आज, हम यह फ़ोन देखेंगे।"), ("été où ça", "Été, où ça ?")] {
            let heard = said(theirs, from: 10, to: 14), made = timed(ours, beside: heard)
            expect(zip(made, heard).allSatisfy { near($0.start, $1.start) }, "\(ours): \(times(made)), not \(times(heard))")
        }

        // Whatever the two make of it: every word is there, in order, in its window, and takes some time.
        var dice = Dice(state: 9)
        let vocabulary = ["so", "so-", "the", "phone", "phones.", "Okay,", "and", "extraordinarily", "it's", "3,500", "?", "no.", "전화기를", "ça", "&"]
        for round in 0..<3000 {
            var window = [EditStretch](), at = dice.between(0, 50)
            for _ in 0..<Int(dice.between(1, 6)) { let end = at + dice.between(0.05, 9); window.append(EditStretch(start: at, end: end)); at = end + dice.between(0, 20) }
            var sounds = [EditStretch](), heard = [SpokenWord](), place = window[0].start - 1
            while place < at { let end = place + dice.between(0.03, 4); sounds.append(EditStretch(start: place, end: end)); place = end + dice.between(0.05, 3) }
            place = window[0].start - 2
            if dice.percent(85) { while place < at { let end = place + dice.between(0, dice.percent(5) ? 6 : 0.6); heard.append(SpokenWord(text: vocabulary.randomElement(using: &dice)!, start: place, end: end)); place = end + (dice.percent(20) ? dice.between(0, 5) : 0) } }
            // Mostly what Apple heard, with words changed, left out and put in. Now and then a great many, or a single one.
            var texts = heard.compactMap { dice.percent(20) ? nil : dice.percent(15) ? vocabulary.randomElement(using: &dice)! : $0.text }
            if dice.percent(20) { texts = (0..<Int(dice.between(1, dice.percent(20) ? 600 : 30))).map { _ in vocabulary.randomElement(using: &dice)! } }
            let made = EditListener.timed(texts, beside: heard, sounds: sounds, in: window), low = window[0].start, high = window[window.count - 1].end
            expect(made.map(\.text) == texts, "round \(round): \(texts.count) words became \(made.count)")
            expect(made.allSatisfy { $0.end > $0.start && $0.start >= low - 1e-9 && $0.end <= high + 1e-9 }, "round \(round): a word is outside of \(low)-\(high), or takes no time: \(times(made.filter { $0.end <= $0.start || $0.start < low || $0.end > high }))")
            expect(zip(made, made.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-9 }, "round \(round): the words lie over each other")
            if failures > 20 { return }
        }
        // What Whisper made up, given how many words Apple heard there.
        for (text, heard, seconds, isMadeUp) in [("Thank you.", 0, 1.5, true), ("Thank you.", 2, 1.5, false), ("I don't know, man.", 0, 2, true), ("I don't know, man.", 4, 2, false), ("Let me say that again.", 0, 3, true),
                                                 ("Hold the door for me, please, would you?", 0, 0.5, true), ("Hold the door for me, please, would you?", 6, 1.1, false), ("Hold the door, please.", 0, 1.4, false), ("Okay, wait.", 0, 1.2, false),
                                                 ("Untertitel der Amara.org-Community", 0, 4, true), ("Sous-titrage ST' 501", 0, 4, true), ("Vielen Dank.", 0, 1.5, true), ("Vielen Dank.", 2, 1.5, false), ("Wo ist der Bahnhof?", 0, 2, false),
                                                 (String(repeating: "so ", count: 200), 40, 20, true), (String(repeating: "so ", count: 100), 40, 20, false)] as [(String, Int, Double, Bool)] {
            expect(EditListener.isMadeUp(text.split(separator: " ").map(String.init), beside: heard, in: seconds) == isMadeUp, "“\(text.prefix(40))” beside \(heard) words in \(seconds) s is \(isMadeUp ? "" : "not ")made up")
        }
    }

    // MARK: What Whisper passes over

    static func gaps() {
        /// The gaps as "Apple's words > Whisper's words".
        func gaps(_ texts: String, _ heard: String) -> [String] {
            let texts = texts.split(separator: " ").map(String.init), heard = said(heard, from: 0, to: 10)
            return EditListener.gaps(in: texts, beside: heard).map { heard[$0.heard].map(\.text).joined(separator: " ") + " > " + texts[$0.texts].joined(separator: " ") }
        }
        for (texts, heard, wanted) in [("So this is it. Okay, come in.", "so this is it where did you put the keys okay come in", ["where did you put the keys > "]),
                                       ("So this is it. Okay, come in.", "yeah right so this is it no way okay come in thank you", ["yeah right > ", "no way > ", "thank you > "]),
                                       // One word is what Whisper knows better, and so are three or four in the place of one or two.
                                       ("So this is it. Okay, come in.", "so uh this is it okay come in", []), ("This runs LineageOS now.", "this runs lydia and joe s now", []),
                                       ("So this is it. Um- okay, come in.", "so this is it where did you put the keys okay come in", ["where did you put the keys > Um-"]),
                                       ("So this is it. Um- I- I okay, come in.", "so this is it where did you put the keys okay come in", []),
                                       ("So this is it. Um- I- okay, come in.", "so this is it where did you put the keys okay come in", ["where did you put the keys > Um- I-"]),
                                       ("So this is it.", "so this is it", []), ("So this is it.", "", []), ("", "so this", ["so this > "]), ("", "", []),
                                       ("그래서 이게 다예요. 들어와요.", "그래서 이게 다예요 열쇠는 어디 두었어 들어와요", ["열쇠는 어디 두었어 > "])] as [(String, String, [String])] {
            expect(gaps(texts, heard) == wanted, "“\(texts)” beside “\(heard)”: \(gaps(texts, heard))")
        }
        /// The first gap filled with these words.
        func filled(_ texts: String, _ heard: String, _ words: String) -> String {
            let texts = texts.split(separator: " ").map(String.init), heard = said(heard, from: 0, to: 10)
            guard let gap = EditListener.gaps(in: texts, beside: heard).first else { return "no gap" }
            return EditListener.filled(texts, gap, with: words.split(separator: " ").map(String.init), heard: heard[gap.heard].map(\.text)).joined(separator: " ")
        }
        let keys = "so this is it where did you put the keys okay come in"
        for (heard, words, wanted) in [(keys, "Where did you put the keys?", "So this is it. Where did you put the keys? Okay, come in."),
                                       // The second try begins and ends a little further out.
                                       (keys, "is it? Where did you put the keys? Okay.", "So this is it. Where did you put the keys? Okay, come in."),
                                       (keys, "it. Where did you put the keys? Okay, come in", "So this is it. Where did you put the keys? Okay, come in."),
                                       // Said twice, and Apple heard that too.
                                       ("so this is it it is it is where are the keys okay come in", "It is, it is- where are the keys?", "So this is it. It is, it is- where are the keys? Okay, come in."),
                                       // All it heard is what stands there already. It stays, because it is all there is.
                                       (keys, "It.", "So this is it. It. Okay, come in."),
                                       // Between two sentences it is a sentence, also with Apple's words, which have no marks. One that breaks off stays that.
                                       (keys, "where did you put the keys", "So this is it. where did you put the keys. Okay, come in."), (keys, "Where are the keys,", "So this is it. Where are the keys. Okay, come in."),
                                       (keys, "Where did you put-", "So this is it. Where did you put- Okay, come in."), (keys, "They cost $20", "So this is it. They cost $20. Okay, come in.")] {
            expect(filled("So this is it. Okay, come in.", heard, words) == wanted, "“\(words)” in “\(heard)”: \(filled("So this is it. Okay, come in.", heard, words))")
        }
        expect(filled("So this is it, okay, come in.", keys, "where did you put the keys") == "So this is it, where did you put the keys okay, come in.", "in the middle of a sentence: \(filled("So this is it, okay, come in.", keys, "where did you put the keys"))")
        for (texts, heard, words, wanted) in [("Okay, come in.", "where are the keys okay come in", "where are the keys", "where are the keys. Okay, come in."), ("So this is it.", "so this is it where are the keys", "where are the keys", "So this is it. where are the keys.")] {
            expect(filled(texts, heard, words) == wanted, "at the edge of a window: \(filled(texts, heard, words))")
        }
        expect(filled("Um- okay, come in.", "where did you put the keys okay come in", "Where did you put the keys?") == "Where did you put the keys? okay, come in.", "in the place of what stood there: \(filled("Um- okay, come in.", "where did you put the keys okay come in", "Where did you put the keys?"))")
    }

    // MARK: Long shoots

    /// Three hours and forty thousand words. The limits are generous, because this program is not optimized. What takes a time
    /// that grows with the square of the length takes minutes here.
    static func speed() {
        var levels = [Float](repeating: -60, count: 3 * 360_000), words = [SpokenWord](), dice = Dice(state: 8), at = 1.0
        while at < 10_790 {
            let start = at
            for _ in 0..<Int(dice.between(4, 12)) { words.append(SpokenWord(text: "word\(words.count % 97)", start: at, end: at + 0.2)); at += 0.2 }
            for index in Int(start * 100)..<Int(at * 100) { levels[index] = -20 }
            at += 0.6
        }
        for index in levels.indices where levels[index] > -30 { levels[index] += Float(index % 7) }
        func timed(_ what: String, within limit: Double, _ work: () -> Int) {
            let began = Date(), count = work(), took = Date().timeIntervalSince(began)
            expect(took < limit, "\(what): \(String(format: "%.1f", took)) s for \(count)")
            if CommandLine.arguments.contains("--times") { print(String(format: "  %@: %.2f s for %d", what, took, count)) }
        }
        var sound = EditSound(levels: []), hearing = EditHearing(levels: [], words: [], by: "nobody"), made = [EditPhrase](), silent = words
        for index in silent.indices { silent[index].end += dice.percent(30) ? 1.5 : 0 }
        timed("the sound", within: 5) { sound = EditSound(levels: levels); return levels.count }
        timed("words drawn out", within: 5) { sound.settled(silent).count }
        timed("a hearing", within: 8) { hearing = EditHearing(levels: levels, words: words, by: "whisper"); return hearing.words.count }
        timed("phrases", within: 5) { made = EditPhrase.phrases(of: sound, words: words, recording: 0, within: [EditStretch(start: 0, end: 10_800)], from: 1); return made.count }
        let pieces = stride(from: 0.0, to: 10_800, by: 2.1).map { EditStretch(start: $0, end: $0 + 1.9) }
        timed("phrases of five thousand parts", within: 5) { EditPhrase.phrases(of: sound, words: words, recording: 0, within: pieces, from: 1).count }
        // The same words over a voice so loud that all of it is quiet lines.
        let quiet = EditSound(levels: levels.map { $0 > -30 ? -46 : $0 } + [Float](repeating: 0, count: 12_000))
        timed("quiet lines", within: 8) { quiet.faint(quiet.settled(words), beside: quiet.runs()).count }
        timed("windows", within: 5) { EditListener.windows(sound.runs(least: 0.06), words: words, length: sound.seconds).count }
        timed("the transcript", within: 20) { EditTranscript(recordings: [.init(name: "a day", seconds: 10_800)], phrases: made).text.count }
        expect(made.flatMap(\.words).count == words.count && hearing.spoken.count == words.count, "and no word is lost: \(made.flatMap(\.words).count) of \(words.count)")
    }

    // MARK: What is kept

    static func cache() throws {
        let kept = folder.appendingPathComponent("heard"), files = FileManager.default
        func file(_ key: String) -> URL { kept.appendingPathComponent(key + ".json") }
        let sound = room(40, [(1, 4, -20.3), (31, 34, -47)]), words = said("Where is the other one?", from: 1, to: 4) + said("Over there.", from: 31, to: 34)
        let hearing = EditHearing(levels: sound.levels, words: words, by: "whisper", parts: [EditStretch(start: 0, end: 10), EditStretch(start: 30, end: 40)])
        expect(EditListener.remembered("one", in: kept) == nil, "nothing is known before anything was heard")
        EditListener.tidy(kept, temporary: Transcriber.folder)
        EditListener.remember(hearing, as: "one", in: kept)
        let back = EditListener.remembered("one", in: kept)
        expect(back.map { zip($0.sound.levels, sound.levels).allSatisfy { abs($0 - $1) <= 0.25 } && $0.sound.levels.count == 4000 && zip($0.spoken, words).allSatisfy { $0.text == $1.text && near($0.start, $1.start, 0.001) && near($0.end, $1.end, 0.001) } } == true, "what was heard comes back")
        expect(back?.by == "whisper" && back?.parts == hearing.parts && back?.language == EditListener.language, "and how it was heard")
        // Two cameras that are switched four hundred times ask four hundred times for all of it.
        for (what, hearing) in [("just heard", hearing), ("remembered", back ?? hearing)] {
            let sounds = [hearing.sound, hearing.sound], words = [hearing.spoken, hearing.spoken]
            expect(Set(sounds.map { $0.levels.withUnsafeBytes(\.baseAddress) }).count == 1 && Set(words.map { $0.withUnsafeBytes(\.baseAddress) }).count == 1, "\(what): its sound and its words are there once, however often they are asked for")
        }
        // Another edit may use more of the same file.
        for (parts, isCovered) in [([(0, 10)], true), ([(2, 9), (30, 40)], true), ([(0, 10.04)], true), ([(0, 12)], false), ([(9, 31)], false), ([(0, 10), (12, 13)], false), ([], true)] as [([(Double, Double)], Bool)] {
            expect(hearing.covers(parts.map { EditStretch(start: $0.0, end: $0.1) }) == isCovered, "\(parts) \(isCovered ? "was" : "was not") listened to")
        }
        // In another language the same sound is other words.
        expect(EditListener.remembered("one", language: "ko-KR", in: kept) == nil, "heard in English, asked for in Korean")
        // What is not whole, or was heard another way, is heard again.
        let whole = try Data(contentsOf: file("one"))
        var older = try JSONSerialization.jsonObject(with: whole) as? [String: Any] ?? [:]
        expect(older["version"] as? Int == EditHearing.version, "it says which way it was heard: \(older["version"] ?? "nothing")")
        older["version"] = EditHearing.version - 1
        try JSONSerialization.data(withJSONObject: older).write(to: file("older"))
        try whole.prefix(whole.count / 2).write(to: file("half"))
        try Data().write(to: file("empty"))
        try Data("{\"version\":\(EditHearing.version)}".utf8).write(to: file("bare"))
        try files.createDirectory(at: file("folder"), withIntermediateDirectories: true)
        for key in ["older", "half", "empty", "bare", "folder", "missing"] { expect(EditListener.remembered(key, in: kept) == nil, "\(key) is not taken for a hearing") }
        for key in ["older", "half", "empty", "bare"] { EditListener.remember(hearing, as: key, in: kept); expect(EditListener.remembered(key, in: kept) != nil, "and \(key) is written anew") }
        // Two edits at once: whoever reads gets all of the one or all of the other, and never nothing.
        let other = EditHearing(levels: [Float](repeating: -30, count: 90_000), words: said("Nothing like it.", from: 0, to: 2), by: "apple"), lock = NSLock()
        var torn = 0
        EditListener.remember(hearing, as: "both", in: kept)
        DispatchQueue.concurrentPerform(iterations: 60) { turn in
            if turn % 3 == 0 { EditListener.remember(turn % 2 == 0 ? hearing : other, as: "both", in: kept); return }
            let read = EditListener.remembered("both", in: kept), isWhole = read?.words.count == 7 && read?.levels.count == 4000 || read?.words.count == 3 && read?.levels.count == 90_000
            if !isWhole { lock.withLock { torn += 1 } }
        }
        expect(torn == 0, "two edits that write the same hearing: \(torn) times of 40 it was not whole")
        expect(names(in: kept).allSatisfy { $0.hasSuffix(".json") }, "and nothing half written lies about: \(names(in: kept))")

        // It is kept for a month. What was put down for a moment and stayed behind goes after a day: sound for the recognizers, what
        // the Whisper tool wrote, the folder with a transcript in it.
        func age(_ file: URL, days: Double) throws { try files.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: file.path) }
        func ours(_ ending: String = "") -> String { "fcp-toolkit-\(UUID().uuidString)\(ending)" }
        let former = "fcp-audio-master-\(UUID().uuidString)"
        let left = [ours(".wav"): 2.0, ours(".json"): 2, ours(): 2, former + ".wav": 2, former: 2], stay = [ours("-notes.txt"): 90, ours(".wav.bak"): 90, ours(".wav"): 0.5, ours(): 0.5, "holiday.wav": 90, "fcp-toolkit-notes": 90, "fcp-audio-master-notes": 90, "fcp-audio-master-\(UUID().uuidString).wav": 0.5, "\(UUID().uuidString).wav": 90]
        for (name, days) in left.merging(stay, uniquingKeysWith: { $1 }) {
            let place = Transcriber.folder.appendingPathComponent(name)
            if name.contains(".") { try Data("x".utf8).write(to: place) } else {
                try files.createDirectory(at: place, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: place.appendingPathComponent("question.txt"))
            }
            try age(place, days: days)
        }
        let notes = kept.appendingPathComponent("index.txt"), examples = kept.appendingPathComponent("examples.json")
        try files.createDirectory(at: examples, withIntermediateDirectories: false)
        try Data("notes".utf8).write(to: notes)
        for path in [notes, examples] { try age(path, days: 31) }
        try age(file("one"), days: 31)
        try age(file("half"), days: 29)
        EditListener.tidy(kept, temporary: Transcriber.folder)
        expect([notes, examples].allSatisfy { files.fileExists(atPath: $0.path) }, "ignore unrelated cache files and directories")
        expect(!files.fileExists(atPath: file("one").path) && files.fileExists(atPath: file("half").path) && files.fileExists(atPath: file("both").path), "what was heard more than a month ago is forgotten, and only that")
        expect(names(in: Transcriber.folder) == Set(stay.keys), "what is old and ours goes, and nothing else: \(names(in: Transcriber.folder)), not \(stay.keys.sorted())")
        for name in stay.keys { try? files.removeItem(at: Transcriber.folder.appendingPathComponent(name)) }
    }

    // MARK: Films

    static func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    /// Bursts of a tone in a quiet hiss, one list of them per channel. A channel without bursts is nothing at all.
    static func wav(_ name: String, seconds: Double, rate: Int = 48_000, _ channels: [[(start: Double, end: Double)]]) throws -> URL {
        let count = Int(seconds * Double(rate)), size = channels.count * 2, url = folder.appendingPathComponent(name)
        // One second of hiss over and over. This program is not optimized, and some of the files are minutes long.
        var dice = Dice(state: 2), body = Data()
        let hiss = (0..<rate).flatMap { _ in let level = Int16(truncatingIfNeeded: dice.next() % 30); return channels.map { $0.isEmpty ? 0 : level } }.withUnsafeBytes { Data($0) }
        while body.count < count * size { body += hiss.prefix(count * size - body.count) }
        body.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for (channel, bursts) in channels.enumerated() {
                for burst in bursts { for frame in Int((burst.start * Double(rate)).rounded())..<min(count, Int((burst.end * Double(rate)).rounded())) { samples[frame * channels.count + channel] = tone(frame, rate) } }
            }
        }
        let format = little(UInt16(1)) + little(UInt16(channels.count)) + little(UInt32(rate)) + little(UInt32(rate * size)) + little(UInt16(size)) + little(UInt16(16))
        try (Data("RIFF".utf8) + little(UInt32(36 + body.count)) + Data("WAVEfmt ".utf8) + little(UInt32(16)) + format + Data("data".utf8) + little(UInt32(body.count)) + body).write(to: url)
        return url
    }

    static func tone(_ place: Int, _ rate: Int) -> Int16 { Int16(9000 * sin(2 * .pi * 440 * Double(place) / Double(rate))) }

    /// A film with a track for each sound file, which begins so many seconds late, and with the picture of another film.
    static func movie(_ name: String, _ files: [(URL, late: Double)], picture: URL? = nil) async throws -> URL {
        let movie = AVMutableComposition()
        if let picture {
            let asset = AVURLAsset(url: picture), source = try await asset.loadTracks(withMediaType: .video)[0]
            try movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)), of: source, at: .zero)
        }
        for (file, late) in files {
            let asset = AVURLAsset(url: file), source = try await asset.loadTracks(withMediaType: .audio)[0], length = try await asset.load(.duration)
            try movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: CMTime(seconds: late, preferredTimescale: 48_000))
        }
        let url = folder.appendingPathComponent(name)
        try await AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)!.export(to: url, as: .mov)
        return url
    }

    /// A film without a sound track, of one picture a second.
    static func silent(_ name: String, seconds: Int) async throws -> URL {
        let url = folder.appendingPathComponent(name), writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        var picture: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &picture)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for second in 0..<seconds {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            adaptor.append(picture!, withPresentationTime: CMTime(value: Int64(second), timescale: 1))
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    /// A film as some cameras write it: a sixtieth of a second of sound, a picture, and again. A few bytes take the place of the
    /// pictures. Put together here, because the system's own writer gathers the sound into longer pieces.
    static func filmed(_ name: String, seconds: Int, _ bursts: [(start: Double, end: Double)]) throws -> URL {
        let rate = 48_000, bit = rate / 60, count = seconds * rate, url = folder.appendingPathComponent(name)
        func big<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        func numbers(_ values: Int...) -> Data { values.reduce(Data()) { $0 + big(UInt32($1)) } }
        func box(_ kind: String, _ parts: Data...) -> Data { let body = parts.reduce(Data(), +); return numbers(body.count + 8) + Data(kind.utf8) + body }
        var samples = [Int16](repeating: 9, count: count)
        for burst in bursts { for place in Int(burst.start * Double(rate))..<Int(burst.end * Double(rate)) { samples[place] = tone(place, rate) } }
        let sound = samples.withUnsafeBytes { Data($0) }
        var body = Data(), places = Data()
        for piece in 0..<(seconds * 60) { places += numbers(28 + body.count); body += sound[(piece * bit * 2)..<((piece + 1) * bit * 2)] + Data(count: 16) }
        let format = box("sowt", numbers(0, 1, 0, 0), big(UInt16(1)) + big(UInt16(16)), numbers(0), big(UInt16(rate)) + big(UInt16(0))), matrix = numbers(0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000)
        let tables = box("stbl", box("stsd", numbers(0, 1), format), box("stts", numbers(0, 1, count, 1)), box("stsc", numbers(0, 1, 1, bit, 1)), box("stsz", numbers(0, 2, count)), box("stco", numbers(0, seconds * 60), places))
        let information = box("minf", box("smhd", numbers(0, 0)), box("dinf", box("dref", numbers(0, 1), box("url ", numbers(1)))), tables)
        let media = box("mdia", box("mdhd", numbers(0, 0, 0, rate, count, 0)), box("hdlr", numbers(0), Data("mhlrsoun".utf8), numbers(0, 0, 0), Data(count: 1)), information)
        let track = box("trak", box("tkhd", numbers(7, 0, 0, 1, 0, count, 0, 0, 0, 0x0100_0000), matrix, numbers(0, 0)), media)
        let movie = box("moov", box("mvhd", numbers(0, 0, 0, rate, count, 0x10000, 0x0100_0000, 0, 0), matrix, numbers(0, 0, 0, 0, 0, 0, 2)), track)
        try (box("ftyp", Data("qt  ".utf8), numbers(0), Data("qt  ".utf8)) + box("mdat", body) + movie).write(to: url)
        return url
    }

    /// A compressed copy of a sound file in which single packets last longer than they sound. Some phones and streams write it
    /// down like that when nothing was recorded for a while. Nil when the system lays such a file out in a way not known here.
    static func holed(_ file: URL, _ name: String, _ holes: [(after: Double, length: Double)]) throws -> URL? {
        let source = try AVAudioFile(forReading: file), url = folder.appendingPathComponent(name), rate = source.fileFormat.sampleRate
        do {
            let copy = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1])
            let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length))!
            try source.read(into: buffer)
            try copy.write(from: buffer)
        }
        var data = try Data(contentsOf: url)
        func number(_ at: Int) -> Int { data[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        func bytes(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
        func add(_ more: Int, at place: Int) { data.replaceSubrange(place..<(place + 4), with: bytes(number(place) + more)) }
        /// Where a box begins that lies in another one.
        func box(_ kind: String, in outer: Int? = nil) -> Int? {
            var at = outer.map { $0 + 8 } ?? 0
            let end = outer.map { $0 + number($0) } ?? data.count
            while at + 8 <= end, number(at) >= 8 {
                if data[(at + 4)..<(at + 8)] == Data(kind.utf8) { return at }
                at += number(at)
            }
            return nil
        }
        guard let movie = box("moov"), let track = box("trak", in: movie), let media = box("mdia", in: track), let information = box("minf", in: media), let tables = box("stbl", in: information),
              let times = box("stts", in: tables), number(times + 12) == 1, number(times + 20) == 1024, let head = box("mvhd", in: movie), let trackHead = box("tkhd", in: track), let mediaHead = box("mdhd", in: media),
              let notes = box("udta", in: movie), let spare = box("free"), spare == movie + number(movie) else { return nil }
        // One entry for all packets becomes one before each hole, one for the packet that lasts longer, and one for the rest.
        var entries = [(count: Int, length: Int)](), left = number(times + 16), at = 0.0
        for hole in holes {
            let before = Int((hole.after - at) * rate / 1024) - 1
            entries += [(before, 1024), (1, 1024 + Int(hole.length * rate))]
            left -= before + 1
            at = hole.after
        }
        entries.append((left, 1024))
        let grown = 8 * (entries.count - 1), longer = Int(holes.reduce(0) { $0 + $1.length } * rate)
        // The room for it comes from the spare box behind the tables, so that the sound stays where it is in the file.
        data.removeSubrange((spare + 8)..<(spare + 8 + grown))
        add(-grown, at: spare)
        // The note on how long the sound is would cut off its end.
        data.replaceSubrange((notes + 4)..<(notes + 8), with: Data("free".utf8))
        add(longer, at: head + 24)
        add(longer, at: trackHead + 28)
        add(longer, at: mediaHead + 24)
        for outer in [movie, track, media, information, tables, times] { add(grown, at: outer) }
        data.replaceSubrange((times + 12)..<(times + 24), with: bytes(entries.count) + entries.reduce(Data()) { $0 + bytes($1.count) + bytes($1.length) })
        try data.write(to: url)
        return url
    }

    static func films() async throws {
        let bursts = [(start: 1.0, end: 1.5), (start: 3.0, end: 3.2), (start: 4.5, end: 5.0)]
        /// Whether sound was found where it is, to the hundredth. Compressed sound begins and ends a little softly.
        func check(_ what: String, _ file: URL, parts: [(Double, Double)]? = nil, _ wanted: [(start: Double, end: Double)] = bursts, _ within: Double = 0.001, line: Int = #line) async {
            var found = [EditStretch](), fault = ""
            do {
                let whole = parts == nil ? [EditStretch(start: 0, end: try await AVURLAsset(url: file).load(.duration).seconds)] : parts!.map { EditStretch(start: $0.0, end: $0.1) }
                found = EditSound(levels: EditListener.levels(of: try await EditListener.read(file, parts: whole))).runs()
            } catch { fault = error.localizedDescription }
            expect(found.count == wanted.count && zip(found, wanted).allSatisfy { near($0.start, $1.start, within) && near($0.end, $1.end, within) }, "\(what): \(fault) \(found.map { String(format: "%.2f-%.2f", $0.start, $0.end) })", line: line)
        }
        let plain = try wav("plain.wav", seconds: 6, [bursts]), oneSide = try wav("one side.wav", seconds: 6, [bursts, []])
        await check("a plain file", plain)
        for rate in [4000, 11_025, 44_100, 352_800] { await check("\(rate) samples a second", try wav("\(rate).wav", seconds: 6, rate: rate, [bursts])) }
        await check("a stereo file with one empty side", oneSide)
        await check("the last of four channels", try wav("four.wav", seconds: 6, [[], [], [], bursts]))
        for (what, file) in [("one channel", plain), ("two channels", oneSide)] { await check("sound of \(what) that begins late", try await movie("late, \(what).mov", [(file, late: 0.55)]), bursts.map { ($0.start + 0.55, $0.end + 0.55) }) }
        await check("two tracks, one of them late", try await movie("two.mov", [(plain, late: 0), (try wav("other.wav", seconds: 4, [[(2.0, 2.4)]]), late: 4)]), bursts + [(6.0, 6.4)])
        // The sound ends before the picture. What is used from there on is silent, and no reason to give up on the rest.
        let ended = try await movie("ended.mov", [(plain, late: 0)], picture: try await silent("picture.mov", seconds: 60))
        await check("sound that ends early", ended)
        await check("sound that ends before the second of two parts", ended, parts: [(0, 2), (50, 54)], [bursts[0]])
        // What comes after a hole is said later than it is read. Until this was made up for, every word from there on was early.
        let long = try wav("long.wav", seconds: 16, [stride(from: 1.0, to: 15, by: 2).map { ($0, $0 + 0.5) }]), beside = try wav("beside.wav", seconds: 18, [[(0.2, 0.4)]])
        for (name, holes) in [("at the beginning", [(0.06, 0.52)]), ("in the middle", [(6.2, 1.4)]), ("three times", [(2.2, 0.5), (4.2, 0.2), (8.2, 0.9)])] as [(String, [(after: Double, length: Double)])] {
            guard let film = try holed(long, "holes \(name).m4a", holes) else { expect(false, "the system lays out compressed sound in a way these checks do not know"); break }
            let wanted = stride(from: 1.0, to: 15, by: 2).map { start in let late = holes.filter { $0.after < start }.reduce(0) { $0 + $1.length }; return (start: start + late, end: start + late + 0.5) }
            await check("a hole \(name)", film, wanted, 0.03)
            // Newer phones write their sound twice into a film, with the same holes.
            await check("a hole \(name) in both of two tracks", try await movie("holes \(name), twice.mov", [(film, late: 0), (film, late: 0)]), wanted, 0.03)
            // A recording of the screen has the microphone beside the sound of the computer, which goes on without a hole.
            await check("a hole \(name) in one of two tracks", try await movie("holes \(name), once.mov", [(beside, late: 0), (film, late: 0)]), [(0.2, 0.4)] + wanted, 0.03)
            // Captions read a clip and what is around it in one go.
            let clip = EditSound(levels: Transcriber.envelope(of: try await Transcriber.extract(film, from: 2, to: 12))).runs(), inside = wanted.filter { $0.start > 2.1 && $0.end < 11.9 }
            expect(inside.allSatisfy { one in clip.contains { near($0.start + 2, one.start, 0.03) && near($0.end + 2, one.end, 0.03) } }, "a hole \(name), read for captions: \(clip)")
        }
        // The clock must not run off. Converted by the system, a film like this one was 0.08 s late after four minutes, and never
        // twice the same. One pause in fifty is just long enough to divide a line, or just not.
        let every = stride(from: 4.9, to: 240, by: 5).map { (start: $0, end: $0 + 0.05) }
        await check("four minutes of film with a bit of sound for every picture", try filmed("turns.mov", seconds: 240, every), every)

        // Only what is in the project is read, with the time around it.
        let hour = try wav("hour.wav", seconds: 400, rate: 16_000, [[(start: 95, end: 96), (start: 105, end: 106), (start: 200, end: 201), (start: 302, end: 303)]])
        let takes = try await EditListener.read(hour, parts: [EditStretch(start: 104, end: 107), EditStretch(start: 300, end: 304)])
        expect(takes.map(\.start) == [84, 280] && takes.map { Int((Double($0.samples.count) / 32_000).rounded()) } == [24, 25], "two parts of a long file: \(takes.map { "\($0.start) \($0.samples.count)" })")
        expect(EditSound(levels: EditListener.levels(of: takes)).runs() == [EditStretch(start: 95, end: 96), EditStretch(start: 105, end: 106), EditStretch(start: 302, end: 303)], "and what sounds there lies in its place: \(EditSound(levels: EditListener.levels(of: takes)).runs())")

        // A sound file without a table of places. It is quiet for three minutes and loud for three, so going by its size goes wrong.
        let raw = folder.appendingPathComponent("raw.aac")
        do {
            let out = try AVAudioFile(forWriting: raw, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1])
            let buffer = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: 1_440_000)!, samples = buffer.floatChannelData![0]
            var dice = Dice(state: 5)
            buffer.frameLength = buffer.frameCapacity
            for minute in 0..<6 {
                if minute % 3 == 0 { for place in 0..<1_440_000 { samples[place] = (Float(dice.next() % 2000) / 1000 - 1) * (minute < 3 ? 0.0003 : 0.05) } }
                for place in 24_000..<36_000 { samples[place] = 0.5 * Float(sin(2 * .pi * 440 * Double(place) / 24_000)) }
                try out.write(from: buffer)
            }
        }
        let late241 = EditSound(levels: EditListener.levels(of: try await EditListener.read(raw, parts: [EditStretch(start: 240, end: 250)]))).runs()
        // Such a file does not say how much silence the encoder put in front, and that can be a tenth of a second.
        expect(late241.count == 1 && near(late241[0].start, 241, 0.12) && near(late241[0].length, 0.5, 0.03), "a burst at 241 s in a file without a table: \(late241)")

        // Films that nobody can be heard in. Those that cannot be read say so, and the recording stays whole. In those that can, nobody speaks.
        func hear(_ file: URL, _ seconds: Double = 6) async -> String {
            do { let hearing = try await EditListener.hear(file, parts: [EditStretch(start: 0, end: seconds)], language: "en-US", whisper: false); return "\(hearing.by), \(hearing.words.count) words" } catch { return error.localizedDescription }
        }
        try Data("This is no film.".utf8).write(to: folder.appendingPathComponent("letter.mov"))
        for (file, wanted) in [(folder.appendingPathComponent("picture.mov"), "picture.mov has no audio"), (try wav("nothing.wav", seconds: 6, [[]]), "nobody, 0 words"), (folder.appendingPathComponent("letter.mov"), "Could not open letter.mov."),
                               (try wav("tone.wav", seconds: 6, [[(start: 0, end: 6)]]), "nobody, 0 words"), (folder.appendingPathComponent("gone.mov"), "Could not open gone.mov.")] {
            let answer = await hear(file)
            expect(answer.hasPrefix(wanted), "\(file.lastPathComponent): \(answer)")
        }
        // The system hands out no more sound. The edit has to hear that, or it takes this for one file that cannot be read.
        SoundReader.isStuck = true
        let given = await hear(plain)
        expect(given == SoundReader.Standstill().errorDescription, "nothing can be read any more: \(given)")
        SoundReader.isStuck = false
        expect(names(in: Transcriber.folder).isEmpty, "no sound is left lying about: \(names(in: Transcriber.folder))")
    }

    // MARK: Whisper's turn

    /// What a word is in the sound here: one value over and over, 8,000 and the word's number. The program that takes Whisper's
    /// place reads the numbers back and writes "w12". So it can be seen what was heard, twice, or not at all.
    struct Marked { var number: Int, start: Double, end: Double }

    /// A stretch of a recording from one second to another, with its words, in a street where that is wanted.
    static func take(_ from: Double, _ to: Double, _ words: [Marked], street: Int16 = 12) -> EditListener.Take {
        var samples = [Int16](repeating: 0, count: Int((to - from) * 16_000)), dice = Dice(state: 4)
        for index in samples.indices { samples[index] = Int16(truncatingIfNeeded: dice.next() % UInt64(street)) }
        for word in words {
            for index in Int((word.start - from) * 16_000)..<Int((word.end - from) * 16_000) where samples.indices.contains(index) { samples[index] = Int16(8000 + word.number) }
        }
        return EditListener.Take(start: from, samples: samples.withUnsafeBytes { Data($0) })
    }

    static let standIn = """
    #!/usr/bin/python3 -I
    import array, json, os, select, socket, sys
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from itertools import groupby
    desk = os.path.dirname(os.path.abspath(sys.argv[0]))
    def note(text):
        with open(os.path.join(desk, "asked"), "a") as file: file.write(text + "\\n")
    class Whisper(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def answer(self, body, code=200):
            self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
        def do_GET(self): self.answer(b"ok")
        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            samples = array.array("h"); samples.frombytes(body[body.index(b"RIFF") + 44:body.rindex(b"\\r\\n--")])
            words = " ".join("w%d" % (value - 8000) for value, run in groupby(samples) if value >= 8000 and len(list(run)) > 160)
            how, _, text = open(os.path.join(desk, "how")).read().partition(" ")
            note("%.2f %d %s" % (len(samples) / 16000, b'name="prompt"' in body, words))
            if how == "hears": self.answer(json.dumps({"text": " " + words + "."}).encode())
            elif how == "says": self.answer(json.dumps({"text": " " + text}).encode())
            elif how == "skips":
                skipped, _, text = text.partition(" ")
                if text == "fails" and max(samples) > 20000: return self.answer(b"no", 500)
                left = text if max(samples) > 20000 else " ".join(word for word in words.split() if word[1:] not in skipped.split(","))
                self.answer(json.dumps({"text": " " + left}).encode())
            elif how == "fails": self.answer(b"no", 500)
            elif how == "dies": os._exit(1)
            elif how == "dies-once":
                with open(os.path.join(desk, "how"), "w") as file: file.write("hears")
                os._exit(1)
            elif how == "waits":
                for _ in range(600):
                    ready, _, _ = select.select([self.connection], [], [], 0.05)
                    if ready and not self.connection.recv(1, socket.MSG_PEEK): note("hung up"); return
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[sys.argv.index("--port") + 1])), Whisper).serve_forever()
    """

    static func listening() async throws {
        let desk = folder.appendingPathComponent("desk"), files = FileManager.default
        try files.createDirectory(at: desk, withIntermediateDirectories: true)
        for (name, text) in [("whisper-server", standIn), ("whisper-cli", "#!/bin/zsh\nexit 1\n"), ("model.bin", "")] {
            try text.write(to: desk.appendingPathComponent(name), atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desk.appendingPathComponent(name).path)
        }
        UserDefaults.standard.setVolatileDomain(["whisperTool": desk.appendingPathComponent("whisper-cli").path, "whisperModel": desk.appendingPathComponent("model.bin").path], forName: UserDefaults.argumentDomain)
        func whisper(_ how: String) throws { try how.write(to: desk.appendingPathComponent("how"), atomically: true, encoding: .utf8); try? files.removeItem(at: desk.appendingPathComponent("asked")) }
        /// What it was asked: how many seconds, whether with the text full of false starts, and the words in it.
        func asked() -> [(seconds: Double, manner: Bool, words: [String])] {
            ((try? String(contentsOf: desk.appendingPathComponent("asked"), encoding: .utf8)) ?? "").split(separator: "\n").map { line in
                let parts = line.split(separator: " ").map(String.init)
                return (Double(parts[0]) ?? 0, parts.count > 1 && parts[1] == "1", Array(parts.dropFirst(2)))
            }
        }
        func plain(_ words: [SpokenWord]) -> [String] { words.map { $0.text.trimmingCharacters(in: ["."]) } }
        /// What Apple would have heard of it: an eighth of a second early, one word in seven not at all and one in eleven wrong.
        func apple(_ words: [Marked], perfect: Bool = false) -> [SpokenWord] {
            words.filter { perfect || $0.number % 7 != 3 }.map { SpokenWord(text: !perfect && $0.number % 11 == 5 ? "what" : "w\($0.number)", start: $0.start - EditListener.early, end: $0.end - EditListener.early) }
        }
        func nothingIsLeft(_ what: String, line: Int = #line) { let left = names(in: Transcriber.folder); expect(left.isEmpty, "\(what): sound is left lying about: \(left)", line: line) }

        // Two minutes with pauses of every kind, and two minutes of street without one.
        var words = [Marked](), at = 1.0, dice = Dice(state: 6)
        while at < 118 {
            for _ in 0..<Int(dice.between(2, 12)) { let length = dice.between(0.12, 0.4); words.append(Marked(number: words.count, start: at, end: at + length)); at += length + dice.between(0.02, 0.06) }
            at += dice.between(0.35, 4)
        }
        for (what, made, street) in [("with pauses", words, 12), ("in a street", (0..<380).map { Marked(number: $0, start: 1 + Double($0) * 0.31, end: 1.28 + Double($0) * 0.31) }, 1500)] as [(String, [Marked], Int16)] {
            try whisper("hears")
            let sound = take(0, 120, made, street: street), pauses = Pauses()
            let hearing = try await EditListener.hear([sound], parts: [EditStretch(start: 0, end: 120)], beside: apple(made), language: "en-US", whisper: true) { took in pauses.add(took) }
            let questions = asked()
            expect(plain(hearing.spoken) == made.map { "w\($0.number)" }, "\(what): every word once and in order: \(hearing.words.count) of \(made.count), not \(made.map { "w\($0.number)" }.filter { !plain(hearing.spoken).contains($0) }.prefix(5))")
            expect(hearing.by == "whisper" && hearing.language == "en-US" && hearing.parts == [EditStretch(start: 0, end: 120)], "\(what): by \(hearing.by)")
            expect(questions.count >= 3 && questions.allSatisfy { $0.seconds <= 28.05 && $0.manner } && questions.flatMap(\.words).count == made.count, "\(what): asked for \(questions.map { "\($0.seconds) s with \($0.words.count) words" })")
            expect(pauses.count == questions.count, "\(what): asked after every window how long to wait: \(pauses.count) of \(questions.count)")
            let off = zip(hearing.spoken, made).filter { !near($0.start, $1.start, $1.number % 7 == 3 || $1.number % 11 == 5 ? 0.5 : 0.06) }
            expect(off.isEmpty, "\(what): \(off.count) words are not where they are said: \(off.prefix(3).map { "\(times([$0.0])) said at \($0.1.start)" })")
            nothingIsLeft(what)
        }

        // Only two parts of the file are in the project. Of the rest nothing is asked but a second or two around them.
        try whisper("hears")
        let parts = [EditStretch(start: 41, end: 47.3), EditStretch(start: 90, end: 96)]
        let takes = [take(21, 49, words), take(70, 97, words)]
        var hearing = try await EditListener.hear(takes, parts: parts, beside: apple(words.filter { $0.start > 21 && $0.end < 49 || $0.start > 70 && $0.end < 97 }), language: "fr-FR", whisper: true)
        let near = words.filter { word in parts.contains { word.end > $0.start - 1.8 && word.start < $0.end + 1.8 } }.map { "w\($0.number)" }
        expect(asked().flatMap(\.words).allSatisfy(near.contains) && !asked().isEmpty, "only what is near the parts is asked for: \(asked().flatMap(\.words)), not \(near)")
        expect(asked().allSatisfy { !$0.manner }, "and in French without the English text")
        let shown = EditPhrase.phrases(of: hearing.sound, words: hearing.spoken, recording: 0, within: parts, from: 1).flatMap(\.words)
        let inside = words.filter { word in parts.contains { word.start > $0.start + 0.2 && word.end < $0.end - 0.2 } }.map { "w\($0.number)" }
        expect(inside.allSatisfy(plain(shown).contains) && shown.count <= inside.count + 8, "and every word of the parts is in a phrase: \(plain(shown)), not \(inside)")

        // A line so quiet that the recording's own measure takes it for silence is asked for as well, because Apple heard it.
        let shouts = [Marked(number: 24_767, start: 2, end: 3.5), Marked(number: 1, start: 8, end: 8.5), Marked(number: 2, start: 8.55, end: 9), Marked(number: 24_766, start: 14, end: 15.5)]
        try whisper("hears")
        hearing = try await EditListener.hear([take(0, 20, shouts, street: 5600)], parts: [EditStretch(start: 0, end: 20)], beside: apple(shouts, perfect: true), language: "en-US", whisper: true)
        expect(hearing.sound.runs().count == 2 && asked().flatMap(\.words) == ["w24767", "w1", "w2", "w24766"] && plain(hearing.spoken) == ["w24767", "w1", "w2", "w24766"], "a quiet line between two loud ones: asked for \(asked().flatMap(\.words)), heard \(times(hearing.spoken))")

        // Whisper hears nothing where Apple heard words: those stand. What it makes up where nobody spoke does not count.
        let hello = [Marked(number: 1, start: 2, end: 2.4), Marked(number: 2, start: 2.42, end: 3)], short = take(0, 6, hello), all = [EditStretch(start: 0, end: 6)]
        for (answer, heard, wanted) in [("says", hello, ["w1", "w2"]), ("says Thank you.", [], []), ("says Thank you.", hello, ["Thank", "you."]), ("says I don't know, man.", [], []), ("says Hey, you!", [], ["Hey,", "you!"]), ("says [BLANK_AUDIO]", hello, ["w1", "w2"]),
                                        ("says" + String(repeating: " so", count: 90), hello, ["w1", "w2"])] as [(String, [Marked], [String])] {
            try whisper(answer)
            hearing = try await EditListener.hear([short], parts: all, beside: apple(heard, perfect: true), language: "en-US", whisper: true)
            expect(hearing.words.map(\.t) == wanted && hearing.by == "whisper", "Whisper \(answer.prefix(40)), Apple hears \(heard.count) words: \(hearing.words.map(\.t)), by \(hearing.by)")
        }
        // It passes over a line, as it does when somebody answers from across the room. That line is asked for once more, by itself
        // and evened out. What it hears then stands there once, whatever it hears of the lines around it, and Apple's words where it
        // hears nothing again. A single word it passed over is none.
        // Five words in the middle are said quickly, and there are two times ten more after half a minute.
        let talk = (0..<50).map { number in
            let at = 1 + Double(number) * 0.5 + Double(number / 10) * 2 + (number < 30 ? 0 : 20) - (13..<18).reduce(0) { $0 + ($1 < number ? 0.32 : 0) }
            return Marked(number: number, start: at, end: at + ((13..<18).contains(number) ? 0.14 : 0.4))
        }, room = take(0, 58, talk)
        func numbers(_ range: Range<Int>) -> [String] { range.map { "w\($0)" } }
        let line = (10..<20).map(String.init).joined(separator: ","), full = numbers(0..<50), two = "10,11,12,18,19"
        for (skipped, unheard, again, wanted, isAsked) in [
            (line, [], "w10 w11 other words w14 w15 w16 w17 w18 w19", numbers(0..<12) + ["other", "words"] + numbers(14..<50), true),
            (line, [], "w8 w9 " + numbers(10..<20).joined(separator: " ") + " w20", full, true), (line, [], "w10 w11", full, true), (line, [], "w8 w9 w20", full, true),
            (line, [], "[BLANK_AUDIO]", full, true), (line, [], "fails", full, true), ("14,15", [], "w14 w15", full, true), ("14", [], "w14", numbers(0..<14) + numbers(15..<50), false),
            // A word Apple did not hear either is in the gap when it is said there.
            (line, [10, 19], numbers(10..<20).joined(separator: " "), full, true),
            // Two gaps a moment apart are asked for as one, with what is said between them.
            (two, [], numbers(10..<20).joined(separator: " "), full, true), (two, [], "w10 w11 w12 w13 w14 other w16 w17 w18 w19", full, true), (two, [], "w10 w11 well w13 w14 w15 w16 w17 w19", numbers(0..<12) + ["well"] + numbers(13..<18) + ["w19"] + numbers(20..<50), true),
            // The first words of a file and the last, and more in two windows.
            ("0,1,2,47,48,49", [], "w0 w1 w2 w47 w48 yeah", numbers(0..<49) + ["yeah"], true), ("5,6,7,33,34,35,43,44", [], "w5 w6 seven w8 w32 w33 w34 w35 w36 w42 w43 more w45", numbers(0..<7) + ["seven"] + numbers(8..<44) + ["more"] + numbers(45..<50), true)
        ] as [(String, [Int], String, [String], Bool)] {
            let what = "Whisper passes over \(skipped) and hears “\(again)” then"
            try whisper("skips \(skipped) \(again)")
            let pauses = Pauses()
            hearing = try await EditListener.hear([room], parts: [EditStretch(start: 0, end: 58)], beside: apple(talk.filter { !unheard.contains($0.number) }, perfect: true), language: "en-US", whisper: true) { took in pauses.add(took) }
            // Of the evened sound the program makes out no numbers under a thousand.
            let questions = asked(), first = questions.prefix { $0.words.contains { $0.count < 4 } }.count
            expect(plain(hearing.spoken) == wanted, "\(what): \(plain(hearing.spoken))")
            expect(hearing.by == "whisper" && (questions.count > first) == isAsked && questions.dropFirst(first).allSatisfy { $0.seconds < 8 }, "\(what): asked for \(questions.map(\.seconds)) s, \(first) of them the first time")
            let off = hearing.spoken.filter { word in talk.first { "w\($0.number)" == word.text.trimmingCharacters(in: ["."]) }.map { !Self.near(word.start, $0.start, 0.06) } ?? false }
            expect(off.isEmpty, "\(what): not where they are said: \(times(off))")
            expect(pauses.count == questions.count - (again == "fails" ? 2 : 0), "\(what): asked \(pauses.count) times how long to wait, \(questions.count) questions")
            nothingIsLeft(what)
        }

        // Two long passages are asked for one after the other. What is written for the first one is far too much for its twelve seconds,
        // so Apple's words stay there. For the second one it can be.
        let street = (0..<380).map { Marked(number: $0, start: 1 + Double($0) * 0.31, end: 1.28 + Double($0) * 0.31) }, written = (0..<95).map { "x\($0)" }
        try whisper("skips \((Array(10..<50) + Array(100..<170)).map(String.init).joined(separator: ",")) \(written.joined(separator: " "))")
        hearing = try await EditListener.hear([take(0, 120, street)], parts: [EditStretch(start: 0, end: 120)], beside: apple(street, perfect: true), language: "en-US", whisper: true)
        // A word at either end can fall on the word beside the gap, which stands there already.
        let both = plain(hearing.spoken), new = both.filter { $0.hasPrefix("x") }
        expect(both == numbers(0..<100) + new + numbers(170..<380) && new.count >= 92 && written.joined(separator: " ").contains(new.joined(separator: " ")), "one passage after another: \(new.count) new words, \(both.count) in all")

        // A silence between knocks too short to be a word is not worth a question.
        try whisper("hears")
        hearing = try await EditListener.hear([take(0, 6, [Marked(number: 1, start: 2, end: 2.05)])], parts: all, beside: [], language: "en-US", whisper: true)
        expect(asked().isEmpty && hearing.by == "nobody" && hearing.words.isEmpty, "a click: asked \(asked().count) times, by \(hearing.by)")
        // A single short word is asked for with silence behind it. Whisper takes nothing shorter than a second.
        hearing = try await EditListener.hear([take(0, 6, [Marked(number: 1, start: 2, end: 2.3)])], parts: all, beside: [], language: "en-US", whisper: true)
        expect(asked().map(\.words) == [["w1"]] && asked()[0].seconds > 1.09 && plain(hearing.spoken) == ["w1"], "a short word: asked for \(asked()), heard \(times(hearing.spoken))")
        // Without Whisper, Apple's words are it.
        try whisper("hears")
        hearing = try await EditListener.hear([short], parts: all, beside: apple(hello, perfect: true), language: "en-US", whisper: false)
        expect(plain(hearing.spoken) == ["w1", "w2"] && hearing.by == "apple" && asked().isEmpty && Self.near(hearing.words[0].a, 2), "without Whisper: \(times(hearing.spoken))")

        // One that dies is started again, and the same window is asked for once more.
        try whisper("dies-once")
        hearing = try await EditListener.hear([short], parts: all, beside: apple(hello, perfect: true), language: "en-US", whisper: true)
        expect(asked().count == 2 && hearing.by == "whisper" && plain(hearing.spoken) == ["w1", "w2"], "Whisper dies once: asked \(asked().count) times, by \(hearing.by)")
        // One that answers with an error twice leaves the window to Apple.
        try whisper("fails")
        hearing = try await EditListener.hear([short], parts: all, beside: apple(hello, perfect: true), language: "en-US", whisper: true)
        expect(asked().count == 2 && hearing.by == "apple" && plain(hearing.spoken) == ["w1", "w2"], "Whisper fails: asked \(asked().count) times, by \(hearing.by)")
        nothingIsLeft("after errors")

        // Stopped while Whisper is at work: over at once, the question is taken back, and nothing stays behind. It is the only
        // question about this file, and what was heard without its answer must not be taken for all of it and kept.
        try whisper("waits")
        let task = Task { try await EditListener.hear([short], parts: all, beside: apple(hello, perfect: true), language: "en-US", whisper: true) }
        let patience = Date().addingTimeInterval(20)
        while asked().isEmpty, Date() < patience { try await Task.sleep(nanoseconds: 20_000_000) }
        let began = Date()
        task.cancel()
        let result = await task.result, took = Date().timeIntervalSince(began)
        if case .failure(let error) = result { expect(error is CancellationError, "a run that was stopped ends as one: \(error)") } else { expect(false, "a run that was stopped goes on") }
        expect(took < 1, "it ends at once and not after \(took) s")
        let until = Date().addingTimeInterval(3)
        while !((try? String(contentsOf: desk.appendingPathComponent("asked"), encoding: .utf8)) ?? "").contains("hung up"), Date() < until { try await Task.sleep(nanoseconds: 20_000_000) }
        expect(((try? String(contentsOf: desk.appendingPathComponent("asked"), encoding: .utf8)) ?? "").contains("hung up"), "Whisper is told that nobody waits for its answer")
        nothingIsLeft("after it was stopped")
        try whisper("hears")
        hearing = try await EditListener.hear([short], parts: all, beside: apple(hello, perfect: true), language: "en-US", whisper: true)
        expect(hearing.by == "whisper" && asked().count == 1, "and the next edit is served by the same server")

        // One that dies every time is let be after the third, or an edit would wait for it at every window. Last, because it
        // rests for minutes then.
        try whisper("dies")
        let start = Date()
        hearing = try await EditListener.hear([take(0, 120, words)], parts: [EditStretch(start: 0, end: 120)], beside: apple(words, perfect: true), language: "en-US", whisper: true)
        expect(asked().count == 3 && Date().timeIntervalSince(start) < 20, "Whisper dies every time: asked \(asked().count) times in \(Int(Date().timeIntervalSince(start))) s")
        expect(hearing.by == "apple" && plain(hearing.spoken) == words.map { "w\($0.number)" }, "and Apple's words stand: \(hearing.words.count) of \(words.count), by \(hearing.by)")
        expect(!WhisperServer.shared.isRunning, "and no server is left running")
        nothingIsLeft("after it died")
        WhisperServer.shared.stop()
        UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
    }

    /// Counts the times it was asked how long to wait, from whatever thread.
    final class Pauses: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        var count: Int { lock.withLock { asked } }
        func add(_ took: Double) -> Double { lock.withLock { asked += 1 }; return 0 }
    }
}
