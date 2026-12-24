import Foundation

/// One recognized word with its position in the media file, in seconds.
struct SpokenWord: Equatable, Codable {
    var text: String
    var start: Double
    var end: Double
    /// How sure the recognizer is of this word, from 0 to 1.
    var confidence = 1.0
}

/// Turns recognized words into quoted caption titles for one timeline clip.
enum CaptionBuilder {
    /// Longest caption before a sentence is split. Two lines hold about twice this.
    static let maxCharacters = 40
    /// A silence this long starts a new caption.
    static let pause = 0.8

    /// A caption's words between one pair of straight double quotes. Marks that wrap the whole text already come off. Marks
    /// left inside are someone quoting someone else: a pair becomes single quotes, and a mark without a partner is dropped,
    /// being half of a quotation that was divided over two captions. Until 3.4.2 every mark at either end came off, so
    /// one of a pair was lost: He was like, "What?
    /// An inch mark (a 27" monitor) is no quotation mark and stays. When the text is one caption of several, `inched` must
    /// have marked them before it was divided: a quotation from an earlier caption can end in a number here.
    static func quoted(_ text: String, inched: Bool = false) -> String {
        let body = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let (partner, inches) = marked(body, inches: !inched)
        var inside = body.indices
        while let first = inside.first, let last = inside.last {
            if body[first].isWhitespace { inside.removeFirst() } else if body[last].isWhitespace { inside.removeLast() }
            else if first < last, partner[first] == last { inside = inside.dropFirst().dropLast() } else { break }
        }
        let words = String(inside.compactMap { body[$0] == inch ? "\"" : !marks.contains(body[$0]) || inches.contains($0) ? body[$0] : partner[$0] == nil ? nil : "'" })
        return "\"" + words.trimmingCharacters(in: .whitespacesAndNewlines) + "\""
    }

    private static let marks: Set<Character> = ["\"", "“", "”", "„"]
    /// Stands for an inch mark while a clip's words are divided into captions.
    private static let inch: Character = "″"

    /// A clip's words with every inch mark told apart from the quotation marks, by what is said in the whole clip.
    static func inched(_ words: [SpokenWord]) -> [SpokenWord] {
        var body = [Character](), starts = [Int]()
        for (index, word) in words.enumerated() {
            if index > 0 { body += Array(gap(words[index - 1].text, word.text)) }
            starts.append(body.count)
            body += Array(word.text)
        }
        let inches = marked(body, inches: true).inches
        guard !inches.isEmpty else { return words }
        return zip(words, starts).map { word, start in
            var word = word
            word.text = String(word.text.enumerated().map { inches.contains(start + $0.offset) ? inch : $0.element })
            return word
        }
    }

    /// Which quotation marks of a text belong together, and which marks are inches, when those are looked for.
    private static func marked(_ body: [Character], inches wanted: Bool) -> (partner: [Int: Int], inches: Set<Int>) {
        var partner = [Int: Int](), open = [Int](), inches = Set<Int>()
        func leads(_ index: Int) -> Bool { body[..<index].last { !marks.contains($0) }.map { $0.isWhitespace || "([{—–-/".contains($0) } ?? true }
        /// The number right before a mark, as in 6.1" or 5'11". Nil when there is none.
        func number(_ index: Int) -> Double? {
            guard index > 0, body[index - 1].isNumber else { return nil }
            return Double(String(body[..<index].reversed().prefix { $0.isNumber || ".,".contains($0) }.reversed()).replacingOccurrences(of: ",", with: "")) ?? 1
        }
        for index in body.indices where marks.contains(body[index]) {
            // Right after a number it is an inch mark, unless a quotation is open that nothing else closes before the next one
            // begins. Another mark after a number does not count there, because that can be an inch mark itself. A year or a
            // price is no size: He said "get the 27" one from 2019" and left.
            if wanted, let size = number(index), "\"”".contains(body[index]) {
                let later = body.indices[(index + 1)...].filter { marks.contains(body[$0]) }.prefix { !leads($0) }
                if open.isEmpty ? size < 1000 : size < 200 && later.contains(where: { number($0).map { $0 >= 200 } ?? true }) { inches.insert(index); continue }
            }
            // A mark before a word opens and one after a word closes. When the place does not say, the mark itself does.
            let leads = leads(index), ends = body[(index + 1)...].first { !marks.contains($0) }?.isWhitespace ?? true
            let opens = leads != ends ? leads : body[index] == "”" ? false : body[index] == "\"" ? open.isEmpty : true
            if opens { open.append(index) } else if let start = open.popLast() { partner[start] = index; partner[index] = start }
        }
        return (partner, inches)
    }

    /// Below this confidence the recognizer's timing for a word is loose, as with a quiet or distant voice.
    static let unsure = 0.35

    /// The recognizer's tokens as words. Punctuation that arrives as its own token belongs to the word before it, but "&" is a
    /// word.
    static func tidy(_ words: [SpokenWord]) -> [SpokenWord] {
        var all = [SpokenWord]()
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if text != "&", !text.contains(where: { $0.isLetter || $0.isNumber }), var last = all.popLast() {
                last.text += text
                last.end = max(last.end, word.end)
                all.append(last)
            } else {
                all.append(SpokenWord(text: text, start: word.start, end: word.end, confidence: word.confidence))
            }
        }
        return all
    }

    /// A word as it is compared: small letters and digits only. "Don't," and "dont" are the same word.
    static func plain(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// The words of a clip, with the two at its cuts checked against what the clip says when heard with nothing around it.
    ///
    /// The recognizer hears the sentence around a clip, which is how it gets the words right, but the times it gives
    /// are loose: it stretches a short word to three tenths of a second, backwards or forwards, so at a tight cut the
    /// timing cannot say whether the word is in the clip. Heard alone, the clip gets more words wrong but starts and
    /// ends on the words that are really in it. So the words come from the first hearing and the edges from the second:
    /// a word just outside is taken in when the clip alone starts or ends with it, and a word just inside is dropped
    /// when the clip alone starts or ends with its neighbour instead.
    /// Measured on 96 clips whose captions the editor had corrected: first word right on 59 % in place of 48 %.
    static func settle(_ heard: [SpokenWord], alone: [SpokenWord], from start: Double, to end: Double) -> [SpokenWord] {
        let all = tidy(heard)
        let picked = words(heard, from: start, to: end)
        let said = tidy(alone).map { plain($0.text) }.filter { !$0.isEmpty }
        guard let firstPicked = picked.first, let lastPicked = picked.last,
              var first = all.firstIndex(of: firstPicked), var last = all.lastIndex(of: lastPicked), let opening = said.first, let closing = said.last else {
            // Nothing by the timing: what the clip alone says stands.
            return picked.isEmpty ? tidy(alone) : picked
        }
        func word(_ index: Int) -> String { plain(all[index].text) }
        if first > 0, all[first - 1].end > start, word(first - 1) == opening, said.count == 1 || word(first) == said[1] {
            first -= 1
        } else if last > first, word(first) != opening, word(first + 1) == opening, all[first].start < start {
            first += 1
        }
        if last + 1 < all.count, all[last + 1].start < end, word(last + 1) == closing, said.count == 1 || word(last) == said[said.count - 2] {
            last += 1
        } else if last > first, word(last) != closing, word(last - 1) == closing, all[last].end > end {
            last -= 1
        }
        // The times are brought inside the clip, so that nothing later mistakes an edge word for one outside.
        return all[first...last].map { word in
            let from = min(max(word.start, start), end), to = max(min(word.end, end), from)
            return SpokenWord(text: word.text, start: from, end: to, confidence: word.confidence)
        }
    }

    /// Spellings the editor prefers, as "heard: wanted". From the `captionSpellings` setting.
    static var spellings: [String: String] = (UserDefaults.standard.dictionary(forKey: "captionSpellings") as? [String: String]) ?? [:]
    private static let ordinals = ["1st": "first", "2nd": "second", "3rd": "third", "4th": "fourth", "5th": "fifth", "6th": "sixth", "7th": "seventh", "8th": "eighth", "9th": "ninth", "10th": "tenth"]

    /// A word as it is written in a caption: "1st" as "first", and the editor's own spellings. Punctuation and a capital stay.
    static func written(_ text: String) -> String {
        let letters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'’"))
        let scalars = Array(text.unicodeScalars)
        guard let head = scalars.firstIndex(where: { letters.contains($0) }), let tail = scalars.lastIndex(where: { letters.contains($0) }) else { return text }
        let core = String(String.UnicodeScalarView(scalars[head...tail]))
        guard var swap = ordinals[core.lowercased()] ?? spellings[core.lowercased()] else { return text }
        if let first = core.first, first.isUppercase, !(core.first?.isNumber ?? false) { swap = swap.prefix(1).uppercased() + swap.dropFirst() }
        return String(String.UnicodeScalarView(scalars[..<head])) + swap + String(String.UnicodeScalarView(scalars[(tail + 1)...]))
    }

    /// Words that are spoken inside the clip. A word cut by an edit counts when at least half of it is heard.
    static func words(_ words: [SpokenWord], from start: Double, to end: Double) -> [SpokenWord] {
        let all = tidy(words)
        func inside(_ word: SpokenWord) -> Bool {
            let length = word.end - word.start
            let heard = min(word.end, end) - max(word.start, start)
            return length > 0 ? heard >= length / 2 : (word.start >= start && word.start < end)
        }
        guard var first = all.firstIndex(where: inside), var last = all.lastIndex(where: inside) else { return [] }

        // A faintly heard word is timed loosely. When one sits right at the cut and continues the same
        // sentence without a pause, it belongs with its neighbour inside the clip.
        let reach = 0.4, gap = 0.2
        while first > 0 {
            let outside = all[first - 1], edge = all[first]
            guard min(outside.confidence, edge.confidence) < unsure, !endsSentence(outside.text),
                  edge.start - outside.end < gap, outside.end >= start - reach else { break }
            first -= 1
        }
        while last + 1 < all.count {
            let outside = all[last + 1], edge = all[last]
            guard min(outside.confidence, edge.confidence) < unsure, !endsSentence(edge.text),
                  outside.start - edge.end < gap, outside.start <= end + reach else { break }
            last += 1
        }
        return Array(all[first...last])
    }

    /// Groups words into captions: one per sentence, split evenly when a sentence is long.
    static func phrases(_ words: [SpokenWord]) -> [[SpokenWord]] {
        var sentences = [[SpokenWord]]()
        var current = [SpokenWord]()
        for word in words {
            if let last = current.last, word.start - last.end >= pause {
                sentences.append(current)
                current = []
            }
            current.append(word)
            if endsSentence(word.text) {
                sentences.append(current)
                current = []
            }
        }
        if !current.isEmpty { sentences.append(current) }
        return sentences.flatMap(split)
    }

    static func text(_ words: [SpokenWord]) -> String {
        words.map { written($0.text) }.reduce(into: "") { line, word in line += (line.isEmpty ? "" : gap(line, word)) + word }
    }

    /// The beginning of a caption, with a capital letter. An iPhone keeps its small one.
    static func opened(_ text: String) -> String {
        guard let first = text.first, first.isLowercase, !text.prefix(while: { $0 != " " }).contains(where: \.isUppercase) else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// What stands between two words: a space, and nothing between two Chinese or Japanese characters. Korean has spaces.
    private static func gap(_ left: String, _ right: String) -> String {
        func spaceless(_ letter: Unicode.Scalar?) -> Bool {
            switch letter?.value ?? 0 {
            case 0x3000...0x312F, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF9F, 0x20000...0x3FFFF: return true
            default: return false
            }
        }
        return spaceless(left.unicodeScalars.last) && spaceless(right.unicodeScalars.first) ? "" : " "
    }

    private static func endsSentence(_ text: String) -> Bool {
        let closers = CharacterSet(charactersIn: "\"”’')]")
        guard let last = text.trimmingCharacters(in: closers).last else { return false }
        return ".?!…。？！".contains(last)
    }

    private static func split(_ words: [SpokenWord]) -> [[SpokenWord]] {
        guard words.count > 1, text(words).count > maxCharacters else { return [words] }
        let total = text(words).count
        var best = 1
        var bestScore = Double.infinity
        var length = 0
        for index in 1..<words.count {
            length += words[index - 1].text.count + (index > 1 ? gap(words[index - 2].text, words[index - 1].text).count : 0)
            // Prefer the middle of the sentence, and a clause boundary over a bare word gap.
            var score = abs(Double(length) - Double(total) / 2)
            if let mark = words[index - 1].text.last, ",;:—–".contains(mark) { score -= Double(total) * 0.2 }
            if words[index].start - words[index - 1].end >= 0.35 { score -= Double(total) * 0.1 }
            if score < bestScore { bestScore = score; best = index }
        }
        return split(Array(words[..<best])) + split(Array(words[best...]))
    }

    /// Places each caption on the clip's frames. Captions never overlap or leave the clip.
    static func titles(words: [SpokenWord], clipStart: Double, clipFrames: Int, frame: Double) -> [CaptionTitle] {
        let clipEnd = clipStart + Double(clipFrames) * frame
        let groups = phrases(inched(self.words(words, from: clipStart, to: clipEnd)))
        guard !groups.isEmpty, clipFrames > 0, frame > 0 else { return [] }
        func frames(_ seconds: Double) -> Int { Int((seconds / frame).rounded()) }

        var spans = groups.map { group -> (start: Int, end: Int) in
            let start = max(0, min(clipFrames - 1, Int(((group[0].start - clipStart) / frame).rounded(.down))))
            let end = max(start + 1, min(clipFrames, Int(((group[group.count - 1].end - clipStart) / frame).rounded(.up))))
            return (start, end)
        }
        // A caption that starts right after the cut starts on the cut.
        if spans[0].start <= frames(0.25) { spans[0].start = 0 }
        for index in spans.indices {
            if index > 0 { spans[index].start = max(spans[index].start, spans[index - 1].end) }
            spans[index].end = max(spans[index].end, spans[index].start + 1)
            let limit = index + 1 < spans.count ? max(spans[index + 1].start, spans[index].end) : clipFrames
            // Hold each caption briefly, and close short gaps so the words do not flicker.
            let room = limit - spans[index].end
            if room <= frames(index + 1 < spans.count ? 0.6 : 0.75) {
                spans[index].end = limit
            } else {
                spans[index].end += frames(0.25)
            }
            // Keep very short captions readable when there is room after them.
            let short = frames(0.5) - (spans[index].end - spans[index].start)
            if short > 0 { spans[index].end = min(limit, spans[index].end + short) }
            spans[index].end = min(max(spans[index].end, spans[index].start + 1), clipFrames)
        }

        var result = [CaptionTitle]()
        for (index, group) in groups.enumerated() where spans[index].start < clipFrames && spans[index].end > spans[index].start {
            let words = text(group)
            result.append(CaptionTitle(text: quoted(index == 0 ? opened(words) : words, inched: true), startFrame: spans[index].start, frames: spans[index].end - spans[index].start))
        }
        return result
    }
}
