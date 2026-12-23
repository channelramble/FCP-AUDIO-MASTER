import Foundation

/// Decides what stays without asking anybody: for footage that is not to leave this Mac, or when no AI tool is on it.
///
/// It understands nothing of what is said. It measures ten things about every phrase, such as how long it is, how loud, how it
/// ends, and above all how much of it is said again soon after. What these mean for a phrase was learned from nine of the
/// author's finished videos laid beside their raw footage, and is in `edit-model.json` as eighty short rows of yes-or-no
/// questions. Tried on each of the nine with what the other eight had taught, it decided 83 % of the time as the author had.
///
/// Four times as many measures did no better, and a second round that saw the first one's answers for the phrases around was not
/// worth its trouble. What counted how the footage lies in files (how many, how long, how far into the shoot) even did harm as
/// soon as it lay differently. And because the footage is private, nothing goes by certain words: whatever was learned about
/// those could be read out of the app. The file holds numbers only.
enum EditModel {
    // MARK: Measuring

    /// How a phrase ends in the transcript. The numbers are the ones the questions were learned with.
    enum Ending: Int { case silent, dots, dash, stop, question, comma, open }

    static func ending(_ text: String) -> Ending {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last else { return .silent }
        if text.hasSuffix("...") || last == "…" { return .dots }
        switch last {
        case "-", "–", "—": return .dash
        case ".", "!": return .stop
        case "?": return .question
        case ",": return .comma
        default: return .open
        }
    }

    /// How many words two lines share from their beginning.
    private static func beginning(_ a: [String], _ b: [String]) -> Int { zip(a, b).prefix { $0 == $1 }.count }

    /// The longest run of words of one line that is in the other just as it stands.
    private static func run(_ a: [String], in b: [String]) -> Int {
        var best = 0, row = [Int](repeating: 0, count: b.count + 1)
        for word in a {
            var next = [Int](repeating: 0, count: b.count + 1)
            for (index, other) in b.enumerated() where word == other { next[index + 1] = row[index] + 1; best = max(best, next[index + 1]) }
            row = next
        }
        return best
    }

    /// How much of each line a later one says again, in the same order, and how many seconds later. It looks twenty lines
    /// ahead, but no further than a minute and a half. A sentence that went over a pause is counted together.
    private static func again(_ lines: [[String]], _ times: [Double]) -> [(share: Double, seconds: Double)] {
        lines.indices.map { index in
            let own = lines[index], length = Double(own.count)
            var best = (share: 0.0, seconds: 0.0)
            for next in lines.indices.dropFirst(index + 1).prefix(20) {
                let seconds = times[next] - times[index]
                guard seconds <= 90 else { break }
                var said = [String]()
                for part in lines[next...].prefix(3) {
                    said += part
                    if Double(said.count) >= 1.6 * length + 3 { break }
                }
                let share = Double(EditWords.common(own, Array(said.prefix(Int(1.8 * length) + 4)))) / length
                if share > best.share + 1e-9 { best = (share, seconds) }
            }
            return best
        }
    }

    /// How long the sentence is that each phrase belongs to, in seconds: phrases with no more than 0.8 s between them are one.
    private static func sentences(_ phrases: [EditPhrase]) -> [Double] {
        var out = [Double]()
        while out.count < phrases.count {
            let first = out.count
            var end = first + 1
            while end < phrases.count, phrases[end].recording == phrases[first].recording, phrases[end].before <= 0.8 { end += 1 }
            out += [Double](repeating: phrases[end - 1].stretch.end - phrases[first].stretch.start, count: end - first)
        }
        return out
    }

    /// What is measured of every phrase, under the names the file has for it.
    static func measures(_ phrases: [EditPhrase], recordings: [EditTranscript.Recording]) -> [[String: Double]] {
        // Lines are compared with lines. The wordless sounds between them are passed over.
        let said = phrases.map { EditWords.plain($0.text) }
        let spoken = phrases.indices.filter { !said[$0].isEmpty }, lines = spoken.map { said[$0] }
        let places = Dictionary(uniqueKeysWithValues: zip(spoken, lines.indices))
        // One clock for the whole shoot, five seconds between two recordings. Of a file that is only partly in the project,
        // `seconds` is that part, while its phrases still lie where they are in the file: it counts from there.
        var first = [Int: Double](), last = [Int: Double](), begins = [Double](), clock = 0.0
        for phrase in phrases { first[phrase.recording] = first[phrase.recording] ?? phrase.stretch.start; last[phrase.recording] = phrase.stretch.end }
        for (index, recording) in recordings.enumerated() {
            let end = last[index] ?? 0, away = end > recording.seconds ? min(first[index] ?? 0, end - recording.seconds) : 0
            begins.append(clock - away)
            clock += max(recording.seconds, end - away) + 5
        }
        let repeated = again(lines, spoken.map { begins[phrases[$0].recording] + phrases[$0].stretch.start })
        let lengths = sentences(phrases)
        return phrases.indices.map { index in
            let phrase = phrases[index], own = said[index], place = places[index]
            let next = place.map { lines[($0 + 1)...].prefix(3) } ?? []
            return [
                "len": phrase.stretch.length,
                // Words in a second.
                "rate": Double(phrase.words.count) / max(0.2, phrase.stretch.length),
                // The pause after it.
                "after": min(20, phrase.after),
                "lvl": Double(phrase.level),
                "ends": Double(ending(phrase.text).rawValue),
                "lineLen": lengths[index],
                "again": place.map { repeated[$0].share } ?? 0,
                "againSec": place.map { repeated[$0].seconds } ?? 0,
                // Beside the three lines after it: how many words one of them begins with alike, as after a false start, and
                // how much of this one is in one of them as it stands.
                "pref3": Double(next.map { beginning(own, $0) }.max() ?? 0),
                "runNext": Double(next.map { run(own, in: $0) }.max() ?? 0) / Double(max(1, own.count)),
            ]
        }
    }

    // MARK: What was learned

    private static let incomplete = CaptionError("FCP Audio Master is incomplete. Reinstall it.")

    /// A question with two ways on, or the answer at the end of a way.
    indirect enum Row {
        case question(about: Int, limit: Double, upTo: Row, over: Row)
        case answer(Double)

        /// From the numbers in the file. A question is what it is about and its limit, then the way on for up to that limit,
        /// then the one for over it. An answer is -1 and what it adds.
        init(_ numbers: inout ArraySlice<Double>, about count: Int) throws {
            guard let about = numbers.popFirst().flatMap({ Int(exactly: $0) }), about < count, let value = numbers.popFirst() else { throw incomplete }
            self = about < 0 ? .answer(value) : .question(about: about, limit: value, upTo: try Row(&numbers, about: count), over: try Row(&numbers, about: count))
        }

        func answer(for values: [Double]) -> Double {
            switch self {
            case .answer(let value): return value
            case .question(let about, let limit, let upTo, let over): return (values[about] <= limit ? upTo : over).answer(for: values)
            }
        }
    }

    /// The file, read.
    struct Learned {
        /// What is asked about. A question names it by its place in this list.
        var features: [String]
        /// A phrase that is likelier than this to be in the video stays.
        var keep: Double
        /// The answers of all rows are added up, beginning here.
        var start: Double
        var rows: [Row]

        init(_ model: Data) throws {
            struct File: Decodable { var features: [String], keep: Double, start: Double, trees: [[Double]] }
            guard let file = try? JSONDecoder().decode(File.self, from: model) else { throw incomplete }
            (features, keep, start) = (file.features, file.keep, file.start)
            rows = try file.trees.map { numbers in
                var numbers = numbers[...]
                return try Row(&numbers, about: file.features.count)
            }
        }

        /// How likely each phrase is to be in the video, from 0 to 1.
        func likelihoods(_ measures: [[String: Double]]) throws -> [Double] {
            try measures.map { measure in
                let values = try features.map { name -> Double in
                    guard let value = measure[name] else { throw incomplete }
                    return value
                }
                return 1 / (1 + exp(-rows.reduce(start) { $0 + $1.answer(for: values) }))
            }
        }
    }

    // MARK: Deciding

    static func decision(_ phrases: [EditPhrase], recordings: [EditTranscript.Recording], bundle: Bundle = .main) throws -> EditDecision {
        guard let file = bundle.url(forResource: "edit-model", withExtension: "json"), let model = try? Data(contentsOf: file) else { throw incomplete }
        return try decision(phrases, recordings: recordings, model: model)
    }

    static func decision(_ phrases: [EditPhrase], recordings: [EditTranscript.Recording], model: Data) throws -> EditDecision {
        let learned = try Learned(model)
        let likely = try learned.likelihoods(measures(phrases, recordings: recordings))
        let stays = mended(likely.map { $0 > learned.keep }, phrases)
        var decision = EditDecision()
        for (index, phrase) in phrases.enumerated() {
            if stays[index] { decision.keep.insert(phrase.id) }
            if (0.4...0.6).contains(likely[index]) { decision.unsure.insert(phrase.id) }
        }
        return decision
    }

    /// Each phrase was judged by itself. This takes out what makes no sense beside what became of its neighbours.
    static func mended(_ stays: [Bool], _ phrases: [EditPhrase]) -> [Bool] {
        var stays = stays
        let said = phrases.map { EditWords.plain($0.text) }
        /// The nearest phrase with words before (-1) or after (1) another, in the same recording.
        func neighbour(_ index: Int, _ step: Int) -> Int? {
            var at = index + step
            while phrases.indices.contains(at), phrases[at].recording == phrases[index].recording {
                if !said[at].isEmpty { return at }
                at += step
            }
            return nil
        }
        // A phrase that breaks off goes with the one it leads into: of 464 that did so before one the author cut, they had kept
        // five. From the end, so that a sentence in three parts goes as a whole. After five seconds nothing is led into any
        // more. Such a line had trailed off and counts by itself.
        for index in phrases.indices.reversed() where stays[index] && [.dots, .dash].contains(ending(phrases[index].text)) {
            if let next = neighbour(index, 1), !stays[next], phrases[next].stretch.start - phrases[index].stretch.end <= 5 { stays[index] = false }
        }
        // A "so" or an "oh" is nothing without the line it belongs to.
        for index in phrases.indices where stays[index] && said[index].count == 1 && said[index][0].filter({ $0.isLetter || $0.isNumber }).count < 4 {
            if ![-1, 1].contains(where: { neighbour(index, $0).map { stays[$0] } ?? false }) { stays[index] = false }
        }
        return stays
    }
}
