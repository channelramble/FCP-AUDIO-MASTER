import Foundation

/// What the review window lists of a cut, and in which words. The window itself is `ReviewWindow`.
struct ReviewList: Equatable {
    enum View: Int, CaseIterable {
        /// The video from beginning to end. What went is a thin line where it was.
        case video
        /// Only the places that are worth a look.
        case looks
        /// Only the lines that were said more than once.
        case takes
        /// Every line and every shot, false starts and all.
        case all
    }

    enum Item: Hashable {
        /// The glimpse at the very start.
        case teaser
        case line(Int)
        /// Lines that went between two that are in the video, as one thin row. They are named by the first of them.
        case gap(Int)
        /// Why the lines under it are worth a look. By its number among the places.
        case reason(Int)
    }

    var view = View.video
    /// Only the lines in which this was said, in any of their takes.
    var search = ""
    /// The lines of the gaps that are open. All of them, so that what is left of a gap stays open when a line in its middle comes back.
    var open = Set<Int>()
    /// The lines that came back out of a gap and were taken out again.
    var kept = Set<Int>()

    // MARK: Rows

    func items(_ review: EditReview) -> [Item] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        guard wanted.isEmpty else { return review.rows.indices.filter { Self.holds(review, $0, wanted) }.map(Item.line) }
        switch view {
        case .video:
            var out = Self.hasTeaser(review) ? [Item.teaser] : []
            let gaps = gaps(review)
            for row in review.rows.indices {
                if let gap = gaps[row] { out.append(.gap(row)); if open.contains(row) { out += gap.map(Item.line) } } else if isListed(review, row) { out.append(.line(row)) }
            }
            return out
        case .looks: return review.places.indices.flatMap { [Item.reason($0)] + review.places[$0].rows.map(Item.line) }
        case .takes: return review.rows.indices.filter { review.rows[$0].usable.count > 1 }.map(Item.line)
        case .all: return (Self.hasTeaser(review) ? [Item.teaser] : []) + review.rows.indices.map(Item.line)
        }
    }

    /// What is in the video has a row of its own. So has what the editor has taken out: it stays where it was, so that it can be put back.
    private func isListed(_ review: EditReview, _ row: Int) -> Bool { review.isOn(row) || review.picks.on[row] || kept.contains(row) }

    /// The lines that went between two that are listed, clip by clip, under the first of them. A gap with nothing in it that somebody may
    /// want back is not there at all, unless it was opened before.
    func gaps(_ review: EditReview) -> [Int: [Int]] {
        var out = [Int: [Int]](), gone = [Int](), isShown = false
        func fold() { if isShown, let first = gone.first { out[first] = gone }; (gone, isShown) = ([], false) }
        for row in review.rows.indices {
            guard !isListed(review, row) else { fold(); continue }
            if isShown, let last = gone.last, review.rows[last].recording != review.rows[row].recording { fold() }
            gone.append(row)
            if review.matters[row] || open.contains(row) { isShown = true }
        }
        fold()
        return out
    }

    static func hasTeaser(_ review: EditReview) -> Bool { !review.teasers.isEmpty }

    /// Nobody types the comma that a recognizer has put between two words.
    private static func holds(_ review: EditReview, _ row: Int, _ text: String) -> Bool {
        // One without words is found by the name of its clip, and not by what the list says in place of them.
        if review.rows[row].line.takes.isEmpty { return review.shoot.recordings[review.rows[row].recording].name.localizedCaseInsensitiveContains(text) }
        let plain = EditWords.plain(text).joined(separator: " ")
        return review.rows[row].line.takes.indices.contains { take in
            let words = review.words(row, take: take)
            return words.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil || (plain.contains(" ") && EditWords.plain(words).joined(separator: " ").contains(plain))
        }
    }

    /// How many there are of a kind, for the names of the views.
    static func count(_ view: View, _ review: EditReview) -> Int {
        switch view {
        case .video: return review.rows.indices.filter(review.isOn).count
        case .looks: return review.places.count
        case .takes: return review.rows.filter { $0.usable.count > 1 }.count
        case .all: return review.rows.count
        }
    }

    // MARK: Places

    /// Whether the editor has changed anything at a place, so that it needs no other look.
    static func isSettled(_ review: EditReview, _ place: EditReview.Place) -> Bool { place.rows.contains(where: review.isChanged) }

    /// The place to go to. Forwards it is the next one that nobody has looked at, around the end, and none when all of them are done.
    /// Backwards it is the one before, whether it is done or not. `from` is the place somebody is at, and `row` the line, where that is none.
    static func place(_ review: EditReview, after from: Int?, row: Int?, backwards: Bool = false, isDone: (Int) -> Bool = { _ in false }) -> Int? {
        let count = review.places.count
        guard count > 0 else { return nil }
        // Between two places it is the first one behind the line, or the last one before it.
        let next = row.flatMap { row in review.places.firstIndex { $0.rows[0] >= row } }
        if backwards { return ((from ?? next ?? (row == nil ? 0 : count)) + count - 1) % count }
        let first = from.map { $0 + 1 } ?? next ?? 0
        return (0..<count).map { (first + $0) % count }.first { !isDone($0) }
    }

    /// What can be said to a place: a button's title, and which lines are to be in the video or out of it then. The first one leaves
    /// everything as it was picked.
    struct Answer: Equatable {
        var title: String
        var rows = [Int]()
        var isOn = false
    }

    static func answers(_ place: EditReview.Place) -> [Answer] {
        let rows = place.rows, isOne = rows.count == 1
        switch place.kind {
        case .once: return [Answer(title: "Leave \(isOne ? "It" : "Them") Out"), Answer(title: "Put \(isOne ? "It" : "Them") Back", rows: rows, isOn: true)]
        case .close, .personal: return [Answer(title: "Keep \(isOne ? "It" : "Them")"), Answer(title: "Take \(isOne ? "It" : "Them") Out", rows: rows)]
        case .twice: return [Answer(title: "Keep Both"), Answer(title: "Take Out the First", rows: Array(rows.prefix(1))), Answer(title: "Take Out the Second", rows: Array(rows.suffix(1)))]
        }
    }

    /// The answer that is in force, by its number, whichever take a line has. Nil when only some of the lines were changed.
    static func answer(_ review: EditReview, _ place: EditReview.Place) -> Int? {
        answers(place).indices.first { number in
            let answer = answers(place)[number]
            return place.rows.allSatisfy { review.isOn($0) == (answer.rows.contains($0) ? answer.isOn : review.picks.on[$0]) }
        }
    }

    // MARK: Words

    /// 75 s as "1:15".
    static func clock(_ seconds: Double) -> String { EditReport.clock(max(0, seconds)) }

    /// What stands for a row that has no words of its own.
    static func name(_ review: EditReview, _ row: Int) -> String {
        let own = review.rows[row], clip = "“\(review.shoot.recordings[own.recording].name)”"
        switch own.kind {
        case .line: return review.words(row)
        case .noise: return "Sounds without words"
        case .shot: return own.isWordless ? "\(clip), nobody speaks" : "Nobody speaks here"
        case .mute: return "\(clip), \(review.shoot.recordings[own.recording].isUnheard ? "nothing was heard in it" : "a clip without sound")"
        }
    }

    /// What stands behind a line that was said more than once: "take 2 of 3".
    static func takes(_ review: EditReview, _ row: Int) -> String {
        guard review.rows[row].usable.count > 1, let number = review.rows[row].number(of: review.choices.takes[row]) else { return "" }
        return "take \(number) of \(review.rows[row].usable.count)"
    }

    /// A gap in words: how many lines went, how long they were, and the one that is most likely missed.
    static func folded(_ review: EditReview, _ rows: [Int]) -> (head: String, words: String, why: String) {
        guard let first = rows.first else { return ("", "", "") }
        let named = review.places.compactMap { place -> (row: Int, why: String)? in
            guard case .once(let why) = place.kind, let row = place.rows.first(where: rows.contains) else { return nil }
            return (row, why)
        }.first
        let worth = rows.filter { review.matters[$0] }, shown = named?.row ?? worth.first ?? first
        let seconds = worth.reduce(0) { $0 + review.length(of: $1) }
        return ("cut · \(counted(review, rows))" + (worth.isEmpty ? "" : ", \(clock(max(1, seconds)))"), review.rows[shown].kind == .line ? "“\(name(review, shown))”" : name(review, shown), named?.why ?? "")
    }

    /// "2 lines, 1 shot": what somebody may want back out of a gap, or how many scraps there are when that is all.
    static func counted(_ review: EditReview, _ rows: [Int]) -> String {
        let worth = rows.filter { review.matters[$0] }, lines = worth.filter { review.rows[$0].kind == .line }.count, shots = worth.count - lines
        return worth.isEmpty ? MixReport.count(rows.count, "scrap") : [lines > 0 ? MixReport.count(lines, "line") : "", shots > 0 ? MixReport.count(shots, "shot") : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Why a place is worth a look. Out with friends nearly everything is said only once, and beside a line that has other takes nobody is
    /// told that it has none.
    static func reason(_ review: EditReview, _ place: EditReview.Place) -> String {
        /// A reason comes as a sentence now and then.
        func because(_ why: String) -> String {
            let why = why.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
            return why.isEmpty ? "" : ": \(why)"
        }
        switch place.kind {
        case .once(let why):
            let isUsual = review.style == .vlog || place.rows.contains { review.rows[$0].line.takes.count > 1 }
            return (isUsual ? "Went, and may be missed" : "Went, though it was said only once") + because(why)
        case .close: return "Stayed, and it was a close call"
        case .personal(let why): return "Stayed, and may say something private" + because(why)
        case .twice: return "Both stayed, and they say nearly the same"
        }
    }
}
