import Foundation

/// The two ways the author cuts, learned from their raw footage laid beside their finished videos.
enum EditStyle: String, CaseIterable, Codable {
    /// Alone at the desk with a device: every line said until it is right, and only the last good one stays.
    case tech
    /// Out with friends: nothing is said twice, and whole moments stay or go.
    case vlog

    /// The entry in Final Cut's Services menu that both kinds begin with. It asks which one it is to be (`EditStyleDialog`).
    static let command = "Editing Assistant"

    /// The name of this kind of edit: on its projects and windows, and in its messages.
    var title: String { self == .tech ? "Edit Tech" : "Edit Vlog" }
    /// What the question calls it.
    var name: String { self == .tech ? "Tech" : "Vlog" }
    /// What to choose to come back to this kind. The last picks are only offered there.
    var way: String { "\(Self.command), then \(name)" }
}

/// What was decided about a shoot, in phrase numbers.
struct EditDecision: Equatable, Codable {
    /// The phrases that are in the video. Numbers of wordless sounds may be among them.
    var keep = Set<Int>()
    /// Finished lines that were said only once and are cut all the same, with the reason. These are the ones worth a second look.
    var once = [Cut]()
    /// How long the picture runs on after a phrase, in seconds.
    var hold = [Int: Double]()
    /// The phrases that open the video as a teaser. They stay in their place as well.
    var opening = [Int]()
    /// Other lines that would do for it. Which one is best is a matter of taste, and with a few to choose from nobody has to go
    /// through the whole footage again.
    var openings = [Int]()
    /// The teaser as it was chosen, when the video is not to have one. It is offered all the same.
    var teaser: [Int]?
    /// Where it was close.
    var unsure = Set<Int>()
    /// What stays and says something in public that may be meant for nobody: an address, a phone number, a full name.
    var careful = [Cut]()
    /// Takes that were chosen by hand: the phrase, and the one in whose place it stands. Everything else is in the order it was
    /// shot in.
    var moved = [Int: Int]()
    /// Stretches of the footage in which nobody speaks and that were put into the video by hand.
    var shots = [Shot]()
    /// Clips without sound that were taken out by hand. The others are in the video as a whole.
    var dropped = Set<Int>()
    /// The phrases the editor has decided about in person. Nobody has to be told that they went.
    var byHand = Set<Int>()
    /// Other takes of lines that are in the video (`EditTakes.lines`). They were said more than once, whatever a look at the words nearby
    /// says.
    var retakes = Set<Int>()
    /// The model that decided, as its tool calls it, when that is not what was asked for: the tool was left to take its own, or it went on
    /// with another one by itself (`EditJudge.answered`).
    var model: String?

    struct Cut: Equatable, Codable {
        var ids: [Int]
        var why: String
    }
    struct Shot: Equatable, Codable {
        var recording: Int
        var stretch: EditStretch
    }

    /// Takes out what the reports would only be longer for. An answer once called half of all lines a close call, and listed
    /// every earlier try among the lines that were said only once.
    mutating func tidy(_ phrases: [EditPhrase]) {
        let spoken = phrases.filter { !$0.isSilent }
        if unsure.count * 6 > spoken.count { unsure = [] }
        guard !once.isEmpty else { return }
        let lines = spoken.map { EditWords.plain($0.text) }, again = EditWords.again(lines)
        // An "Okay." or a "There we go." is no line that anybody misses: of those that Codex had named the author had kept one in seven,
        // and each is over in half a second.
        let length = Dictionary(zip(spoken, lines).map { ($0.id, $1.count) }, uniquingKeysWith: { first, _ in first })
        once.removeAll { cut in !cut.ids.isEmpty && cut.ids.reduce(0) { $0 + (length[$1] ?? 0) } < 4 }
        let place = Dictionary(spoken.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        /// Whether a line comes back in one that stays, nearly word for word.
        func isRetake(_ id: Int) -> Bool {
            guard let index = place[id], lines[index].count >= 3, let found = again[index], found.share >= 0.75 else { return false }
            return spoken[found.at..<min(spoken.count, found.at + 3)].contains { keep.contains($0.id) }
        }
        once.removeAll { cut in !cut.ids.isEmpty && cut.ids.allSatisfy { place[$0] == nil || isRetake($0) } }
    }

    /// Has every stretch of the video begin with a line that says something. A language model leaves a "God," or an "Ooh!" standing in front
    /// of one. Of the lines of 0.8 s and less that Claude had kept at the beginning of a clip, or after a quarter of a minute of cuts, the
    /// author had cut 65 and kept 25, in 13 videos at the desk; of slightly longer ones most were kept. The answer to a question stays, and
    /// so does what the teaser copies or where something is to be seen.
    mutating func beginWithLines(_ phrases: [EditPhrase]) {
        let stays = keep
        var last: EditPhrase?
        func isBeside(_ one: EditPhrase, _ other: EditPhrase) -> Bool { one.recording == other.recording && max(one.stretch.start, other.stretch.start) - min(one.stretch.end, other.stretch.end) <= 0.85 }
        for phrase in phrases where !phrase.isSilent && stays.contains(phrase.id) {
            defer { last = phrase }
            let before = last?.recording == phrase.recording ? last : nil
            guard phrase.stretch.length <= 0.8, before.map({ phrase.stretch.start - $0.stretch.end >= 15 }) ?? true, before?.text.hasSuffix("?") != true, !opening.contains(phrase.id), hold[phrase.id] == nil else { continue }
            keep.remove(phrase.id)
            // A breath that came along with it goes with it, unless it lies between the two.
            for sound in phrases where sound.isSilent && keep.contains(sound.id) && isBeside(sound, phrase) && !phrases.contains(where: { !$0.isSilent && keep.contains($0.id) && isBeside($0, sound) }) { keep.remove(sound.id) }
        }
        openings.removeAll { !keep.contains($0) }
        unsure.formIntersection(keep)
    }

    /// The finished lines that go though nothing like them is said again, without those `once` has already. A language model
    /// passes over one in four. Of the lines Claude and Codex had named in 34 answers the author had kept 28 in 100, of these 16,
    /// and of everything else that went 5.
    func unnamed(_ phrases: [EditPhrase]) -> [Int] {
        let spoken = phrases.filter { !$0.isSilent }, again = EditWords.again(spoken.map { EditWords.plain($0.text) }), named = byHand.union(retakes).union(once.flatMap(\.ids))
        return spoken.enumerated().filter { index, phrase in
            // One that breaks off is a false start, whatever comes after it.
            !keep.contains(phrase.id) && !named.contains(phrase.id) && phrase.words.count >= 4 && (again[index]?.share ?? 0) < 0.5 && !["-", "–", "...", "…"].contains(where: phrase.text.hasSuffix)
        }.map(\.element.id)
    }

    /// Names them, for a decision that came without: the rules on this Mac give no reasons.
    mutating func nameOnce(_ phrases: [EditPhrase]) { once += unnamed(phrases).map { Cut(ids: [$0], why: "") } }

    /// Numbers written as "3-7, 9, 12–14". Anything else in the text is passed over.
    static func numbers(_ text: String, upTo last: Int) -> [Int] {
        var out = [Int]()
        for part in text.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "#", with: "").split(whereSeparator: { ",; \n\t".contains($0) }) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            guard let first = ends.first, let from = first, let end = ends.last, let to = end, ends.count <= 2, from >= 1, to >= from else { continue }
            if from <= last { out += Array(from...min(to, last)) }
        }
        return out
    }
}

/// How a line is cut out of the sound around it.
struct EditRhythm: Equatable {
    /// A pause up to this long between two lines that stay is left as it is. A longer one goes.
    var pause: Double
    /// The same for a pause in which something is to be seen, as whoever decides has noted. In 258 such notes, 464 seconds in all,
    /// the author had let the picture run on for 46. Those were pauses like this one.
    var held = 2.0
    /// The same for a pause with a noise in it, a click or a breath or a hand on the table, when no silence in it is longer than
    /// `pause`. A talk that never quite stops is not cut in two by it.
    var filled = 2.0
    /// How much is left before the first sound of a piece and after its last.
    var lead = 0.06
    var tail = 0.08
    /// A short line gets more of the silence around it, until it is this long. Otherwise a single word would flash by.
    var glimpse = 0.9
    /// Nothing shorter than this becomes a piece.
    var shortest = 0.2
    /// How long the picture stays after the very last line.
    var ending = 3.5
    /// Where what goes is left in the timeline, a stretch this long without a word is left there too: there may be something to see.
    /// Of such stretches the author had kept one second in seven in the two vlogs, and at the desk one in thirty to a hundred.
    var shot = Double.infinity

    /// Measured on the author's own cuts: these come closest to where they put the blade, on nine videos at a desk and
    /// two outside. At the desk 0.7 to 0.9 s fits every one of them; outside, pauses are part of the talk, and a voice that
    /// trails off is let go to its end.
    static func of(_ style: EditStyle) -> EditRhythm {
        style == .tech ? EditRhythm(pause: 0.85) : EditRhythm(pause: 1.8, lead: 0.1, tail: 0.2, ending: 1, shot: 4)
    }

    /// The same for whoever wants it tighter or looser than usual.
    static func of(_ style: EditStyle, _ pauses: EditReview.Pauses) -> EditRhythm {
        var rhythm = of(style)
        let share = pauses == .usual ? 1 : pauses == .short ? 0.5 : 1.7
        rhythm.pause *= share
        (rhythm.held, rhythm.filled) = (max(rhythm.pause, rhythm.held * min(1, share)), max(rhythm.pause, rhythm.filled * share))
        return rhythm
    }
}

/// A stretch of a recording as it goes into the new project.
struct EditPiece: Equatable {
    var recording: Int
    /// The first frame and the one after the last, counted in the project's frames from the start of the recording's file.
    var first: Int
    var end: Int
    /// False for a piece that is left in the timeline switched off.
    var isOn = true
    /// The phrases in it, and the frame each of them begins on, as far as that is known.
    var phrases: [Int]
    var begins = [Int]()
    /// A copy at the very start, as a teaser.
    var isOpening = false
    /// A word that is not to be heard: the piece is silent, with a tone over it.
    var isBleeped = false
    /// Where in the footage the line was that it stands in for, when somebody chose another take of it.
    var stands: Spot?

    var frames: Int { end - first }
    /// Its place in the video, as a place in the footage. The pieces are in this order.
    var spot: Spot { stands ?? Spot(recording: recording, frame: Double(first)) }

    /// A moment of the footage: a recording, and a frame of it counted like those of a piece.
    struct Spot: Comparable {
        var recording: Int
        var frame: Double

        static func < (one: Spot, other: Spot) -> Bool { (one.recording, one.frame) < (other.recording, other.frame) }
    }
}

/// Words that get a tone, as the author does it: slurs wherever they are said, and the F-word in the teaser only, where
/// YouTube counts it against a video. Everything else stays as it was said.
enum EditBleep {
    /// The beginnings of those words, turned by thirteen letters, so that nobody has to read them here.
    private static let slurs = ["avttre", "avttn", "avttu", "a1ttre", "a1ttn"], swearing = ["shpx", "zbgureshpx", "zbgunshpx"]

    private static func turned(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (97...122).contains(scalar.value) ? UnicodeScalar((scalar.value - 97 + 13) % 26 + 97)! : scalar
        }))
    }

    static func hides(_ word: String, inOpening: Bool) -> Bool {
        let plain = turned(word.lowercased().filter { $0.isLetter || $0.isNumber })
        return slurs.contains { plain.hasPrefix($0) } || (inOpening && swearing.contains { plain.hasPrefix($0) })
    }

    /// Those words in a text, as they stand there.
    static func words(in text: String, inOpening: Bool) -> [Range<String.Index>] {
        text.split(separator: " ").filter { hides(String($0), inOpening: inOpening) }.map { $0.startIndex..<$0.endIndex }
    }

    /// Where the tone lies, in seconds: over the words, with a little on both sides, because recognizers place words loosely
    /// and most of the word has to be gone. Two that nearly touch are one.
    static func stretches(_ words: [SpokenWord], inOpening: Bool) -> [EditStretch] {
        var out = [EditStretch]()
        for word in words where hides(word.text, inOpening: inOpening) {
            var stretch = EditStretch(start: word.start - 0.05, end: min(word.end, word.start + 0.8) + 0.07)
            // Nobody says it in under a third of a second. A shorter one was placed badly.
            if stretch.length < 0.36 { stretch.end = stretch.start + 0.36 }
            if let last = out.last, stretch.start - last.end < 0.12 { out[out.count - 1].end = max(last.end, stretch.end) } else { out.append(stretch) }
        }
        return out
    }
}

/// Turns the phrases that stay into pieces of the recordings.
enum EditPlanner {
    /// A phrase on the project's frames, as numbers with a rest, counted like those of a piece.
    private struct Line {
        var id: Int
        var start: Double
        var end: Double
        var stays: Bool
        /// How far it is to the next sound on both sides.
        var before = 0.0
        var after = 0.0
        /// The longest silence between it and the line before it. There can be noises in that pause.
        var silence = 0.0
        /// Something is to be seen after it.
        var isHeld = false
    }

    /// Lines in a row that become one piece.
    private struct Run {
        var lines: [Line]
        /// Up to where there is only silence around them: to a line that goes, or to the end of the part.
        var low: Double
        var high: Double
        /// Whether it has to be a piece of its own, however near the one before it is.
        var isParted: Bool
        var first = 0
        var end = 0
    }

    /// The pieces, in the order of the recordings.
    ///
    /// Lines that follow each other stay joined over a short pause, and are parted where something that was said between
    /// them goes. With `leaveCuts`, what goes stays in the timeline switched off, line by line, without the silence, and so do
    /// longer stretches in which nobody speaks (`EditRhythm.shot`).
    ///
    /// A take that was chosen by hand stands where the one it replaces was (`EditDecision.moved`), whatever was shot in between.
    static func pieces(_ shoot: EditShoot, phrases: [EditPhrase], decision: EditDecision, rhythm: EditRhythm, leaveCuts: Bool = false) -> [EditPiece] {
        let (moved, last) = moved(shoot, phrases, decision)
        var rest = decision
        rest.keep.subtract(moved.joined())
        var out = cut(shoot, phrases, rest, rhythm, leaveCuts: leaveCuts, last: last, elsewhere: Set(moved.joined()))
        guard !moved.isEmpty else { return out }
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for lines in moved {
            var only = decision
            only.keep = Set(lines)
            // The clips without sound come whole every time, and are there already.
            for var piece in cut(shoot, phrases, only, rhythm, last: last, isMoved: true) where !piece.phrases.isEmpty {
                guard let place = piece.phrases.lazy.compactMap({ decision.moved[$0].flatMap { known[$0] } }).first else { continue }
                piece.stands = .init(recording: place.recording, frame: shoot.place(of: place.stretch.start, in: place.recording))
                out.insert(piece, at: out.firstIndex { $0.spot > piece.spot } ?? out.count)
            }
        }
        return out
    }

    /// The lines that are not in the order they were shot in, as rows that follow each other in the video as they do in the
    /// footage, and the last line that is spoken in the video.
    private static func moved(_ shoot: EditShoot, _ phrases: [EditPhrase], _ decision: EditDecision) -> (rows: [[Int]], last: Int?) {
        let kept = phrases.filter { decision.keep.contains($0.id) }
        guard kept.contains(where: { decision.moved[$0.id] != nil }) else { return ([], kept.last { !$0.isSilent }?.id) }
        func place(_ id: Int) -> Int { decision.moved[id] ?? id }
        let order = kept.map(\.id).sorted { (place($0), $0) < (place($1), $1) }, spoken = Set(kept.filter { !$0.isSilent }.map(\.id))
        func comes(_ one: Int, before id: Int) -> Bool { (place(one), one) < (place(id), id) }
        // What stays and has no words in it, by its place in the footage: a laugh, a shot that was put in, a clip without sound.
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var quiet = [(Int, Double)]()
        for phrase in kept where phrase.isSilent && decision.moved[phrase.id] == nil { quiet.append((phrase.recording, phrase.stretch.start)) }
        for shot in decision.shots { quiet.append((shot.recording, shot.stretch.start)) }
        for (index, recording) in shoot.recordings.enumerated() where recording.isMute && !decision.dropped.contains(index) { quiet.append((index, 0)) }
        func isParted(_ id: Int, _ next: Int) -> Bool {
            guard let one = known[id], let other = known[next] else { return false }
            let from = (one.recording, one.stretch.start), to = (other.recording, other.stretch.start)
            return quiet.contains { from < to ? from < $0 && $0 < to : to < $0 && $0 < from }
        }
        // One for which nothing that stays was shot in between is where it belongs as it is.
        var away = Set(order.filter { id in decision.moved[id] != nil && (order.contains { $0 != id && spoken.contains($0) && ($0 < id) != comes($0, before: id) } || isParted(id, place(id))) })
        // Unless one that stands elsewhere would come between: of two lines in a row that both have an earlier take, either both are
        // moved or none.
        while let next = order.first(where: { id in decision.moved[id] != nil && !away.contains(id) && away.contains { spoken.contains($0) && ((place($0), $0) < (id, id)) != comes($0, before: id) } }) { away.insert(next) }
        var rows = [[Int]](), before: Int?
        for id in order {
            defer { before = id }
            guard away.contains(id) else { continue }
            // Said in one breath, they are parted all the same when something stands between the places they go to.
            if let before, before < id, rows.last?.last == before, !isParted(place(before), place(id)) { rows[rows.count - 1].append(id) } else { rows.append([id]) }
        }
        return (rows, order.last(where: spoken.contains))
    }

    /// Candidates in the next of a series of non-overlapping ranges. A line spanning two ranges must be
    /// offered to both. Only advance past it when it is wholly behind us. An out-of-order transcript still
    /// gets the full scan, in the order it came in.
    private static func candidates<T>(_ rest: inout ArraySlice<T>, in range: Range<Int>, ordered: Bool,
                                      start: (T) -> Double, end: (T) -> Double) -> ArraySlice<T> {
        guard ordered else { return rest }
        while let first = rest.first, end(first) <= Double(range.lowerBound) { rest.removeFirst() }
        return rest.prefix { start($0) < Double(range.upperBound) }
    }

    /// The pieces of the lines that stay, in the order of the recordings. `last` ends the video. Lines in `elsewhere` are in it too,
    /// at another place, so they part what is around them and are not left here a second time. For lines that are `isMoved` themselves
    /// the shots without words do the same.
    private static func cut(_ shoot: EditShoot, _ phrases: [EditPhrase], _ decision: EditDecision, _ rhythm: EditRhythm, leaveCuts: Bool = false, last: Int?, elsewhere: Set<Int> = [], isMoved: Bool = false) -> [EditPiece] {
        let said = Dictionary(grouping: phrases, by: \.recording)
        var out = [EditPiece]()
        for (index, recording) in shoot.recordings.enumerated() {
            let own = said[index] ?? [], parts = shoot.parts(of: index).filter { !$0.isEmpty }
            func whole(isOn: Bool) -> [EditPiece] { parts.map { EditPiece(recording: index, first: $0.lowerBound, end: $0.upperBound, isOn: isOn, phrases: []) } }
            // Nothing to go by. It stays whole.
            if recording.isMute {
                if !decision.dropped.contains(index) { out += whole(isOn: true) } else if leaveCuts { out += whole(isOn: false) }
                continue
            }
            var found = [EditPiece](), remaining = own[...]
            let divided = parts.count > 1 && zip(own, own.dropFirst()).allSatisfy { $0.stretch.start <= $1.stretch.start }
            let wordless = leaveCuts && own.allSatisfy(\.isSilent)
            let shots = leaveCuts && rhythm.shot < .infinity
            let away = shots && !elsewhere.isEmpty ? own.filter { elsewhere.contains($0.id) }.map { (first: Int(shoot.place(of: $0.stretch.start, in: index)), end: Int(shoot.place(of: $0.stretch.end, in: index).rounded(.up))) } : []
            for part in parts {
                let from = found.count
                let local = candidates(&remaining, in: part, ordered: divided, start: { shoot.place(of: $0.stretch.start, in: index) }, end: { shoot.place(of: $0.stretch.end, in: index) })
                let lines = lines(local, of: index, in: part, of: shoot, decision, withShots: !isMoved), kept = runs(lines, in: part, rhythm, fps: shoot.fps, last: last)
                func piece(_ run: Run, isOn: Bool) -> EditPiece {
                    let said = run.lines.filter { $0.id > 0 }
                    return EditPiece(recording: index, first: run.first, end: run.end, isOn: isOn, phrases: said.map(\.id), begins: said.map { Int($0.start) })
                }
                found += kept.map { piece($0, isOn: true) }
                guard leaveCuts else { continue }
                // A wordless recording appears in full, one disabled piece for each part that the editor has not put back.
                if wordless, kept.isEmpty {
                    found.append(EditPiece(recording: index, first: part.lowerBound, end: part.upperBound, isOn: false, phrases: []))
                } else {
                    // The review window needs this after every change. Scan the rejected lines once instead of once per gap.
                    var rejected = lines.filter { !$0.stays }[...]
                    let ordered = zip(rejected, rejected.dropFirst()).allSatisfy { $0.start <= $1.start }
                    for (low, high) in zip([part.lowerBound] + kept.map(\.end), kept.map(\.first) + [part.upperBound]) where high > low {
                        let gone = candidates(&rejected, in: low..<high, ordered: ordered, start: { $0.start }, end: { $0.end }).compactMap { line -> Line? in
                            var line = line
                            (line.start, line.end, line.stays) = (max(line.start, Double(low)), min(line.end, Double(high)), !elsewhere.contains(line.id))
                            return line.end - line.start < 0.5 ? nil : line
                        }
                        let apart = EditRhythm(pause: 0.8, lead: 0.08, tail: 0.12, shortest: rhythm.shortest, ending: 0)
                        found += runs(gone, in: low..<high, apart, fps: shoot.fps, longest: 12).map { piece($0, isOn: false) }
                    }
                }
                // Fill the long pauses of this part before moving on. Other parts have no pieces in it.
                if shots {
                    let there = (found[from...].map { (first: $0.first, end: $0.end) } + away.filter { part.contains($0.first) }).sorted { $0.first < $1.first }
                    for (low, high) in zip([part.lowerBound] + there.map(\.end), there.map(\.first) + [part.upperBound]) where Double(high - low) >= rhythm.shot * shoot.fps {
                        found.append(EditPiece(recording: index, first: low, end: high, isOn: false, phrases: []))
                    }
                }
            }
            found.sort { $0.first < $1.first }
            out += found
        }
        return out
    }

    /// The phrases of a recording that lie in a part of it: what is said, and the noises that stay. Words that go part the lines
    /// around them, and so does a noise that somebody has taken out. Any other goes or stays with the pause it is in. A shot that was put
    /// in is a line without a number.
    private static func lines(_ own: ArraySlice<EditPhrase>, of recording: Int, in part: Range<Int>, of shoot: EditShoot, _ decision: EditDecision, withShots: Bool) -> [Line] {
        let low = Double(part.lowerBound), high = Double(part.upperBound), fps = shoot.fps
        var out = [Line](), silence = 0.0, reached: Double?
        for phrase in own {
            let start = shoot.place(of: phrase.stretch.start, in: phrase.recording), end = shoot.place(of: phrase.stretch.end, in: phrase.recording)
            guard min(end, high) - max(start, low) > min(1, (end - start) * 0.4) else { continue }
            var line = Line(id: phrase.id, start: max(start, low), end: min(end, high), stays: decision.keep.contains(phrase.id), before: phrase.before * fps, after: phrase.after * fps, isHeld: decision.hold[phrase.id] != nil)
            silence = max(silence, line.start - (reached ?? line.start))
            reached = line.end
            guard line.stays || !phrase.isSilent || decision.byHand.contains(phrase.id) else { continue }
            line.silence = silence
            silence = 0
            out.append(line)
        }
        let shots = decision.shots.filter { $0.recording == recording }.compactMap { shot -> Line? in
            let start = max(low, shoot.place(of: shot.stretch.start, in: recording)), end = min(high, shoot.place(of: shot.stretch.end, in: recording))
            return end - start >= 1 ? Line(id: 0, start: start, end: end, stays: withShots) : nil
        }
        return shots.isEmpty ? out : (out + shots).sorted { $0.start < $1.start }
    }

    /// The lines that stay, as pieces with a little air on both sides: whole frames, inside `room`, none over another.
    ///
    /// The air ends where a line begins that goes. After the last line of a video there often is a "was that good?", and it would
    /// be the last thing everybody hears: of six real cuts three ended in such a line before this was looked at.
    private static func runs(_ lines: [Line], in room: Range<Int>, _ rhythm: EditRhythm, fps: Double, longest: Double = .infinity, last: Int? = nil) -> [Run] {
        /// Whether the pause between two lines that stay is left as it is.
        func follows(_ line: Line, _ before: Line) -> Bool {
            let pause = (line.start - before.end) / fps
            return pause <= rhythm.pause || (pause <= rhythm.held && before.isHeld) || (pause <= rhythm.filled && line.silence <= rhythm.pause * fps)
        }
        var found = [Run](), gone: Double?
        for line in lines {
            guard line.stays else {
                if gone == nil, !found.isEmpty { found[found.count - 1].high = line.start }
                gone = max(gone ?? 0, line.end)
                continue
            }
            if gone == nil, let run = found.last, let before = run.lines.last, follows(line, before) {
                if line.end - run.lines[0].start <= longest * fps { found[found.count - 1].lines.append(line); continue }
                found[found.count - 1].high = line.start
                gone = before.end
            }
            found.append(Run(lines: [line], low: gone ?? Double(room.lowerBound), high: Double(room.upperBound), isParted: gone != nil))
            gone = nil
        }
        // The next line that goes can come after another one that stays.
        for index in found.indices.dropLast().reversed() where !found[index + 1].isParted { found[index].high = found[index + 1].high }

        var out = [Run]()
        for var run in found {
            let opens = run.lines[0].start, closes = run.lines.map(\.end).max()!
            let ending = run.lines.contains { $0.id == last } ? rhythm.ending : 0
            // Rounded outwards, so that nothing of a line is cut off.
            run.first = max(room.lowerBound, Int((min(opens, max(opens - rhythm.lead * fps, run.low)) + 0.001).rounded(.down)))
            run.end = min(room.upperBound, Int((max(closes, min(closes + (rhythm.tail + ending) * fps, run.high)) - 0.001).rounded(.up)))
            if let before = out.last, run.first <= before.end {
                if !run.isParted {
                    out[out.count - 1].lines += run.lines
                    (out[out.count - 1].end, out[out.count - 1].high) = (max(before.end, run.end), run.high)
                    continue
                }
                run.first = before.end
            }
            if run.end > run.first { out.append(run) }
        }

        /// Makes a piece as long as it should be at least, with what is free on both sides of it: from each side the half, or more
        /// from the one that has it.
        func grow(_ index: Int, to least: Double, from low: Double, to high: Double) {
            let missing = Int((least * fps).rounded()) - (out[index].end - out[index].first)
            guard missing > 0 else { return }
            let lowest = Double(index > 0 ? out[index - 1].end : room.lowerBound), highest = Double(index + 1 < out.count ? out[index + 1].first : room.upperBound)
            let before = max(0, out[index].first - Int(max(lowest, low).rounded(.up))), after = max(0, Int(min(highest, high)) - out[index].end)
            let front = min(before, max(missing / 2, missing - after))
            out[index].first -= front
            out[index].end += min(after, missing - front)
        }
        for index in out.indices {
            let run = out[index], opens = run.lines[0], closes = run.lines.max { $0.end < $1.end }!
            grow(index, to: rhythm.glimpse, from: opens.start - opens.before, to: closes.end + closes.after)
            // And where there is no silence around it, it gets the least it needs of what goes beside it: only on one side if that
            // is enough, or the scraps of two lines would be heard.
            for low in [Double(out[index].first), -.infinity] { grow(index, to: rhythm.shortest, from: low, to: .infinity) }
        }
        return out
    }

    /// The teaser in its place. What is switched off before the first line of the video goes in front of the teaser, so that
    /// the teaser stands right beside the beginning and can dissolve into it.
    static func joined(_ opening: [EditPiece], _ pieces: [EditPiece]) -> [EditPiece] {
        guard !opening.isEmpty, let first = pieces.firstIndex(where: \.isOn) else { return opening + pieces }
        return Array(pieces[..<first]) + opening + Array(pieces[first...])
    }

    /// Whether a teaser is as short as one has to be: twelve seconds at most.
    static func isGlimpse(_ opening: [EditPiece], _ shoot: EditShoot) -> Bool { Double(opening.reduce(0) { $0 + $1.frames }) / shoot.fps <= 12 }

    /// The teaser: a copy of the chosen lines, to stand before everything else. Lines from one recording that follow each
    /// other are one piece.
    static func opening(_ shoot: EditShoot, phrases: [EditPhrase], decision: EditDecision, rhythm: EditRhythm) -> [EditPiece] {
        guard !decision.opening.isEmpty else { return [] }
        var only = EditDecision()
        // Another take stands where the one it replaces was, here as in the video, and a sound that was taken out there is out here. A laugh
        // that stays in the video is heard here with the pause it is in.
        (only.keep, only.moved, only.byHand) = (Set(decision.opening), decision.moved, decision.byHand.subtracting(decision.keep))
        var tight = rhythm
        tight.ending = 0
        // The other lines have to be known here too, or one that lies between two of these would be heard with them.
        return pieces(shoot, phrases: phrases, decision: only, rhythm: tight).filter { !$0.phrases.isEmpty }.map { piece in
            var piece = piece
            piece.isOpening = true
            return piece
        }
    }
}
