import Foundation

/// A stretch of a recording, in seconds from the start of its file.
struct EditStretch: Equatable, Codable {
    var start: Double
    var end: Double
    var length: Double { max(0, end - start) }

    /// How much of this stretch lies in another.
    func shared(with other: EditStretch) -> Double { max(0, min(end, other.end) - max(start, other.start)) }
}

/// How loud a recording is, hundredth of a second by hundredth, and where in it something sounds.
///
/// The line between sound and silence is drawn for each recording by itself: halfway between its quiet and its voice, never
/// more than 24 dB under the voice and at least 8 dB over the quiet. A desk with a fan and a flat with the window open
/// need no setting that way. It is the rule of the author's own silence remover, which had proved itself on these recordings.
struct EditSound {
    static let step = 0.01

    var levels: [Float]
    private(set) var quiet: Float = -90
    private(set) var voice: Float = -20
    private(set) var threshold: Float = -45

    init(levels: [Float]) {
        self.levels = levels
        // Nothing at all is not the quiet of a room. The sound of a phone's film can begin half a second after its picture,
        // and in a short one that alone would be taken for the quiet.
        let sorted = levels.filter { $0 > -96 }.sorted()
        guard sorted.count >= 20 else { return }
        quiet = sorted[Int(0.02 * Double(sorted.count))]
        voice = sorted[Int(0.99 * Double(sorted.count - 1))]
        threshold = max(max((quiet + voice) / 2, voice - 24), quiet + 8)
    }

    var seconds: Double { Double(levels.count) * Self.step }

    /// The stretches in which something sounds. Pauses shorter than `join` do not divide one, and one shorter than `least` is
    /// a click, not a sound.
    func runs(join: Double = 0.30, least: Double = 0.04) -> [EditStretch] {
        var found = [(first: Int, end: Int)]()
        var index = 0
        let gap = Int((join / Self.step).rounded())
        while index < levels.count {
            guard levels[index] > threshold else { index += 1; continue }
            var end = index
            while end < levels.count, levels[end] > threshold { end += 1 }
            if let last = found.last, index - last.end < gap { found[found.count - 1].end = end } else { found.append((index, end)) }
            index = end
        }
        let shortest = Int((least / Self.step).rounded())
        return found.filter { $0.end - $0.first >= shortest }.map { EditStretch(start: Double($0.first) / 100, end: Double($0.end) / 100) }
    }

    /// The mean level of what sounds in a stretch, and its loudest moment, both against the recording's voice. In a faint one
    /// everything counts, because nothing there is loud enough to be sound.
    func level(in stretch: EditStretch, faint: Bool = false) -> (mean: Float, peak: Float) {
        let first = max(0, Int(stretch.start / Self.step + 0.5)), end = min(levels.count, Int(stretch.end / Self.step + 0.5))
        guard end > first else { return (-60, -60) }
        var sum: Float = 0, count: Float = 0, peak: Float = -200
        for level in levels[first..<end] {
            if faint || level > threshold { sum += level; count += 1 }
            peak = max(peak, level)
        }
        return (count > 0 ? sum / count - voice : -60, peak - voice)
    }

    // MARK: Words in the sound

    /// Puts the times of words right that a recognizer drew out over a silence. The last word before a pause often gets the
    /// whole pause as well, and the first one after it sometimes does: "fine" for four seconds. Such a word lies in the run of
    /// sound that holds its beginning or its end. Left alone, it counts as far from any sound, and one in ninety was lost.
    func settled(_ words: [SpokenWord]) -> [SpokenWord] {
        guard words.contains(where: { $0.end - $0.start > 0.8 }) else { return words }
        let runs = self.runs(), near = 0.15
        /// The run a moment lies in, or nearly.
        func run(at moment: Double) -> EditStretch? {
            let index = Self.first(of: runs) { moment <= $0.end + near }
            return index < runs.count && runs[index].start - near <= moment ? runs[index] : nil
        }
        return words.map { word in
            guard word.end - word.start > 0.8 else { return word }
            let whole = EditStretch(start: word.start, end: word.end)
            var head = run(at: word.start), tail = run(at: word.end)
            if let one = head, let other = tail, one != other { if one.shared(with: whole) >= other.shared(with: whole) { tail = nil } else { head = nil } }
            var word = word
            if let head { if head != tail { word.end = max(word.start + 0.1, min(word.end, head.end)) } }
            else if let tail { word.start = min(word.end - 0.1, max(word.start, tail.start)) }
            else if let inside = runs[Self.first(of: runs) { $0.start > whole.start }...].prefix(while: { $0.end < whole.end }).max(by: { $0.length < $1.length }) { (word.start, word.end) = (inside.start, inside.end) }
            return word
        }
    }

    /// The first of some runs for which something is true that is true for all after it as well.
    static func first(of runs: [EditStretch], where isTrue: (EditStretch) -> Bool) -> Int {
        var low = 0, high = runs.count
        while low < high {
            let middle = (low + high) / 2
            if isTrue(runs[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// The nearest of some runs to a point in time, and how far away it is.
    static func nearest(_ point: Double, in runs: [EditStretch]) -> (index: Int, away: Double) {
        guard !runs.isEmpty else { return (0, .infinity) }
        let next = first(of: runs) { $0.end >= point }
        func away(_ index: Int) -> Double { max(runs[index].start - point, point - runs[index].end, 0) }
        guard next < runs.count else { return (next - 1, away(next - 1)) }
        return next > 0 && away(next - 1) <= away(next) ? (next - 1, away(next - 1)) : (next, away(next))
    }

    /// How far a word may be from a run of sound and still belong to it: recognizers place words a little loosely.
    static let reach = 0.5

    /// Lines said so quietly that the recording's own measure takes them for silence: a friend across the room, a remark under
    /// the breath. They are made of the words that none of the runs is near. Of two days with friends the author had kept a
    /// quarter of these lines, and captioned most of them.
    func faint(_ words: [SpokenWord], beside runs: [EditStretch]) -> [(stretch: EditStretch, words: [SpokenWord])] {
        /// A line lies between two runs and never touches them. `gap` is how many runs come before it.
        var lines = [(gap: Int, words: [SpokenWord])]()
        for word in words {
            let middle = (word.start + word.end) / 2
            guard Self.nearest(middle, in: runs).away >= Self.reach else { continue }
            let gap = Self.first(of: runs) { $0.start > middle }
            if let line = lines.last, line.gap == gap, let last = line.words.last, word.start - last.end < 0.6 { lines[lines.count - 1].words.append(word) } else { lines.append((gap, [word])) }
        }
        return lines.compactMap { gap, line in
            let low = gap > 0 ? Int((runs[gap - 1].end / Self.step).rounded()) : 0, high = gap < runs.count ? Int((runs[gap].start / Self.step).rounded()) : levels.count
            let first = max(low, Int((line[0].start - 0.2) / Self.step)), last = min(high, max(first + 3, Int((line[line.count - 1].end + 0.2) / Self.step)))
            guard last - first >= 3 else { return nil }
            // No louder than the quiet itself: nothing was said there. Recognizers make up words in silence.
            let around = levels[first..<last], loud = around.sorted()[Int(0.8 * Double(around.count - 1))]
            guard loud - quiet > 4 else { return nil }
            // Its own line between sound and silence, since the recording's is above it.
            let border = max(quiet + 3, (quiet + loud) / 2)
            guard let from = around.firstIndex(where: { $0 > border }), let to = around.lastIndex(where: { $0 > border }), to + 1 - from >= 10 else { return nil }
            return (EditStretch(start: Double(from) / 100, end: Double(to + 1) / 100), line)
        }
    }

    /// The quietest moment between two points, for a cut that has to fall inside sound.
    func quietest(from start: Double, to end: Double) -> Double {
        let first = max(0, Int(start / Self.step)), last = min(levels.count - 1, Int(end / Self.step))
        guard last > first else { return (start + end) / 2 }
        var best = first, low = Float.greatestFiniteMagnitude
        for index in first...last {
            // Over three hundredths, or a single dip in the middle of a vowel would win.
            let around = levels[max(0, index - 1)...min(levels.count - 1, index + 1)]
            let level = around.reduce(0, +) / Float(around.count)
            if level < low { low = level; best = index }
        }
        return Double(best) * Self.step + Self.step / 2
    }
}

/// A run of sound between two pauses, with what is said in it. The unit in which a cut is decided.
struct EditPhrase: Equatable, Codable {
    /// Counted over the whole shoot, from 1. This is the number the transcript shows.
    var id: Int
    /// The recording it is in, counted from 0.
    var recording: Int
    /// Where it lies in the recording's file, in seconds.
    var stretch: EditStretch
    var words: [SpokenWord]
    /// The pause before it and the one after it, up to the ends of what is in the project.
    var before: Double
    var after: Double
    /// How loud its sound is on average, and at its loudest, against the recording's voice, in dB.
    var level: Float
    var peak: Float

    var text: String { words.map(\.text).joined(separator: " ") }
    var isSilent: Bool { words.isEmpty }
    /// Well under the voice: someone further away, or half swallowed.
    var isQuiet: Bool { level < -14.5 }

    /// A recording as phrases. A word belongs to the run of sound its middle lies in, or to the nearest within half a second:
    /// recognizers place words a little loosely. Words further from any sound are quiet lines of their own. Only what lies
    /// inside `within` counts, which is what of the file is in the project, in order.
    static func phrases(of sound: EditSound, words: [SpokenWord], recording: Int, within: [EditStretch]? = nil, ends: Double = wordless, from first: Int) -> [EditPhrase] {
        let runs = sound.runs(), start = within?.first?.start ?? 0, end = within?.last?.end ?? sound.seconds
        // Parts that touch are one. The blade that parted them left everything there.
        let parts = within?.reduce(into: [EditStretch]()) { parts, part in
            if let last = parts.last, part.start - last.end < 0.01 { parts[parts.count - 1].end = max(last.end, part.end) } else { parts.append(part) }
        }
        var said = [[SpokenWord]](repeating: [], count: runs.count)
        // What is far from the project is not looked at. A file can be in it four hundred times, a few seconds each time.
        for word in words where word.end > start - 1 && word.start < end + 1 {
            let near = EditSound.nearest((word.start + word.end) / 2, in: runs)
            if near.away < EditSound.reach { said[near.index].append(word) }
        }
        var lines = [(stretch: EditStretch, words: [SpokenWord], isFaint: Bool)]()
        for (run, words) in zip(runs, said) {
            for piece in pieces(run, words, of: parts) { lines += divided(piece.stretch, words: piece.words, sound: sound, ends: ends).map { ($0.stretch, $0.words, false) } }
        }
        for line in sound.faint(words, beside: runs) {
            for piece in pieces(line.stretch, line.words, of: parts) where !piece.words.isEmpty { lines += divided(piece.stretch, words: piece.words, sound: sound, ends: ends).map { ($0.stretch, $0.words, true) } }
        }
        lines.sort { $0.stretch.start < $1.stretch.start }
        return lines.indices.map { index in
            let line = lines[index], level = sound.level(in: line.stretch, faint: line.isFaint)
            return EditPhrase(id: first + index, recording: recording, stretch: line.stretch, words: line.words,
                              before: max(0, line.stretch.start - (index > 0 ? lines[index - 1].stretch.end : start)),
                              after: max(0, (index + 1 < lines.count ? lines[index + 1].stretch.start : end) - line.stretch.end),
                              level: level.mean, peak: level.peak)
        }
    }

    /// What of a run of sound is in the project, with the words that are said there. The blade can fall in the middle of a
    /// sentence. A word whose middle is on the far side of it by more than recognizers are wrong is not in the project.
    private static func pieces(_ run: EditStretch, _ words: [SpokenWord], of parts: [EditStretch]?) -> [(stretch: EditStretch, words: [SpokenWord])] {
        guard let parts else { return [(run, words)] }
        let found = parts[EditSound.first(of: parts) { $0.end > run.start }...].prefix { $0.start < run.end }.compactMap { part in
            let piece = EditStretch(start: max(run.start, part.start), end: min(run.end, part.end))
            return piece.length >= 0.04 - 1e-9 ? piece : nil
        }
        if found.count == 1, found[0] == run { return [(run, words)] }
        guard !found.isEmpty else { return [] }
        var said = [[SpokenWord]](repeating: [], count: found.count)
        for word in words {
            let near = EditSound.nearest(min(max((word.start + word.end) / 2, run.start), run.end), in: found)
            if near.away < 0.15 { said[near.index].append(word) }
        }
        return Array(zip(found, said))
    }

    /// Noise in which nobody says anything for so many seconds is a sound of its own.
    static let wordless = 5.0

    /// The same for noise before the first word of a line, or after its last: hands at work, a machine, a film that runs. At the
    /// desk two seconds of it are no part of the line. Out with friends there is always noise, and recognizers miss half of what a
    /// crowd says in it.
    static func ends(_ style: EditStyle) -> Double { style == .tech ? 2 : wordless }

    /// In a loud place there is no pause: a street, a shop, a car. One run of sound can last for minutes there, and nobody
    /// can say of it as a whole that it stays or goes. A run longer than eight seconds is cut at the ends of its sentences,
    /// or, where none comes for ten seconds, at the widest gap between two words, and always at the quietest spot there.
    /// Of a night out in the city nearly half the time lay in such runs, and the author had used only a part of two in five.
    ///
    /// Where there are no words for five seconds, the noise is parted from the line before it and the one after it, or an
    /// "Okay." would keep a minute of engine. That happened 14 times in the author's 19,000 phrases, and none of them had
    /// more than a tenth of that noise in the finished video. One of 4.6 seconds was in it nearly whole. At the two ends of a line
    /// `ends` says how long it may be.
    static func divided(_ run: EditStretch, words: [SpokenWord], sound: EditSound, ends: Double = wordless) -> [(stretch: EditStretch, words: [SpokenWord])] {
        guard run.length > min(8, ends), !words.isEmpty else { return [(run, words)] }
        var out = [(stretch: EditStretch, words: [SpokenWord])](), said = [SpokenWord](), start = run.start, end = run.start
        /// Ends the line that has been said so far, somewhere quiet right after its last word.
        func close() {
            guard !said.isEmpty else { return }
            let cut = min(max(sound.quietest(from: end - 0.04, to: end + 0.6), start + 0.05), run.end - 0.05)
            out += sentences(EditStretch(start: start, end: cut), words: said, sound: sound)
            (start, said) = (cut, [])
        }
        for (index, word) in words.enumerated() {
            // Recognizers draw a word out over a noise. Nobody takes a second and a half for one.
            let isDrawn = word.end - word.start > 1.5
            let from = index == 0 && isDrawn && words.count > 1 && words[1].start - word.end < 0.5 ? word.end - 0.6 : word.start
            if from - end >= (index == 0 ? ends : wordless) {
                close()
                let cut = min(sound.quietest(from: from - 0.6, to: from + 0.04), run.end - 0.05)
                out.append((EditStretch(start: start, end: cut), []))
                start = cut
            }
            said.append(word)
            end = max(end, index == words.count - 1 && isDrawn ? word.start + 0.6 : word.end)
        }
        guard run.end - end >= ends else { return out + sentences(EditStretch(start: start, end: run.end), words: said, sound: sound) }
        close()
        return out + [(EditStretch(start: start, end: run.end), [])]
    }

    /// The part of `divided` that goes by sentences.
    private static func sentences(_ run: EditStretch, words: [SpokenWord], sound: EditSound) -> [(stretch: EditStretch, words: [SpokenWord])] {
        guard run.length > 8, words.count > 1 else { return [(run, words)] }
        var out = [(stretch: EditStretch, words: [SpokenWord])]()
        var start = run.start, first = 0, index = 0
        while index < words.count - 1 {
            let ends = EditWords.endsSentence(words[index].text)
            var at: Int?
            if ends, words[index].end - start >= 2.5, run.end - words[index + 1].start >= 1.2 { at = index }
            else if words[index + 1].end - start > 10, run.end - words[index + 1].start >= 1.2 {
                at = (first...index).filter { words[$0].end - start >= 2.5 }.max { a, b in
                    let one = words[a + 1].start - words[a].end, other = words[b + 1].start - words[b].end
                    return abs(one - other) < 0.005 ? a < b : one < other
                }
            }
            if let at {
                let cut = min(max(sound.quietest(from: words[at].end - 0.04, to: words[at + 1].start + 0.04), start + 0.05), run.end - 0.05)
                out.append((EditStretch(start: start, end: cut), Array(words[first...at])))
                start = cut
                first = at + 1
                index = at + 1
            } else { index += 1 }
        }
        out.append((EditStretch(start: start, end: run.end), Array(words[first...])))
        return out
    }
}

/// Comparing what was said: small letters, no punctuation.
enum EditWords {
    static func plain(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        return String(String.UnicodeScalarView(lowered.unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "'" ? scalar : " "
        })).split(separator: " ").map(String.init)
    }

    /// Whether a sentence is over with this word.
    static func endsSentence(_ word: String) -> Bool {
        word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)] ")).last.map { ".?!…。？！؟।۔".contains($0) } ?? false
    }

    /// How many words two lines have in common in the same order.
    static func common(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = [Int](repeating: 0, count: b.count + 1)
        for word in a {
            var next = [0]
            next.reserveCapacity(b.count + 1)
            for (index, other) in b.enumerated() { next.append(word == other ? row[index] + 1 : max(row[index + 1], next[index])) }
            row = next
        }
        return row[b.count]
    }

    /// For each phrase the later one that says the most of it again, and how much of it: the mark in the transcript. Up to
    /// fourteen phrases ahead, a sentence that went over a pause counted together.
    static func again(_ lines: [[String]], ahead: Int = 14) -> [(share: Double, at: Int)?] {
        lines.indices.map { index in
            let own = lines[index]
            guard !own.isEmpty else { return nil }
            var best = 0.0, place: Int?
            for later in lines.indices.dropFirst(index + 1).prefix(ahead) {
                var said = [String]()
                for next in lines.indices.dropFirst(later).prefix(3) {
                    said += lines[next]
                    if Double(said.count) >= 1.6 * Double(own.count) + 3 { break }
                }
                let share = Double(common(own, Array(said.prefix(Int(1.8 * Double(own.count)) + 4)))) / Double(own.count)
                if share > best + 1e-9 { best = share; place = later }
            }
            return place.map { (best, $0) }
        }
    }
}

/// The shoot as text, for whoever decides what stays.
struct EditTranscript {
    struct Recording {
        var name: String
        var seconds: Double
    }
    var recordings: [Recording]
    var phrases: [EditPhrase]

    /// The transcript: a heading for every recording, a line for every phrase, runs of wordless sounds on one line.
    ///
    ///     == clip 3, IMG_0002, 76 s
    ///        61 9.8 +1.4 3.0s | So the first thing I did was charge it overnight
    ///        62 14.4 +1.6 0.6s [again at #63] | And then-
    ///           ~ sounds without words #64-66, 18.0-21.3
    var text: String {
        var lines = [String]()
        var silent = [EditPhrase]()
        var last = -1
        let again = EditWords.again(phrases.map { EditWords.plain($0.text) })
        func one(_ value: Double) -> String { String(format: "%.1f", value) }
        func flush() {
            guard let first = silent.first, let end = silent.last else { return }
            let sum = silent.reduce(0) { $0 + $1.stretch.length }
            lines.append(sum > 1.5 || silent.count > 1
                ? "      ~ sounds without words #\(first.id)-\(end.id), \(one(first.stretch.start))-\(one(end.stretch.end))"
                : "      ~ a sound #\(first.id), \(one(first.stretch.start))")
            silent = []
        }
        for (index, phrase) in phrases.enumerated() {
            if phrase.recording != last {
                flush()
                last = phrase.recording
                let recording = recordings[phrase.recording]
                lines.append("\n== clip \(phrase.recording + 1), \(recording.name), \(String(format: "%.0f", recording.seconds)) s")
            }
            guard !phrase.isSilent else { silent.append(phrase); continue }
            flush()
            var line = String(repeating: " ", count: max(0, 5 - String(phrase.id).count)) + "\(phrase.id) \(one(phrase.stretch.start)) +\(one(phrase.before)) \(one(phrase.stretch.length))s"
            if phrase.isQuiet { line += " quiet" }
            if let found = again[index], found.share >= 0.7 { line += " [again at #\(phrases[found.at].id)]" }
            lines.append(line + " | " + phrase.text)
        }
        flush()
        return lines.joined(separator: "\n") + "\n"
    }
}
