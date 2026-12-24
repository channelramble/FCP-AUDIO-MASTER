import Foundation

/// A cut line by line, and what the editor makes of it before it becomes a project (`ReviewWindow`).
///
/// What was decided is never touched. The changes are kept beside it, so that each can be taken back, and so that the same cut
/// can be opened again another day (`EditReviews`).
struct EditReview {
    /// Something that is in the video or not.
    struct Row: Equatable, Codable {
        enum Kind: String, Codable {
            /// Something that is said, once or many times. Out with friends, a stretch of talk.
            case line
            /// Sounds without words that were picked: a laugh, a phone that starts up.
            case noise
            /// A stretch in which nobody speaks. Nothing says what is to be seen in it, so it is not in the video unless somebody wants it.
            case shot
            /// A clip without sound. It is in the video as a whole.
            case mute
        }
        var kind: Kind
        /// Its takes, by the numbers of their phrases. A shot and a clip without sound have none.
        var line: EditLine
        /// The takes that somebody could use, among them the one that stands for it. The others are false starts.
        var usable = [Int]()
        /// The take that stands for the line: the one that was picked, or the last good one of a line that went. Where that one was shot,
        /// the line is in the video.
        var home = 0
        var recording: Int
        /// Where in the recording the take is that stands for it.
        var stretch: EditStretch
        /// Nobody says a word in the whole clip.
        var isWordless = false

        var wasPicked: Bool { kind == .mute || line.picked != nil }

        /// The number a take goes by, from 1. A false start has none.
        func number(of take: Int) -> Int? { usable.firstIndex(of: take).map { $0 + 1 } }
    }

    /// A place that is worth a look, and why. These are the ones where the author had decided otherwise nearly every second time.
    struct Place: Equatable {
        enum Kind: Equatable {
            /// It went though it was said only once. With the reason that was given.
            case once(String)
            /// It stayed, and it was close.
            case close
            /// It stayed, and says something that may be meant for nobody.
            case personal(String)
            /// Two lines that both stayed and say nearly the same.
            case twice
        }
        var kind: Kind
        /// In order. Lines that belong together are one place, and no line is in two.
        var rows: [Int]

        /// The reason that was given. Nil where none was asked for.
        var why: String? { switch kind { case .once(let why), .personal(let why): return why; default: return nil } }
    }

    /// How long a pause may be that is left as it is.
    enum Pauses: String, Codable, CaseIterable { case short, usual, long }

    /// Everything that can be changed.
    struct Choices: Equatable, Codable {
        /// For every row the take that is in the video when the row is. It stays the same when a line goes and comes back.
        var takes: [Int]
        /// Whether each row is in the video.
        var on: [Bool]
        /// Phrases that are left out of the row they are in.
        var without = Set<Int>()
        /// The phrases that open the video.
        var opening: [Int]
        var pauses = Pauses.usual
        /// The teasers the editor has made. They can be chosen again after another one was tried.
        var teasers: [[Int]]?
    }

    let style: EditStyle
    let shoot: EditShoot
    let phrases: [EditPhrase]
    /// As it was decided.
    let decided: EditDecision
    let rows: [Row]
    let places: [Place]
    /// As it was picked.
    let picks: Choices
    private(set) var choices: Choices
    private var past = [Choices](), future = [Choices]()
    private let known: [Int: EditPhrase]
    /// The row of every phrase.
    let place: [Int: Int]
    /// For every row whether somebody may want it back when it is gone: a line that was finished, one that was named, or a clip in which
    /// nobody speaks. The rest are false starts and "um", and there are hundreds of them.
    let matters: [Bool]

    /// `kept` are the rows and the changes of a cut that was put away (`EditReviews`). The rows are kept with it, because another version
    /// of the helper may put the same phrases together in another way.
    init(_ shoot: EditShoot, phrases: [EditPhrase], decided: EditDecision, style: EditStyle, kept: (rows: [Row], choices: Choices?)? = nil) {
        (self.shoot, self.phrases, self.decided, self.style) = (shoot, phrases, decided, style)
        known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows = kept?.rows ?? Self.rows(shoot, phrases, decided, style)
        place = Dictionary(rows.enumerated().flatMap { number, row in row.line.ids.map { ($0, number) } }, uniquingKeysWith: { first, _ in first })
        places = Self.places(rows, place, phrases, decided, style)
        let named = Set(decided.once.flatMap(\.ids).compactMap { [place] in place[$0] })
        matters = rows.enumerated().map { [known] number, row in named.contains(number) && !row.wasPicked || (row.kind == .shot && row.isWordless) || Self.isFinished(row, known) }
        picks = Choices(takes: rows.map(\.home), on: rows.map(\.wasPicked), opening: decided.opening)
        choices = kept?.choices.flatMap { [rows] in $0.takes.count == rows.count && $0.on.count == rows.count ? $0 : nil } ?? picks
    }

    // MARK: Rows

    /// A stretch without a word is worth a row from this length on, in seconds. Of 1,800 of five seconds and more at the desk the author
    /// had used 30, of 130 in two vlogs 17.
    private static func quiet(_ style: EditStyle) -> Double { style == .tech ? 20 : 4 }

    private static func rows(_ shoot: EditShoot, _ phrases: [EditPhrase], _ decided: EditDecision, _ style: EditStyle) -> [Row] {
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Without a single reason they were named by a comparison of words, on this Mac, and that is what finds the takes as well.
        let read = decided.once.contains { !$0.why.isEmpty } ? decided.once.map(\.ids) : []
        var lines = EditTakes.lines(phrases, keep: decided.keep, once: read, style), noises = [[Int]](), isOpen = false
        if style == .vlog { lines = talks(lines, phrases, decided) } else {
            lines = sentences(lines, phrases, decided)
            breathe(&lines, phrases, decided)
        }
        let taken = Set(lines.flatMap(\.ids)), usable = EditTakes.usable(lines, phrases), homes = EditTakes.homes(lines, phrases)
        func row(_ kind: Row.Kind, _ line: EditLine, _ usable: [Int], _ home: Int) -> Row? {
            var row = Row(kind: kind, line: line, usable: usable, home: home, recording: 0, stretch: EditStretch(start: 0, end: 0))
            let said = line.takes[row.home].compactMap { known[$0] }
            guard let first = said.first else { return nil }
            (row.recording, row.stretch) = (first.recording, EditStretch(start: first.stretch.start, end: said.last { $0.recording == first.recording }?.stretch.end ?? first.stretch.end))
            return row
        }
        var out = lines.indices.compactMap { row(.line, lines[$0], usable[$0], homes[$0]) }
        // Sounds that stay, together as long as no word comes between them.
        for phrase in phrases {
            guard phrase.isSilent, decided.keep.contains(phrase.id), !taken.contains(phrase.id) else { isOpen = isOpen && phrase.isSilent; continue }
            if isOpen, let last = noises.last?.last.flatMap({ known[$0] }), last.recording == phrase.recording { noises[noises.count - 1].append(phrase.id) } else { noises.append([phrase.id]) }
            isOpen = true
        }
        out += noises.compactMap { row(.noise, EditLine(takes: [$0], picked: 0), [0], 0) }
        // Where nobody speaks for a while. What is so short that it stays as a pause is no shot.
        let spoken = Dictionary(grouping: phrases.filter { !$0.isSilent || decided.keep.contains($0.id) }, by: \.recording)
        for (index, recording) in shoot.recordings.enumerated() {
            if recording.isMute { out.append(Row(kind: .mute, line: EditLine(takes: [], picked: nil), recording: index, stretch: EditStretch(start: recording.parts.first?.start ?? 0, end: recording.parts.last?.end ?? 0), isWordless: true)); continue }
            let own = spoken[index] ?? []
            for part in recording.parts {
                let said = own.filter { $0.stretch.end > part.start && $0.stretch.start < part.end }
                for (low, high) in zip([part.start] + said.map(\.stretch.end), said.map(\.stretch.start) + [part.end]) where high - low >= (own.isEmpty ? 1 : quiet(style)) {
                    out.append(Row(kind: .shot, line: EditLine(takes: [], picked: nil), recording: index, stretch: EditStretch(start: low, end: high), isWordless: own.isEmpty))
                }
            }
        }
        return out.sorted { ($0.recording, $0.stretch.start) < ($1.recording, $1.stretch.start) }
    }

    /// Puts a sentence together that was said with a pause in the middle: phrases end at every third of a second without a sound, and
    /// "i5", "9th" and "gen, nice." are no lines. What breaks off stays by itself, because it may be the one word too many, and so does
    /// everything that was said more than once.
    private static func sentences(_ lines: [EditLine], _ phrases: [EditPhrase], _ decided: EditDecision) -> [EditLine] {
        let spoken = phrases.filter { !$0.isSilent }, place = Dictionary(spoken.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let named = Dictionary(decided.once.enumerated().flatMap { number, cut in cut.ids.map { ($0, number) } }, uniquingKeysWith: { first, _ in first }), pause = EditRhythm.of(.tech).pause
        var out = [EditLine]()
        for line in lines {
            guard line.takes.count == 1, let before = out.last, before.takes.count == 1, (before.picked == nil) == (line.picked == nil), let last = before.ids.last, let next = line.ids.first,
                  let one = place[last], let other = place[next], other == one + 1, spoken[one].recording == spoken[other].recording, spoken[other].stretch.start - spoken[one].stretch.end <= pause,
                  !EditWords.endsSentence(spoken[one].text), !EditTakes.breaksOff(spoken[one].text), named[last] == named[next],
                  let first = before.ids.first.flatMap({ place[$0] }), let end = line.ids.last.flatMap({ place[$0] }), spoken[end].stretch.end - spoken[first].stretch.start <= EditTakes.longest else { out.append(line); continue }
            out[out.count - 1].takes[0] += line.takes[0]
        }
        return out
    }

    /// Gives the sounds that were picked to the line they are heard with, a laugh or a breath right after it or before it. They go when the
    /// line goes.
    private static func breathe(_ lines: inout [EditLine], _ phrases: [EditPhrase], _ decided: EditDecision) {
        let pause = EditRhythm.of(.tech).pause, place = Dictionary(lines.enumerated().flatMap { number, line in (line.picked.map { line.takes[$0] } ?? []).map { ($0, number) } }, uniquingKeysWith: { first, _ in first })
        var given = [Int: Int]()
        for forward in [true, false] {
            // The line that is being heard, and where its sound ends or begins.
            var line: Int?, edge = 0.0, recording = -1
            for phrase in forward ? phrases : phrases.reversed() {
                let near = forward ? phrase.stretch.start : phrase.stretch.end, far = forward ? phrase.stretch.end : phrase.stretch.start
                if phrase.recording != recording || !phrase.isSilent { (line, recording) = (place[phrase.id], phrase.recording); edge = far; continue }
                guard decided.keep.contains(phrase.id), let into = line, abs(near - edge) <= pause else { continue }
                if given[phrase.id] == nil { given[phrase.id] = into }
                edge = far
            }
        }
        for (id, number) in given { if let picked = lines[number].picked { lines[number].takes[picked] = (lines[number].takes[picked] + [id]).sorted() } }
    }

    /// Out with friends nearly nothing is said twice, and a cut is made of whole exchanges: nobody goes through nine hundred phrases of two
    /// seconds each. So the ones that run on into each other are one row, parted at the widest pause where it would get longer than this.
    static let talk = 15.0

    private static func talks(_ lines: [EditLine], _ phrases: [EditPhrase], _ decided: EditDecision) -> [EditLine] {
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), several = lines.filter { $0.takes.count > 1 }, apart = Set(several.flatMap(\.ids)), pause = EditRhythm.of(.vlog).pause
        // An exchange that was named goes and comes back by itself.
        let named = Dictionary(decided.once.enumerated().flatMap { number, cut in cut.ids.map { ($0, number) } }, uniquingKeysWith: { first, _ in first })
        var runs = [[EditPhrase]](), before: EditPhrase?
        // What is heard: the words, and the sounds that stay.
        for phrase in phrases where !phrase.isSilent || decided.keep.contains(phrase.id) {
            defer { before = phrase }
            guard !apart.contains(phrase.id) else { continue }
            if let before, !apart.contains(before.id), before.recording == phrase.recording, decided.keep.contains(before.id) == decided.keep.contains(phrase.id), named[before.id] == named[phrase.id], phrase.stretch.start - before.stretch.end <= pause { runs[runs.count - 1].append(phrase) } else { runs.append([phrase]) }
        }
        func parted(_ run: [EditPhrase]) -> [[EditPhrase]] {
            guard run.count > 1, run[run.count - 1].stretch.end - run[0].stretch.start > talk else { return [run] }
            let widest = (1..<run.count).max { run[$0].stretch.start - run[$0 - 1].stretch.end < run[$1].stretch.start - run[$1 - 1].stretch.end }!
            return parted(Array(run[..<widest])) + parted(Array(run[widest...]))
        }
        // Sounds alone are rows of their own (`noise`).
        return (several + runs.flatMap(parted).filter { $0.contains { !$0.isSilent } }.map { EditLine(takes: [$0.map(\.id)], picked: decided.keep.contains($0[0].id) ? 0 : nil) })
            .sorted { ($0.takes.last?.first ?? 0) < ($1.takes.last?.first ?? 0) }
    }

    private static func places(_ rows: [Row], _ place: [Int: Int], _ phrases: [EditPhrase], _ decided: EditDecision, _ style: EditStyle) -> [Place] {
        // Nobody wants to be asked about a line two times. It is at one place, for the reason that weighs most.
        var out = [Place](), taken = Set<Int>()
        func among(_ ids: [Int], picked: Bool) -> [Int] { Set(ids.compactMap { place[$0] }).filter { rows[$0].wasPicked == picked }.sorted() }
        func add(_ kind: Place.Kind, _ rows: [Int]) { let free = rows.filter { !taken.contains($0) }; out.append(Place(kind: kind, rows: free)); taken.formUnion(free) }
        /// Two reasons can be about one row. Both are said there, or nobody would hear of the second.
        func name(_ cuts: [EditDecision.Cut], picked: Bool, _ kind: (String) -> Place.Kind) {
            for cut in cuts {
                let rows = among(cut.ids, picked: picked)
                guard !rows.isEmpty, rows.allSatisfy(taken.contains), let at = out.firstIndex(where: { !Set($0.rows).isDisjoint(with: rows) }), let why = out[at].why else { add(kind(cut.why), rows); continue }
                let reasons = [why, cut.why].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.filter { !$0.isEmpty }
                if reasons.count < 2 || !why.contains(reasons[1]) { out[at].kind = kind(reasons.joined(separator: "; ")) }
            }
        }
        name(decided.careful, picked: true) { .personal($0) }
        for (one, other) in EditTakes.doubles(phrases, keep: decided.keep, style) {
            guard let first = place[one], let second = place[other], first != second, !taken.contains(first), !taken.contains(second) else { continue }
            add(.twice, [min(first, second), max(first, second)])
        }
        name(decided.once, picked: false) { .once($0) }
        // Close calls that follow each other in the video are one.
        var last: Int?
        for number in among(decided.unsure.filter(decided.keep.contains), picked: true) where !taken.contains(number) {
            if let last, !rows[(last + 1)..<number].contains(where: \.wasPicked), rows[last].recording == rows[number].recording { out[out.count - 1].rows.append(number) } else { out.append(Place(kind: .close, rows: [number])) }
            last = number
        }
        return out.filter { !$0.rows.isEmpty }.sorted { $0.rows[0] < $1.rows[0] }
    }

    /// Whether a line that went is a finished one that says something, and not a false start or a scrap.
    private static func isFinished(_ row: Row, _ known: [Int: EditPhrase]) -> Bool {
        guard row.kind == .line, row.line.takes.indices.contains(row.home) else { return false }
        let text = row.line.takes[row.home].compactMap { known[$0]?.text }.filter { !$0.isEmpty }.joined(separator: " ")
        return text.split(separator: " ").count >= 4 && !EditTakes.breaksOff(text)
    }

    // MARK: Changing

    private mutating func take(_ new: Choices) {
        guard new != choices else { return }
        past.append(choices)
        future = []
        choices = new
    }

    func isOn(_ row: Int) -> Bool { choices.on[row] }

    /// Puts rows into the video or takes them out. A line comes back as it was: with the take it had, and without what was left out of it.
    mutating func set(_ numbers: [Int], isOn: Bool) { set(Dictionary(numbers.map { ($0, isOn) }, uniquingKeysWith: { first, _ in first })) }

    /// The same for rows of which some are to be in the video and others are not. It is one change.
    mutating func set(_ rows: [Int: Bool]) {
        var new = choices
        for (row, isOn) in rows { new.on[row] = isOn }
        take(new)
    }

    /// Puts another take of a line into the video. A teaser of that line gets the same one, as long as it is short enough.
    mutating func choose(_ number: Int, for row: Int) {
        guard rows[row].line.takes.indices.contains(number) else { return }
        var new = choices
        if number != new.takes[row], let at = new.opening.firstIndex(where: { place[$0] == row }) {
            // Of the take it was picked from, the same part as then.
            let take = rows[row].line.takes[number], part = take.filter(picks.opening.contains)
            var opening = new.opening.filter { place[$0] != row }
            opening.insert(contentsOf: part.isEmpty ? take : part, at: min(at, opening.count))
            // When that is too long there is no teaser until the take is back that it is from (`opening`).
            if isGlimpse(opening) { new.opening = opening }
        }
        (new.takes[row], new.on[row]) = (number, true)
        take(new)
    }

    /// Puts a single phrase of a row into the video or takes it out: a long stretch of talk has one word too many now and then. Without
    /// any phrase the row is out.
    mutating func set(phrase id: Int, isOn: Bool) {
        guard isIn(id) != isOn, let row = place[id], let take = rows[row].line.takes.indices.first(where: { rows[row].line.takes[$0].contains(id) }) else { return }
        var new = choices
        let ids = rows[row].line.takes[take], words = ids.filter { known[$0]?.isSilent == false }
        if !new.on[row] || new.takes[row] != take { (new.on[row], new.takes[row]) = (true, take); new.without.formUnion(words) }
        if isOn { new.without.remove(id) } else { new.without.insert(id) }
        if words.allSatisfy(new.without.contains) { new.on[row] = false; new.without.subtract(ids) } else { settle(&new.without, in: ids) }
        self.take(new)
    }

    /// A laugh or a breath has no words to choose it by. It goes and comes back with what was said before it, or else with what comes
    /// after it.
    private func settle(_ without: inout Set<Int>, in take: [Int]) {
        let words = take.filter { known[$0]?.isSilent == false }
        for id in take where known[id]?.isSilent == true {
            guard let its = words.last(where: { $0 < id }) ?? words.first else { continue }
            if without.contains(its) { without.insert(id) } else { without.remove(id) }
        }
    }

    /// Whether a phrase is in the video.
    func isIn(_ id: Int) -> Bool { place[id].map { isOn($0) && rows[$0].line.takes[choices.takes[$0]].contains(id) && !choices.without.contains(id) } ?? false }

    /// The teaser that is in the video. It promises what comes, so without its line there is none until the line is back.
    var opening: [Int] { choices.opening.allSatisfy(isIn) ? choices.opening : [] }

    private func isGlimpse(_ ids: [Int]) -> Bool {
        var only = decided
        (only.opening, only.keep) = (ids, Set(ids))
        return EditPlanner.isGlimpse(EditPlanner.opening(shoot, phrases: phrases, decision: only, rhythm: rhythm), shoot)
    }

    /// The teaser: a copy of these phrases at the start of the video, or none. They have to be in it, because it promises what comes.
    /// False when they are too long for one.
    @discardableResult mutating func open(with ids: [Int]) -> Bool {
        guard ids.isEmpty || isGlimpse(ids) else { return false }
        var new = choices
        new.opening = ids
        // What the editor has made stays among them, this one and the one before it, which may be another take of one that was suggested.
        let own = [choices.opening, ids].filter { !$0.isEmpty && !suggested.contains($0) && new.teasers?.contains($0) != true }
        if ids != choices.opening, !own.isEmpty { new.teasers = (new.teasers ?? []) + own }
        for row in Set(ids.compactMap { place[$0] }) {
            guard let number = rows[row].line.takes.firstIndex(where: { !Set($0).isDisjoint(with: ids) }) else { continue }
            (new.takes[row], new.on[row]) = (number, true)
            new.without.subtract(ids)
            settle(&new.without, in: rows[row].line.takes[number])
        }
        take(new)
        return true
    }

    /// The teasers there are to choose from: the one that was picked, the others that were suggested, and what the editor has chosen.
    var teasers: [[Int]] { (suggested + (choices.teasers ?? []) + (choices.opening.isEmpty ? [] : [choices.opening])).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    private var suggested: [[Int]] { (decided.opening.isEmpty ? decided.teaser.map { [$0] } ?? [] : [decided.opening]) + decided.openings.filter { known[$0]?.isSilent == false }.map { [$0] } }

    mutating func pause(_ pauses: Pauses) {
        var new = choices
        new.pauses = pauses
        take(new)
    }

    mutating func startOver() { take(picks) }

    /// Whether a row is not as it was picked. What was left out of a take that is not in use does not count.
    func isChanged(_ row: Int) -> Bool {
        let takes = rows[row].line.takes, take = choices.takes[row]
        return choices.on[row] != picks.on[row] || (choices.on[row] && (take != picks.takes[row] || (takes.indices.contains(take) && takes[take].contains(where: choices.without.contains))))
    }
    /// Whether the editor has chosen another teaser, or none. One that went with its line, or is said as in the take that was chosen for
    /// that, is no change of its own.
    var hasOtherTeaser: Bool {
        guard opening != picks.opening, choices.opening != picks.opening else { return false }
        var same = [Int](), taken = Set<Int>()
        for id in picks.opening {
            guard let row = place[id], choices.takes[row] != picks.takes[row] else { same.append(id); continue }
            if taken.insert(row).inserted { same += rows[row].line.takes[choices.takes[row]] }
        }
        return choices.opening != same
    }

    /// How many things are not as they were picked.
    var changes: Int { rows.indices.filter(isChanged).count + (hasOtherTeaser ? 1 : 0) + (choices.pauses != picks.pauses ? 1 : 0) }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    /// Takes the last change back, and gives the rows that are different now.
    @discardableResult mutating func undo() -> [Int] {
        guard let last = past.popLast() else { return [] }
        future.append(choices)
        return go(to: last)
    }

    @discardableResult mutating func redo() -> [Int] {
        guard let next = future.popLast() else { return [] }
        past.append(choices)
        return go(to: next)
    }

    private mutating func go(to other: Choices) -> [Int] {
        let before = choices, touched = before.without.symmetricDifference(other.without)
        choices = other
        return rows.indices.filter { before.on[$0] != other.on[$0] || before.takes[$0] != other.takes[$0] || rows[$0].line.ids.contains(where: touched.contains) }
    }

    // MARK: What comes of it

    /// The decision with the changes in it.
    var decision: EditDecision {
        var out = decided
        out.keep = []
        for (number, row) in rows.enumerated() {
            if isChanged(number) { out.byHand.formUnion(row.line.ids) }
            switch (row.kind, choices.on[number]) {
            case (.mute, false): out.dropped.insert(row.recording)
            case (.shot, true): out.shots.append(.init(recording: row.recording, stretch: row.stretch))
            case (.line, true), (.noise, true):
                let ids = row.line.takes[choices.takes[number]].filter { !choices.without.contains($0) }
                out.keep.formUnion(ids)
                // It stands where the one it replaces was.
                if choices.takes[number] != row.home, let place = row.line.takes[row.home].first { for id in ids { out.moved[id] = place } }
            default: break
            }
        }
        out.opening = choices.opening.allSatisfy(out.keep.contains) ? choices.opening : []
        out.openings.removeAll { !out.keep.contains($0) || out.opening.contains($0) }
        // Of a story of which one line is back the others are still gone.
        out.once = out.once.compactMap { cut in
            let left = cut.ids.filter { !out.keep.contains($0) && !out.byHand.contains($0) }
            return left.contains { known[$0]?.isSilent == false } ? .init(ids: left, why: cut.why) : nil
        }
        // Another take most likely says the same address again.
        out.careful = out.careful.compactMap { cut in
            var ids = [Int]()
            for number in Set(cut.ids.compactMap { place[$0] }).sorted() where isOn(number) && choices.takes[number] != rows[number].home { ids += rows[number].line.takes[choices.takes[number]].filter(out.keep.contains) }
            ids += cut.ids.filter { out.keep.contains($0) && !ids.contains($0) }
            return ids.isEmpty ? nil : .init(ids: ids.sorted(), why: cut.why)
        }
        out.unsure = out.unsure.intersection(out.keep).subtracting(out.byHand)
        return out
    }

    var rhythm: EditRhythm { .of(style, choices.pauses) }

    /// The pieces of the video as it is now, with the teaser before them.
    func pieces(leaveCuts: Bool = false) -> [EditPiece] {
        let decision = decision, rhythm = rhythm
        return EditPlanner.joined(EditPlanner.opening(shoot, phrases: phrases, decision: decision, rhythm: rhythm), EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: rhythm, leaveCuts: leaveCuts))
    }

    /// The video as it is played: its pieces, and where each row that is in it begins and ends, in seconds.
    struct Run {
        var pieces = [EditPiece]()
        var begins = [Double?](), ends = [Double?]()
        var seconds = 0.0
        /// The rows in the order they are heard.
        var order = [(begin: Double, row: Int)]()

        /// The stretches of the footage that are still to come from a moment on, the one that is being played from there.
        private func rest(from moment: Double, _ fps: Double) -> [(recording: Int, first: Int, end: Int)] {
            var frames = max(0, Int(moment * fps)), out = [(recording: Int, first: Int, end: Int)]()
            for piece in pieces where piece.isOn && piece.frames > 0 {
                if frames >= piece.frames { frames -= piece.frames; continue }
                out.append((piece.recording, piece.first + frames, piece.end))
                frames = 0
            }
            return out
        }

        /// Whether this video ends as another one does from a moment of that one on. Then a change was about something that is over, and what
        /// is being played can go on.
        func ends(like other: Run, from moment: Double, fps: Double) -> Bool {
            let rest = other.rest(from: moment, fps), own = pieces.filter { $0.isOn && $0.frames > 0 }.suffix(rest.count)
            guard let first = rest.first, own.count == rest.count else { return rest.isEmpty }
            return own.first.map { $0.recording == first.recording && $0.end == first.end && $0.first <= first.first } == true && zip(own, rest).dropFirst().allSatisfy { ($0.recording, $0.first, $0.end) == $1 }
        }

        /// The row that is heard at a moment. In the teaser it is none. Without one, the breath before the first line belongs to that line.
        func row(at moment: Double) -> Int? {
            var low = 0, high = order.count
            while low < high { let middle = (low + high) / 2; if order[middle].begin <= moment { low = middle + 1 } else { high = middle } }
            return low > 0 ? order[low - 1].row : pieces.contains(where: \.isOpening) ? nil : order.first?.row
        }
    }

    /// The video as it is now, or as it would be with some of the lines that went.
    func run(with rows: [Int] = []) -> Run {
        guard rows.contains(where: { !isOn($0) }) else { return run(pieces()) }
        var other = self
        other.set(rows, isOn: true)
        return other.run(other.pieces())
    }

    private func run(_ pieces: [EditPiece]) -> Run {
        var out = Run(pieces: pieces, begins: [Double?](repeating: nil, count: rows.count), ends: [Double?](repeating: nil, count: rows.count)), at = 0
        let wordless = Dictionary(grouping: rows.indices.filter { [.shot, .mute].contains(rows[$0].kind) && isOn($0) }, by: { rows[$0].recording })
        for piece in pieces where piece.isOn {
            defer { at += piece.frames }
            guard !piece.isOpening else { continue }
            for (phrase, begin) in zip(piece.phrases, piece.begins) {
                guard let row = place[phrase] else { continue }
                let end = known[phrase].map { min(Double(piece.end), shoot.place(of: $0.stretch.end, in: piece.recording)) } ?? Double(piece.end)
                if out.begins[row] == nil { out.begins[row] = Double(at + max(0, begin - piece.first)) / shoot.fps }
                out.ends[row] = max(out.ends[row] ?? 0, (Double(at) + end - Double(piece.first)) / shoot.fps)
            }
            // A shot can lie in a piece with lines, between two of them.
            guard piece.stands == nil else { continue }
            for row in wordless[piece.recording] ?? [] {
                let first = rows[row].kind == .mute ? Double(piece.first) : shoot.place(of: rows[row].stretch.start, in: piece.recording), last = rows[row].kind == .mute ? Double(piece.end) : shoot.place(of: rows[row].stretch.end, in: piece.recording)
                guard first < Double(piece.end), last > Double(piece.first) else { continue }
                // A clip without sound that was cut up in the timeline goes on in the next piece.
                if out.begins[row] == nil { out.begins[row] = (Double(at) + max(0, first - Double(piece.first))) / shoot.fps }
                out.ends[row] = (Double(at) + min(last, Double(piece.end)) - Double(piece.first)) / shoot.fps
            }
        }
        out.seconds = Double(at) / shoot.fps
        out.order = out.begins.enumerated().compactMap { row, begin in begin.map { ($0, row) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        return out
    }

    /// How long the video is as it is now, in seconds.
    var seconds: Double { Double(pieces().reduce(0) { $0 + $1.frames }) / shoot.fps }

    /// One row as it would be cut, with one of its takes, whether it is in the video or not.
    func pieces(of row: Int, take: Int? = nil) -> [EditPiece] {
        let own = rows[row]
        var only = decided
        (only.keep, only.moved, only.shots, only.dropped) = ([], [:], [], [])
        switch own.kind {
        case .mute: return EditPlanner.pieces(shoot, phrases: phrases, decision: only, rhythm: rhythm).filter { $0.recording == own.recording }
        case .shot: only.shots = [.init(recording: own.recording, stretch: own.stretch)]
        default:
            let take = take ?? choices.takes[row]
            guard own.line.takes.indices.contains(take) else { return [] }
            only.keep = Set(own.line.takes[take])
            if isOn(row), take == choices.takes[row] { only.keep.subtract(choices.without) }
        }
        var tight = rhythm
        tight.ending = 0
        return EditPlanner.pieces(shoot, phrases: phrases, decision: only, rhythm: tight).filter { !shoot.recordings[$0.recording].isMute }
    }

    // MARK: Words

    func phrase(_ id: Int) -> EditPhrase? { known[id] }

    /// The words of a take, or of the one that is chosen.
    func words(_ row: Int, take: Int? = nil) -> String {
        let own = rows[row], take = take ?? choices.takes[row]
        guard own.line.takes.indices.contains(take) else { return "" }
        return words(own.line.takes[take])
    }

    func words(_ ids: [Int]) -> String { ids.compactMap { known[$0]?.text }.filter { !$0.isEmpty }.joined(separator: " ") }

    /// A moment of the footage, as a project that was made of it knows it: Final Cut's name for the file, and the second in it.
    struct Spot: Equatable, Sendable {
        var media: String
        var second: Double
    }

    /// The row a moment of the footage belongs to: what was said there or next to it, in whichever take, or the shot in which nobody
    /// speaks. Nil when the file is none of these.
    func row(at spot: Spot) -> Int? {
        let own = Set(shoot.recordings.indices.filter { shoot.recordings[$0].asset.identifier == spot.media })
        func away(_ stretch: EditStretch) -> Double { max(0, stretch.start - spot.second, spot.second - stretch.end) }
        let said = known.values.compactMap { phrase in own.contains(phrase.recording) ? place[phrase.id].map { (row: $0, away: away(phrase.stretch)) } : nil }
        let shots = rows.indices.filter { rows[$0].line.takes.isEmpty && own.contains(rows[$0].recording) }.map { (row: $0, away: away(rows[$0].stretch)) }
        // A shot begins where the last word before it ends, and the piece with that word goes on a little longer. The word is meant there.
        return (said + shots.map { ($0.row, $0.away + 0.3) }).min { $0.away < $1.away }?.row
    }

    /// How long a row is, in seconds. Of a clip without sound only what is in the timeline counts.
    func length(of row: Int) -> Double { rows[row].kind == .mute ? shoot.recordings[rows[row].recording].seconds : place(of: row, take: rows[row].home)?.seconds ?? 0 }

    /// Where a take begins in the footage, and how long it is.
    func place(of row: Int, take: Int) -> (recording: Int, second: Double, seconds: Double)? {
        guard rows[row].line.takes.indices.contains(take) else { return (rows[row].recording, rows[row].stretch.start, rows[row].stretch.length) }
        let said = rows[row].line.takes[take].compactMap { known[$0] }
        return said.first.map { ($0.recording, $0.stretch.start, EditTakes.seconds(said.map { ($0.recording, $0.stretch) })) }
    }
}
