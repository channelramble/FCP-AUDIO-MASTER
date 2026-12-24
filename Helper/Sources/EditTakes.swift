import Foundation

/// A line of the talk with everything that was said for it: the unit in which the editor looks over a cut.
struct EditLine: Equatable, Codable {
    /// Every try, in the order they were shot, each as the numbers of its phrases.
    var takes: [[Int]]
    /// The one that was picked, by its place in `takes`. Nil when the line went.
    var picked: Int?

    var ids: [Int] { takes.flatMap { $0 } }
}

/// Finds out which phrases are the same line said again.
///
/// Phrases are cut at pauses, so one take of a line can be one phrase and the next one three. What stays is the measure: the
/// good take is nearly always the complete one, and what went is held against it, word by word and in order.
enum EditTakes {
    /// How many spoken phrases away another take may be. Most are within five. Now and then a whole passage is done again, and then
    /// more has to be alike than among neighbors.
    static let reach = 60
    static let close = 14
    /// A line made of several phrases is not longer than this, in seconds and in phrases.
    static let longest = 16.0
    static let most = 5

    /// A spoken phrase as it is compared.
    private struct Said {
        var id: Int
        var recording: Int
        var stretch: EditStretch
        var words: [String]
        /// How much each word says. One that comes again and again in the whole shoot says little.
        var weights: [Double]
        /// It breaks off, and its last word may be half of one.
        var isBroken: Bool
        var stays: Bool
        /// It went, and whoever decided says that it was said only once.
        var isApart = false
        var weight: Double { weights.reduce(0, +) }
        /// A start that was given up after a few words. Nobody wants it by itself.
        var isScrap: Bool { isBroken && words.count <= 4 || words.count <= 1 && !isWhole }
        /// It ends like a sentence.
        var isWhole: Bool
    }

    /// Where a phrase lies in a line: which words of it, and how much of the phrase is found there.
    private struct Match {
        var score: Double
        /// The first and the last word of the other text that is said here too, and the weight that both have in common.
        var from: Int
        var to: Int
        var common: Double
        /// The words in common, counted.
        var count: Int
        /// The weight in common by the word of the other text.
        var shared: [Int: Double]
        /// How many words in a row both begin with.
        var opening: Int
    }

    // MARK: Lines

    /// The lines of a shoot. `once` are the lines that went though they were said only once: whoever has read the whole talk knows better
    /// than a comparison of words that they are no takes of anything.
    static func lines(_ phrases: [EditPhrase], keep: Set<Int>, once: [[Int]] = [], _ style: EditStyle = .tech) -> [EditLine] {
        var spoken = said(phrases, keep: keep)
        guard !spoken.isEmpty else { return [] }
        // Which line a phrase belongs to, and the phrases each line is measured by: those that stay, or the last try of one that went.
        var line = [Int?](repeating: nil, count: spoken.count), measure = [[Int]]()
        func open(_ index: Int) { line[index] = measure.count; measure.append([index]) }
        for index in spoken.indices where spoken[index].stays { open(index) }
        // Each of these is one line, or one for every phrase when it is a long story.
        let index = Dictionary(spoken.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        for cut in once {
            var runs = [[Int]]()
            for at in Set(cut.compactMap { index[$0] }).sorted() where line[at] == nil {
                spoken[at].isApart = true
                if let last = runs.last?.last, last + 1 == at, spoken[last].recording == spoken[at].recording { runs[runs.count - 1].append(at) } else { runs.append([at]) }
            }
            for run in runs {
                guard run.count <= most, seconds(run.map { (spoken[$0].recording, spoken[$0].stretch) }) <= longest else { run.forEach(open); continue }
                for at in run { line[at] = measure.count }
                measure.append(run)
            }
        }
        /// Makes one line of several: another take says them in one go.
        func join(_ lines: Set<Int>) -> Bool {
            let all = lines.flatMap { measure[$0] }.sorted()
            guard all.count <= most, seconds(all.map { (spoken[$0].recording, spoken[$0].stretch) }) <= longest, Set(all.map { spoken[$0].stays }).count == 1,
                  !(all[0]...all[all.count - 1]).contains(where: { spoken[$0].stays && !all.contains($0) }) else { return false }
            let into = lines.min()!
            for other in lines where other != into { measure[other] = [] }
            measure[into] = all
            for index in line.indices { if let own = line[index], lines.contains(own) { line[index] = into } }
            return true
        }
        // From the end, so that every try finds the better one after it, and through that the one that stays: the wording changes a
        // little each time.
        for index in spoken.indices.reversed() where line[index] == nil {
            guard let best = nearest(index, in: spoken, style) else {
                // A start that broke off belongs to what comes after it, whatever became of that.
                if spoken[index].isScrap, style == .tech || spoken[index].isBroken, index + 1 < spoken.count, spoken[index + 1].recording == spoken[index].recording, spoken[index + 1].stretch.start - spoken[index].stretch.end < 12, let next = line[index + 1] { line[index] = next } else { open(index) }
                continue
            }
            // Which phrases hold its words: from the one the text begins with on.
            var word = 0, parts = [(line: Int, share: Double, count: Int)]()
            for at in best.text {
                let own = word..<(word + spoken[at].words.count), inside = best.match.shared.filter { own.contains($0.key) }
                word = own.upperBound
                guard let its = line[at] else { continue }
                let share = inside.values.reduce(0, +) / max(best.match.common, 0.001)
                if let last = parts.last, last.line == its { parts[parts.count - 1] = (its, last.share + share, last.count + inside.count) } else { parts.append((its, share, inside.count)) }
            }
            guard var main = parts.max(by: { $0.share < $1.share })?.line else { open(index); continue }
            let real = Set(parts.filter { $0.share >= 0.25 && $0.count >= 2 }.map(\.line))
            if real.count > 1, join(real) { main = real.min()! }
            line[index] = main
        }

        let given = Dictionary(grouping: spoken.indices) { line[$0]! }
        return measure.enumerated().compactMap { number, own in own.isEmpty ? nil : made(own, others: (given[number] ?? []).filter { !own.contains($0) }, spoken) }.sorted { $0.key < $1.key }.map(\.line)
    }

    /// The phrases that went and are other takes of lines in the video.
    static func retakes(_ phrases: [EditPhrase], _ decision: EditDecision, once: [[Int]]) -> Set<Int> {
        Set(lines(phrases, keep: decision.keep, once: once).filter { $0.picked != nil }.flatMap(\.ids)).subtracting(decision.keep)
    }

    /// How long phrases that follow each other are, with the pauses between them. They can go on in the next clip: somebody has stopped the
    /// camera in the middle of a sentence, and gone on with it after that.
    static func seconds(_ said: [(recording: Int, stretch: EditStretch)]) -> Double {
        var sum = 0.0
        for (index, phrase) in said.enumerated() { sum += phrase.stretch.end - (index > 0 && said[index - 1].recording == phrase.recording ? said[index - 1].stretch.end : phrase.stretch.start) }
        return sum
    }

    /// Whether a text stops in the middle of a word or a thought.
    static func breaksOff(_ text: String) -> Bool { ["-", "–", "—", "...", "…"].contains(where: text.hasSuffix) }

    /// The take that stands for each line: the one that was picked. Of a line that went it is the last one that came to something. A few
    /// words that broke off after it would hide it otherwise.
    static func homes(_ lines: [EditLine], _ phrases: [EditPhrase]) -> [Int] {
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return lines.map { line in
            if let picked = line.picked { return picked }
            let texts = line.takes.map { $0.compactMap { known[$0]?.text }.filter { !$0.isEmpty }.joined(separator: " ") }
            return texts.lastIndex { !breaksOff($0) && $0.split(separator: " ").count >= 3 } ?? max(0, line.takes.count - 1)
        }
    }

    /// For each line the takes that somebody could use in place of the one that stands for it: most of its words are in them, or a good
    /// deal of them and the sentence comes to its end. Everything else is a try that was given up, also where the recognizer wrote no
    /// dash. Of 52 takes the author had put in the place of the one that was picked, 48 pass.
    static func usable(_ lines: [EditLine], _ phrases: [EditPhrase]) -> [[Int]] {
        let spoken = Dictionary(said(phrases, keep: []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return zip(lines, homes(lines, phrases)).map { line, home in
            guard line.takes.count > 1 else { return [0] }
            let text = line.takes[home].compactMap { spoken[$0] }, words = text.flatMap(\.words), weights = text.flatMap(\.weights), whole = weights.reduce(0, +)
            return line.takes.indices.filter { take in
                guard take != home else { return true }
                let own = line.takes[take].compactMap { spoken[$0] }
                guard var one = own.first, let last = own.last, !last.isBroken else { return false }
                (one.words, one.weights, one.isBroken) = (own.flatMap(\.words), own.flatMap(\.weights), false)
                guard !one.words.isEmpty, !words.isEmpty else { return false }
                let common = aligned(one, words, weights)?.common ?? 0
                return common >= 0.6 * whole || (last.isWhole && common >= 0.4 * whole)
            }
        }
    }

    /// Lines that stay and say nearly the same soon after each other: perhaps two takes of one line, and one of them is too many.
    static func doubles(_ phrases: [EditPhrase], keep: Set<Int>, _ style: EditStyle) -> [(Int, Int)] {
        guard style == .tech else { return [] }
        let spoken = said(phrases, keep: keep), stays = spoken.indices.filter { spoken[$0].stays && spoken[$0].words.count >= 4 }
        var out = [(Int, Int)]()
        for (number, one) in stays.enumerated() {
            for other in stays.dropFirst(number + 1).prefix(while: { $0 - one <= close }) {
                guard let there = aligned(spoken[one], spoken[other].words, spoken[other].weights), let back = aligned(spoken[other], spoken[one].words, spoken[one].weights),
                      max(there.score, back.score) >= 0.75, min(there.score, back.score) >= 0.4, there.count >= 4, there.common >= 1.6 else { continue }
                out.append((spoken[one].id, spoken[other].id))
                break
            }
        }
        return out
    }

    private static func said(_ phrases: [EditPhrase], keep: Set<Int>) -> [Said] {
        let spoken = phrases.filter { !$0.isSilent }, words = spoken.map { EditWords.plain($0.text) }
        var count = [String: Int]()
        for line in words { for word in Set(line) { count[word, default: 0] += 1 } }
        let all = Double(max(2, spoken.count)), most = log(1 + all)
        return zip(spoken, words).map { phrase, words in
            Said(id: phrase.id, recording: phrase.recording, stretch: phrase.stretch, words: words, weights: words.map { log(1 + all / Double(count[$0] ?? 1)) / most },
                 isBroken: breaksOff(phrase.text), stays: keep.contains(phrase.id), isWhole: EditWords.endsSentence(phrase.text) && !phrase.text.hasSuffix("..."))
        }
    }

    /// The best match for a phrase that went, among what is said after it and among all that stays nearby: the phrases of the text, and
    /// what they have in common.
    private static func nearest(_ index: Int, in spoken: [Said], _ style: EditStyle) -> (text: [Int], match: Match)? {
        var best: (text: [Int], match: Match, value: Double)?
        let far = style == .tech ? reach : close
        for at in max(0, index - far)..<min(spoken.count, index + far + 1) where at != index && !spoken[at].isApart && (spoken[at].stays || (index + 1...index + close).contains(at)) {
            // A sentence that went over a pause is held against all of it.
            var text = [at], count = spoken[at].words.count
            while let last = text.last, last + 1 < spoken.count, last + 1 != index, !spoken[last + 1].isApart, spoken[last + 1].stays == spoken[at].stays, spoken[last + 1].recording == spoken[at].recording, count < Int(1.6 * Double(spoken[index].words.count)) + 3 {
                text.append(last + 1)
                count += spoken[last + 1].words.count
            }
            guard let match = match(spoken[index], text.map { spoken[$0] }, away: at - index, style) else { continue }
            // What stays comes first, and what is near.
            let value = min(match.score, 1) - 0.006 * Double(abs(at - index)) - (at < index ? 0.05 : 0) + (spoken[at].stays ? 0.1 : 0)
            if value > best?.value ?? 0 { best = (text, match, value) }
        }
        return best.map { ($0.text, $0.match) }
    }

    /// What a phrase has in common with a text, when it is a take of it. `away` is how many phrases later the text begins.
    private static func match(_ phrase: Said, _ text: [Said], away: Int, _ style: EditStyle) -> Match? {
        let words = text.flatMap(\.words), weights = text.flatMap(\.weights)
        guard !phrase.words.isEmpty, !words.isEmpty, let found = aligned(phrase, words, weights) else { return nil }
        let near = abs(away) <= close
        // An "Okay." is no try of anything.
        if phrase.words.count == 1, phrase.isWhole { return nil }
        // An opener on its own, "So-", belongs to what is said next and begins with it.
        if phrase.words.count <= 2 { return found.count == phrase.words.count && found.from == 0 && away > 0 && away <= 6 && (style == .tech || phrase.isBroken) ? found : nil }
        guard found.count >= 3 || (found.count == phrase.words.count && found.from == 0) else { return nil }
        // Out with friends hardly anything is said again. What is alike there are echoes and sayings.
        guard style == .tech else { return away > 0 && away <= 6 && found.score >= 0.7 && found.common >= 1.4 && phrase.words.count <= 2 * words.count ? found : nil }
        let share = found.common / max(min(phrase.weight, text[0].weight), 0.001)
        // Nobody begins two different sentences in a row with the same three words, unless one of them is a new try.
        let opens = near && found.opening >= 3
        return found.score >= (near ? 0.5 : 0.75) && (near || found.count >= 6) || (share >= 0.75 && found.common >= 1.6) || opens || (away > 0 && away <= 3 && found.score >= 0.35) ? found : nil
    }

    /// Holds a phrase against a text word by word, in order, and finds the place where they agree best. What only one of the two
    /// has counts against it.
    private static func aligned(_ phrase: Said, _ words: [String], _ weights: [Double]) -> Match? {
        let rows = phrase.words.count, columns = words.count
        // A recognizer can put down an "&" between two pauses, in which there is no word.
        guard rows > 0, columns > 0 else { return nil }
        var score = [[Double]](repeating: [Double](repeating: 0, count: columns + 1), count: rows + 1)
        var from = [[Int]](repeating: [Int](repeating: 0, count: columns + 1), count: rows + 1)
        var best = (score: 0.0, row: 0, column: 0)
        for row in 1...rows {
            for column in 1...columns {
                let isSame = same(phrase.words[row - 1], words[column - 1], isHalf: phrase.isBroken && row == rows)
                let pair = score[row - 1][column - 1] + (isSame ? (phrase.weights[row - 1] + weights[column - 1]) / 2 : -0.35 * max(phrase.weights[row - 1], weights[column - 1]))
                let skip = score[row - 1][column] - 0.3 * phrase.weights[row - 1], more = score[row][column - 1] - 0.3 * weights[column - 1]
                let value = max(0, pair, skip, more)
                score[row][column] = value
                from[row][column] = value == 0 ? 0 : value == pair ? 1 : value == skip ? 2 : 3
                if value > best.score { best = (value, row, column) }
            }
        }
        guard best.score > 0 else { return nil }
        var (row, column) = (best.row, best.column), shared = [Int: Double](), low = column
        while row > 0, column > 0, from[row][column] != 0 {
            switch from[row][column] {
            case 1:
                if same(phrase.words[row - 1], words[column - 1], isHalf: phrase.isBroken && row == rows) { shared[column - 1] = phrase.weights[row - 1] }
                (row, column) = (row - 1, column - 1)
                low = column
            case 2: row -= 1
            default: column -= 1
            }
        }
        let common = shared.values.reduce(0, +)
        var opening = 0
        while opening < min(rows, columns), same(phrase.words[opening], words[opening], isHalf: phrase.isBroken && opening == rows - 1) { opening += 1 }
        return Match(score: best.score / max(phrase.weight, 0.001), from: shared.keys.min() ?? low, to: shared.keys.max() ?? low, common: common, count: shared.count, shared: shared, opening: opening)
    }

    private static func same(_ one: String, _ other: String, isHalf: Bool) -> Bool {
        if one == other { return true }
        if isHalf, one.count >= 2, other.hasPrefix(one) { return true }
        // "phone" and "phones", "install" and "installed": recognizers hear endings loosely.
        guard one.count >= 4, other.count >= 4 else { return false }
        let (short, long) = one.count <= other.count ? (one, other) : (other, one)
        return long.hasPrefix(short) && long.count - short.count <= 2
    }

    // MARK: Takes

    /// A line out of the phrases that stay for it and the others that say the same. `key` is its place in the shoot.
    private static func made(_ own: [Int], others: [Int], _ spoken: [Said]) -> (key: Int, line: EditLine) {
        let text = own.map { spoken[$0] }
        var takes = [[Int]](), end = 0
        let mine = Set(own)
        for index in others.sorted() {
            let place = aligned(spoken[index], text.flatMap(\.words), text.flatMap(\.weights))
            let from = place?.from ?? 0, to = place?.to ?? 0
            if let last = takes.last?.last, !(last + 1..<index).contains(where: { mine.contains($0) }), index - last == 1, spoken[last].recording == spoken[index].recording,
               spoken[index].stretch.start - spoken[last].stretch.end < 8, from >= end {
                takes[takes.count - 1].append(index)
            } else { takes.append([index]) }
            end = to + 1
        }
        takes.append(own)
        takes.sort { $0[0] < $1[0] }
        return (own[0], EditLine(takes: takes.map { $0.map { spoken[$0].id } }, picked: spoken[own[0]].stays ? takes.firstIndex(of: own) : nil))
    }
}
