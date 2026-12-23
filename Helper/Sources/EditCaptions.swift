import AppKit

/// A caption of the new project, on the piece whose words it shows.
struct EditCaption: Equatable {
    /// The piece, by its place in the project, from 0.
    var piece: Int
    /// The first frame and the one after the last, counted like the piece's own: in the project's frames from the start of
    /// the recording's file.
    var first: Int
    var end: Int
    /// The words, in their quotation marks.
    var text: String
}

/// Captions for the lines that are hard to hear, as the author puts them into vlogs.
///
/// Learned from two finished vlogs laid beside their footage. What decides is how loud a line is said. Its length, the lines
/// around it and its loudest word were tried as well, and add nothing.
enum EditCaptions {
    // MARK: Which lines

    /// A line gets a caption when it stays below this share of the way from the quiet of its recording up to its voice.
    ///
    /// A share and not a distance under the voice, because in a noisy street a line is lost sooner than in a flat at night.
    /// Two thirds came out best for both vlogs. In the one shot at home, 88 of 100 words the author had captioned get a
    /// caption this way, and 78 of 100 words that get one were captioned. In the one shot in the city it is 65 and 55: there
    /// the author also captioned strangers who are as loud as the voice, and let some quiet lines be. Of the author's captions
    /// themselves 77 and 63 of 100 are met, and of those made here 81 and 52 of 100 stand where the author has one. All that
    /// is with the helper's own way of listening. With Final Cut's words alone, a fifth of the author's captions had nothing.
    static let share: Float = 2 / 3
    /// What is no louder than this over the quiet was not said at all. Recognizers make up words in silence.
    static let audible: Float = 4

    static func isFaint(_ line: EditStretch, in sound: EditSound) -> Bool {
        let level = loudness(of: line, in: sound) - sound.quiet
        return level > audible && level < share * (sound.voice - sound.quiet)
    }

    /// How loud a line is said: four fifths of its time it is no louder than this. An average would count the gaps between the
    /// words, and the loudest moment may be a knock on the table.
    private static func loudness(of line: EditStretch, in sound: EditSound) -> Float {
        let first = min(max(0, Int(line.start / EditSound.step)), max(0, sound.levels.count - 1))
        let levels = sound.levels[first..<min(sound.levels.count, max(first + 3, Int(line.end / EditSound.step)))].sorted()
        return levels.isEmpty ? sound.quiet : levels[Int(0.8 * Double(levels.count - 1))]
    }

    /// The words one sentence after another. Each is judged as a whole, so that no caption stops in the middle of one. Where
    /// a recognizer writes no full stops, a pause ends it.
    private static func sentences(_ words: [SpokenWord]) -> [[SpokenWord]] {
        var out = [[SpokenWord]](), isOver = true
        for (index, word) in words.enumerated() {
            if isOver || word.start - (out.last?.last?.end ?? word.start) >= CaptionBuilder.pause { out.append([word]) } else { out[out.count - 1].append(word) }
            isOver = EditWords.endsSentence(word.text) || isCutShort(words, at: index)
        }
        return out
    }

    /// Words that begin a sentence and are never all of it. Where one stands alone, somebody broke off: "The." or "It's-". IT is another word.
    private static func opens(_ word: SpokenWord, or others: Set<String> = []) -> Bool {
        let plain = CaptionBuilder.plain(word.text)
        return (openers.contains(plain) || others.contains(plain)) && !word.text.dropFirst().contains(where: \.isUppercase)
    }
    private static let openers: Set<String> = ["the", "a", "an", "i", "im", "we", "were", "he", "hes", "she", "shes", "they", "theyre", "it", "its", "this", "thats", "theres", "lets", "and", "but", "or", "so", "if", "because", "just", "like", "is", "to", "of"]

    /// Whether a sentence begins after this word although it has no full stop. Somebody else cuts in: "I was gonna put the- Who wants a
    /// drink?" That is two lines, and not one that tries again: "The- The phone is here." Or the full stop was not written: "It's great The
    /// butt is mine." That is told by a capital where no name would be.
    private static func isCutShort(_ words: [SpokenWord], at index: Int) -> Bool {
        guard index + 1 < words.count, let sign = words[index].text.last, words[index + 1].text.first?.isUppercase == true else { return false }
        let next = CaptionBuilder.plain(words[index + 1].text)
        if ["i", "im", "ill", "id", "ive"].contains(next) { return false }
        if "-–—".contains(sign) { return again(words[...index], words[(index + 1)...]) == nil }
        return next != "a" && opens(words[index + 1], or: ["you", "what", "who", "when", "where", "how", "why", "yeah", "yes", "no", "oh", "okay", "hey", "well"])
    }

    /// How many of the last words of a try that broke off are said again at once: 2 in "so we- so we found it".
    private static func again(_ tried: ArraySlice<SpokenWord>, _ rest: ArraySlice<SpokenWord>) -> Int? {
        let tried = tried.suffix(6).map { CaptionBuilder.plain($0.text) }, again = rest.prefix(6).map { CaptionBuilder.plain($0.text) }
        return (1...6).last { count in
            count <= min(tried.count, again.count) && tried.suffix(count).dropLast() == again.prefix(count).dropLast() && again[count - 1].hasPrefix(tried[tried.count - 1])
        }
    }

    // MARK: When

    /// How long a caption is there before its first word and after its last, in seconds. The author once complained that
    /// captions linger. Of those made with these times they left four in five as they were.
    static let lead = 0.05
    static let tail = 0.20
    /// A single short word stays this long when nothing comes after it, and at least this long when something does.
    static let shortest = 0.6
    static let least = 0.4
    /// The picture is never without a caption for less than this, between two captions or beside a cut. It would flicker.
    static let flicker = 0.2
    /// No word counts for longer than this. Now and then a recognizer draws one out over the silence after it. A long number is
    /// one word too, and can take nearly two seconds to say.
    static let longestWord = 2.0

    /// The captions of a cut, in the order of its pieces. A piece that is switched off has its captions too, and so has the
    /// teaser. They never leave their piece and never overlap in it.
    ///
    /// `words` is everything heard in a recording, by the recording's number. Where it is missing the words of the phrases are
    /// taken. They are the same, as long as the phrases hold the quietest lines too, those that the recording's own measure
    /// takes for silence. In the vlog shot at home nearly a third of the captioned words were of that kind.
    ///
    /// To be asked before pieces are parted around a word with a tone over it, or a line would get a caption for each part.
    static func captions(for pieces: [EditPiece], phrases: [EditPhrase], sounds: [Int: EditSound], words: [Int: [SpokenWord]] = [:], fps: Double) -> [EditCaption] {
        guard fps > 0 else { return [] }
        let spoken = Dictionary(grouping: phrases, by: \.recording).mapValues { $0.flatMap(\.words) }.merging(words) { _, all in all }
        return pieces.indices.flatMap { number -> [EditCaption] in
            let piece = pieces[number], from = Double(piece.first) / fps, to = Double(piece.end) / fps
            guard let sound = sounds[piece.recording], let said = spoken[piece.recording] else { return [] }
            // Only the words nearby, or a long recording would be gone through whole for every piece.
            var near = said.filter { $0.end > from - 1 && $0.start < to + 1 }
            for index in near.indices { near[index].end = min(near[index].end, near[index].start + longestWord) }
            let lines = sentences(CaptionBuilder.inched(CaptionBuilder.words(near, from: from, to: to)))
            var wanted = [(start: Double, end: Double, text: String)]()
            for (index, line) in lines.enumerated() {
                guard isFaint(EditStretch(start: max(from, line[0].start), end: min(to, line[line.count - 1].end)), in: sound), !saysNothing(line) else { continue }
                // "I" and a cut, and "mean it" is gone. Of twenty such words in the two vlogs the author captioned three.
                if index == lines.count - 1, line.count == 1, !EditWords.endsSentence(line[0].text), let next = near.first(where: { $0.start >= line[0].end - 0.001 }), next.start - line[0].end < CaptionBuilder.pause { continue }
                // A caption keeps off what somebody says before and after it.
                let before = index > 0 ? lines[index - 1].last?.end ?? from : from
                let after = index + 1 < lines.count ? lines[index + 1][0].start : to
                let parts = CaptionBuilder.phrases(withoutFalseStarts(line))
                for (place, part) in parts.enumerated() {
                    wanted.append((max(before, part[0].start - lead), min(after, part[part.count - 1].end + tail),
                                   wording(part, opens: place == 0, closes: place == parts.count - 1, inOpening: piece.isOpening)))
                }
            }
            return placed(wanted, from: from, to: to).compactMap { caption in
                let first = max(piece.first, Int((caption.start * fps).rounded())), end = min(piece.end, Int((caption.end * fps).rounded()))
                return end > first ? EditCaption(piece: number, first: first, end: end, text: caption.text) : nil
            }
        }
    }

    /// Captions one after another between two cuts: each long enough to be read, and no flicker.
    private static func placed(_ wanted: [(start: Double, end: Double, text: String)], from: Double, to: Double) -> [(start: Double, end: Double, text: String)] {
        var out = wanted, free = from
        // Where there is no room for that, they share what there is.
        let least = min(Self.least, (to - from) / Double(max(1, wanted.count)))
        for index in out.indices {
            // From here on the time before the cut belongs to the captions after this one. A word right before a cut would
            // have its caption for a frame or two, or none at all.
            let latest = to - least * Double(out.count - 1 - index)
            let start = max(free, min(wanted[index].start, latest - least))
            out[index].start = start - free < flicker ? free : start
            let next = index + 1 < out.count ? min(latest, max(wanted[index + 1].start, out[index].start + least)) : to
            let end = max(wanted[index].end, out[index].start + shortest)
            out[index].end = next - end < flicker ? next : end
            free = out[index].end
        }
        return out
    }

    // MARK: Wording

    /// A line with nothing in it but "uh", "okay" or the first word of a sentence, or with nothing but what Whisper likes to make of silence. Among the author's
    /// 456 captions there is one such line, a "Thank you.", while "Hm?" and "Huh?" stand there more than once, and "Yes." often.
    private static func saysNothing(_ line: [SpokenWord]) -> Bool {
        let said = EditWords.plain(CaptionBuilder.text(line))
        if ["thank you", "thank you very much", "thanks for watching", "thank you for watching"].contains(said.joined(separator: " ")) { return true }
        if line.contains(where: { $0.text.contains("?") }) { return false }
        return line.count == 1 && opens(line[0]) || said.allSatisfy { ["uh", "um", "uhm", "umm", "er", "erm", "mm", "hm", "hmm", "mhm", "okay", "ok"].contains($0) }
    }

    /// A line without its false starts: "We- we found it" is "We found it". What is heard for a cut has every one of them
    /// (`EditListener.manner`), and none of the author's captions has any. Only a try that is said again at once goes, and
    /// its time goes to the words that follow.
    private static func withoutFalseStarts(_ line: [SpokenWord]) -> [SpokenWord] {
        var out = [SpokenWord](), began: Double?
        for (index, word) in line.enumerated() {
            out.append(word)
            if let start = began { out[out.count - 1].start = start; began = nil }
            guard let sign = word.text.last, "-–—".contains(sign), let count = again(out[...], line[(index + 1)...]) else { continue }
            began = out[out.count - count].start
            out.removeLast(count)
        }
        return out
    }

    /// The words of a caption, as the author writes them: a capital where a sentence begins, dots where one breaks off, and
    /// no comma that nothing follows.
    private static func wording(_ words: [SpokenWord], opens: Bool, closes: Bool, inOpening: Bool) -> String {
        var text = CaptionBuilder.text(words.map { word in
            var word = word
            word.text = starred(word.text, inOpening: inOpening)
            return word
        })
        if opens { text = CaptionBuilder.opened(text) }
        if let last = text.last {
            if "-–—".contains(last) { text = text.dropLast() + "..." } else if closes, last == "," { text = text.dropLast() + "." }
        }
        return CaptionBuilder.quoted(text, inched: true)
    }

    /// A new wording for a caption, written like the others: in quotation marks, and with stars in a word that gets a tone.
    static func quoted(_ text: String, inOpening: Bool) -> String {
        CaptionBuilder.quoted(text.split(separator: " ").map { starred(String($0), inOpening: inOpening) }.joined(separator: " "))
    }

    /// A word that gets a tone is not spelled out in the caption either. The author puts stars in its middle.
    private static func starred(_ word: String, inOpening: Bool) -> String {
        guard EditBleep.hides(word, inOpening: inOpening) else { return word }
        let middle = Set(word.indices.filter { word[$0].isLetter }.dropFirst().dropLast())
        return String(word.indices.map { middle.contains($0) ? "*" : word[$0] })
    }

    // MARK: Writing the project file

    /// What stands for the title in a project file.
    private static let effectID = "caption"
    /// The title captions are made with, as a line for the resources of a project file that has any. Only its uid and not where
    /// its file is: Final Cut finds it by that, and the path would tell the name of the person's home folder.
    static let effect = "        <effect id=\"\(effectID)\" name=\"SF Outline\" uid=\"\(TitleArchive.effectID)\"/>\n"
    /// The role Final Cut gives captions of its own making, and the one the helper's other captions have.
    private static let role = "subtitles.en-US"

    /// The title's settings as Final Cut writes them out, all of them the title's own: centred at the foot of the picture, inside
    /// margins the words shrink to fit.
    private static let settings: [(name: String, key: String, value: String)] = [
        ("Layout Method", "2/314", "1 (Paragraph)"),
        ("Left Margin", "2/323", "-1720"),
        ("Right Margin", "2/324", "1720"),
        ("Top Margin", "2/325", "840"),
        ("Bottom Margin", "2/326", "-992"),
        ("Alignment", "2/354/3336617498/401", "1 (Center)"),
        ("Line Spacing", "2/354/3336617498/404", "-16"),
        ("Anchor Point", "2/357", "1 (Word)"),
        ("Auto-Shrink", "2/370", "3 (To All Margins)"),
        ("Alignment", "2/373", "0 (Left) 2 (Bottom)"),
        ("Anchor Position", "2/375", "1 (Center)"),
        ("Color", "4/3336675231/1007/1008", "0.5 0.5 0.5"),
        ("Animate", "4/3336675231/201/203", "2 (Word)"),
        ("Spread", "4/3336675231/201/204", "0"),
        ("Apply Speed", "4/3336675231/201/211", "2 (Per Object)"),
        ("Range", "4/3336675231/201/229/230", "4 (Word)"),
        ("End Index", "4/3336675231/201/229/232", "1000"),
        ("Source Object", "4/3336698814/201", "3336674846"),
        ("Source Object", "4/3337240859/201", "3337240802"),
        ("Custom Mix", "4/3337240859/207", "0"),
    ]

    /// How the words of a title look, as a project file says it. All captions of a project look the same, and the font is looked up
    /// once for all of them. Again for each of 8,000 it took up to a quarter of a second.
    struct Look {
        fileprivate let attributes: String, settings: String

        /// `share` is how much of the title's width the project's frame shows (`CaptionStyle.share`).
        init(_ style: CaptionStyle, share: Double = 1) {
            settings = EditCaptions.settings.map { setting in
                let value = share < 1 && ["Left Margin", "Right Margin"].contains(setting.name) ? String(format: "%g", (Double(setting.value) ?? 0) * share) : setting.value
                return "\(String(repeating: " ", count: 28))<param name=\"\(setting.name)\" key=\"9999/3336674837/3336674846/\(setting.key)\" value=\"\(value)\"/>\n"
            }.joined()
            let size = Double(style.size) / 100 * share.squareRoot()
            // A font that has gone from this Mac gives way to the title's own, as in the helper's other captions.
            let name = [style.font, CaptionStyle.titleFont].compactMap { $0 }.first(where: CaptionFonts.installed)
            let font = name.flatMap(CaptionFonts.place) ?? (family: "SF Pro Display", style: "Bold")
            let traits = name.flatMap { NSFont(name: $0, size: 12)?.fontDescriptor.symbolicTraits } ?? .bold
            var look = "font=\"\(EditProject.escaped(font.family))\" fontSize=\"\(String(format: "%g", 154.1667 * size))\" fontColor=\"1 1 1 1\""
            if traits.contains(.bold) { look += " bold=\"1\"" }
            if traits.contains(.italic) { look += " italic=\"1\"" }
            // The outline grows and shrinks with the words.
            look += " strokeColor=\"0 0 0 1\" strokeWidth=\"\(String(format: "%g", -18.3333 * size))\" alignment=\"center\" lineSpacing=\"-16\" fontFace=\"\(EditProject.escaped(font.style))\""
            attributes = look
        }
    }

    /// A caption as a title that hangs on its clip, in the lane right above it.
    ///
    /// `id` counts the captions of the project file, since each has a text style of its own. `offset` is where it begins, in the
    /// time of the clip it hangs on, and `start` where the title's own clock stands then. A caption of a clip that is switched
    /// off has to be switched off itself. The author asked for that, and Final Cut does not do it.
    ///
    /// In a storyline a title has no `lane` of its own. `place` moves it away from the foot of the picture and scales it, in
    /// Final Cut's own numbers.
    static func title(_ caption: EditCaption, id: Int, look: Look, lane: Int? = 1, place: (position: String, scale: String)? = nil, offset: String, start: String, duration: String, isOn: Bool) -> String {
        let text = EditProject.escaped(caption.text)
        let edge = String(repeating: " ", count: 24)
        var out = "\(edge)<title ref=\"\(effectID)\"\(lane.map { " lane=\"\($0)\"" } ?? "") offset=\"\(offset)\" name=\"\(text) - SF Outline\" start=\"\(start)\" duration=\"\(duration)\" role=\"\(role)\"\(isOn ? "" : " enabled=\"0\"")>\n"
        out += look.settings
        out += "\(edge)    <text>\n\(edge)        <text-style ref=\"ts\(id)\">\(text)</text-style>\n\(edge)    </text>\n"
        out += "\(edge)    <text-style-def id=\"ts\(id)\">\n\(edge)        <text-style \(look.attributes)/>\n\(edge)    </text-style-def>\n"
        if let place { out += "\(edge)    <adjust-transform position=\"\(place.position)\" scale=\"\(place.scale)\"/>\n" }
        return out + "\(edge)</title>\n"
    }
}
