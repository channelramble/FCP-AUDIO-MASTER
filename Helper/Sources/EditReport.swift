import Foundation

/// What an edit did, in words: which lines are gone though they were said only once, where it was close, and what was not
/// taken over. The author asked for exactly this list when an earlier cut was made for them: "for everything else you
/// censor and want to remove, let me know exactly each one".
struct EditReport {
    var project: String
    var name: String
    var event: String
    var style: EditStyle
    var mind: String
    var shoot: EditShoot
    var phrases: [EditPhrase]
    var decision: EditDecision
    var pieces: [EditPiece]
    var leaveCuts = false
    var notes = [String]()
    /// The cut as the editor has looked it over. Nil when nobody has.
    var looked: EditReview?

    /// "1:02:03" or "2:03".
    static func clock(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds).rounded(.down))
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// Length of the new project's video, in seconds: what is switched off does not count.
    var seconds: Double { Double(pieces.filter(\.isOn).reduce(0) { $0 + $1.frames }) / shoot.fps }

    // MARK: Places

    /// Where in the new project each piece begins, in frames.
    private var starts: [Int] {
        var at = 0
        return pieces.map { piece in defer { at += piece.frames }; return at }
    }

    /// A place in the new project as Final Cut shows it under the playhead. Its clock counts to 30 also where a second has
    /// 29.97 frames, and after an hour and a half it is five seconds behind the real time. Somebody who goes to a place by the
    /// real time finds another line there.
    private func shown(_ frame: Int) -> String { Self.clock(Double(frame) / shoot.fps.rounded()) }

    /// Where a phrase is in the new project.
    func place(of phrase: EditPhrase) -> String {
        place(shoot.place(of: phrase.stretch.start, in: phrase.recording), of: phrase.recording) { $0.phrases.contains(phrase.id) }
    }

    /// Whether a tone lies on a word of a phrase, where the phrase is in the video.
    private func hasTone(_ phrase: EditPhrase) -> Bool {
        let first = shoot.place(of: phrase.stretch.start, in: phrase.recording), end = shoot.place(of: phrase.stretch.end, in: phrase.recording)
        return pieces.contains { $0.isBleeped && $0.isOn && !$0.isOpening && $0.recording == phrase.recording && Double($0.first) < end && Double($0.end) > first }
    }

    /// Where a frame of a recording is in the new project, going by the pieces it can be in. One that went was in the cut that
    /// is there now: at the end of the last piece before it, or at the beginning of the video, after a teaser.
    private func place(_ frame: Double, of recording: Int, where isIn: (EditPiece) -> Bool) -> String {
        let starts = self.starts
        var cut = pieces.firstIndex { !$0.isOpening }.map { starts[$0] } ?? 0, own: Int?
        for (index, piece) in pieces.enumerated() where !piece.isOpening {
            // A line with a gap in the footage is in two pieces. It begins in the first.
            if own == nil, isIn(piece) { own = starts[index] + min(max(0, Int(frame.rounded()) - piece.first), piece.frames - 1) }
            // Not rounded: a scrap can be over within the frame in which the line after it begins.
            if piece.spot < EditPiece.Spot(recording: recording, frame: frame) { cut = starts[index] + piece.frames }
        }
        return shown(own ?? cut)
    }

    // MARK: Words

    /// What was said in a cut, in order, for the list and for the markers. Of 2,400 real cuts 41 began with a noise. Nobody can look
    /// for that: it was five seconds before the first line, and in five of them in another clip.
    static func said(_ cut: EditDecision.Cut, _ known: [Int: EditPhrase]) -> [EditPhrase] {
        let all = cut.ids.compactMap { known[$0] }, lines = all.filter { !$0.isSilent }
        return lines.isEmpty ? all : lines
    }

    /// What was said, in quotation marks. A long one is cut after a whole word.
    private static func quoted(_ phrases: [EditPhrase], longest: Int = .max) -> String {
        let text = phrases.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
        guard !text.isEmpty else { return "" }
        guard text.count > longest else { return "“\(text)”" }
        let start = text.prefix(longest)
        return "“\((start.lastIndex(of: " ").map { start[..<$0] } ?? start).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.–-")))…”"
    }

    /// Lines that follow each other with nothing between them that is not in the list are one entry, because they are one cut.
    /// After three lines of text a new one begins, so that its place in the clip can be found.
    private static func joined(_ spoken: [EditPhrase], where isIn: (EditPhrase) -> Bool) -> [[EditPhrase]] {
        var out = [[EditPhrase]](), isOpen = false, length = 0
        for phrase in spoken {
            guard isIn(phrase) else { isOpen = false; continue }
            if isOpen, length < 300, let last = out.last?.last, last.recording == phrase.recording { out[out.count - 1].append(phrase) } else { out.append([phrase]); length = 0 }
            length += phrase.text.count + 1
            isOpen = true
        }
        return out
    }

    // MARK: Clips without lines

    /// A clip for a list, or a part of one that was cut up in the timeline.
    struct Shot {
        var recording: Int
        /// The first of its frames and the one after the last, counted like a piece's.
        var first: Int
        var end: Int
        /// Where it begins in the clip, and how much of it there is.
        var second: Double
        var seconds: Double
        /// It is all there is of the clip.
        var isWhole = true

        func isIn(_ piece: EditPiece) -> Bool { piece.stands == nil && piece.recording == recording && piece.first < end && piece.end > first }
    }

    /// Clips for a list. Nobody looks for one that is over in less than a second: of those only the number is given.
    typealias Shots = (named: [Shot], scraps: Int)

    /// What there is of some clips. Parts of a clip with nothing between them that `isThere` already are one.
    private static func shots(of shoot: EditShoot, _ clips: [Int], isThere: (Int, Range<Int>) -> Bool = { _, _ in false }) -> Shots {
        var out = [Shot](), scraps = 0
        for index in clips {
            var own = [Shot](), isOpen = false, isWhole = true
            for (stretch, part) in zip(shoot.recordings[index].parts, shoot.parts(of: index)) where !part.isEmpty {
                if isThere(index, part) { (isOpen, isWhole) = (false, false); continue }
                if isOpen { (own[own.count - 1].end, own[own.count - 1].seconds) = (part.upperBound, own[own.count - 1].seconds + stretch.length) } else {
                    own.append(Shot(recording: index, first: part.lowerBound, end: part.upperBound, second: stretch.start, seconds: stretch.length))
                }
                isOpen = true
            }
            for number in own.indices { own[number].isWhole = isWhole }
            out += own.filter { $0.seconds >= 1 }
            if isWhole, own.contains(where: { $0.seconds < 1 }) { scraps += 1 }
        }
        return (out, scraps)
    }

    /// The shots in which nobody says a word and that did not stay: whole clips, and parts of a clip of which the editor has put another
    /// part back. They are in no list of lines. Of two such clips, a minute and half a minute long, the author had used nineteen seconds.
    /// The markers in the timeline name the same ones. Those the editor has taken out are none of them.
    static func wordless(_ shoot: EditShoot, _ phrases: [EditPhrase], _ pieces: [EditPiece], dropped: Set<Int> = []) -> Shots {
        let voiced = Set(phrases.filter { !$0.isSilent }.map(\.recording)).union(dropped), there = Dictionary(grouping: pieces.filter(\.isOn), by: \.recording)
        return shots(of: shoot, shoot.recordings.indices.filter { !voiced.contains($0) }) { index, part in there[index]?.contains { $0.first < part.upperBound && $0.end > part.lowerBound } == true }
    }

    /// A clip with its length: "IMG_3, 0:20 long". Of a part its place in the clip as well: "IMG_3 1:20, 0:40 long".
    static func named(_ shot: Shot, _ shoot: EditShoot) -> String { "\(shoot.recordings[shot.recording].name)\(shot.isWhole ? "" : " \(clock(shot.second))"), \(clock(shot.seconds)) long" }

    // MARK: What the editor changed

    /// A line for everything that is not as it was picked, in the order of the video.
    private var changed: [String] {
        guard let looked else { return [] }
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), why = Dictionary(looked.decided.once.flatMap { cut in cut.ids.map { ($0, cut.why) } }, uniquingKeysWith: { first, _ in first })
        func source(_ phrase: EditPhrase) -> String { "\(shoot.recordings[phrase.recording].name) \(Self.clock(phrase.stretch.start))" }
        var out = [String]()
        for (number, row) in looked.rows.enumerated() where looked.isChanged(number) {
            let isOn = looked.isOn(number), take = looked.choices.takes[number]
            guard row.line.takes.indices.contains(take) else {
                // Of a clip that was cut up in the timeline each part is a shot of its own.
                let clip = shoot.recordings[row.recording], isWhole = row.kind == .mute || (row.isWordless && clip.parts.count == 1)
                let from = shoot.place(of: row.stretch.start, in: row.recording), length = isWhole ? "\(clip.name), \(Self.clock(clip.seconds)) long" : "\(shoot.recordings[row.recording].name) \(Self.clock(row.stretch.start)), \(Self.clock(row.stretch.length)) in which nobody speaks"
                out.append("  \(place(from, of: row.recording) { $0.stands == nil && $0.recording == row.recording && Double($0.first) <= from + 1 && Double($0.end) > from })  \(isOn ? "Back in" : "Out"): \(length)")
                continue
            }
            // What is out is what was in the picked video, whichever takes were tried before that.
            let all = row.line.takes[isOn ? take : row.home].compactMap { known[$0] }, left = isOn ? all.filter { looked.choices.without.contains($0.id) } : []
            let said = Self.said(.init(ids: all.map(\.id).filter { id in !left.contains { $0.id == id } }, why: ""), known)
            guard let first = said.first else { continue }
            let words = Self.quoted(said, longest: 240), what = words.isEmpty ? "a sound without words" : words
            var line = "  \(place(of: first))  "
            if !isOn { line += "Out: \(what) (\(source(first)))" } else if !row.wasPicked {
                line += "Back in: \(what) (\(source(first)))"
                if let reason = all.compactMap({ why[$0.id] }).first(where: { !$0.isEmpty }) { line += "\n        It had gone with the reason: \(reason)" }
            } else if take != row.home {
                // Counted as in the window, where a false start has no number.
                let old = row.number(of: row.home).map { " in place of take \($0)" } ?? ""
                line += (row.number(of: take).map { "Take \($0) of \(row.usable.count)" } ?? "A false start") + "\(old): \(what) (\(source(first)))"
            } else { line += "Shorter: \(what) (\(source(first)))" }
            if isOn, !left.isEmpty { line += "\n        Without: \(Self.quoted(left, longest: 240))" }
            out.append(line)
        }
        if looked.choices.pauses != looked.picks.pauses { out.append("  \(looked.choices.pauses == .short ? "Shorter" : looked.choices.pauses == .long ? "Longer" : "The usual") pauses.") }
        // It goes with its line, and nobody has to have noticed. That is said, and is no change of its own.
        if looked.opening != looked.picks.opening {
            out.append(looked.opening.isEmpty ? (looked.choices.opening.isEmpty ? "  There is no teaser." : "  There is no teaser, because its line is not in the video as it was.") : looked.hasOtherTeaser ? "  The teaser is the one you chose." : "  The teaser has the take you chose, too.")
        }
        return out
    }

    // MARK: All of it

    var text: String {
        let known = Dictionary(phrases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let spoken = phrases.filter { !$0.isSilent }, kept = spoken.filter { decision.keep.contains($0.id) }
        func those(_ ids: [Int]) -> [EditPhrase] { ids.compactMap { known[$0] } }
        func source(_ phrase: EditPhrase) -> String { "\(shoot.recordings[phrase.recording].name) \(Self.clock(phrase.stretch.start))" }
        /// The entries of a list that comes with reasons: the place, the words, why, and where they are in the footage.
        func reasons(_ cuts: [EditDecision.Cut], between: String) -> [String] {
            cuts.map { (Self.said($0, known), $0.why) }.filter { !$0.0.isEmpty }.sorted { $0.0[0].id < $1.0[0].id }.map { said, why in
                let length = said.reduce(0) { $0 + $1.stretch.length }, words = [Self.quoted(said, longest: 240), why].filter { !$0.isEmpty }.joined(separator: between)
                return "  \(place(of: said[0]))  \(words) (\(source(said[0]))\(length >= 20 ? ", \(Self.clock(length)) long" : ""))"
            }
        }
        /// A list of clips with their places, under its heading.
        func list(_ heading: String, _ shots: Shots) -> [String] {
            guard !shots.named.isEmpty else { return [] }
            return ["", heading] + shots.named.map { "  \(place(Double($0.first), of: $0.recording, where: $0.isIn))  \(Self.named($0, shoot))" }
                + (shots.scraps > 0 ? ["  and \(MixReport.count(shots.scraps, "clip")) of less than a second"] : [])
        }

        // The name says by itself which of the two edits it was.
        var lines = [name, String(repeating: "=", count: min(60, name.count)), ""]
        lines.append("Made from “\(project)”, which was not changed. The new project is in the event “\(event)”.")
        lines.append("The video is \(Self.clock(seconds)) long, from \(Self.clock(shoot.seconds)) of footage in \(MixReport.count(shoot.recordings.count, "clip")). \(kept.count) of \(MixReport.count(spoken.count, "line")) stayed.")
        if pieces.contains(where: { !$0.isOn }) { lines.append("Its timeline is \(shown(pieces.reduce(0) { $0 + $1.frames })) long, because what went is still in it, switched off. To have something back, select it and press V.") }
        let changes = changed
        lines.append("Decided by \(mind)" + (looked == nil ? "." : ", looked over by you: \(looked?.changes == 0 ? "nothing changed" : MixReport.count(looked?.changes ?? 0, "change")).") )
        lines += notes
        if !shoot.left.isEmpty {
            lines += ["", "NOT TAKEN OVER. Copy these across yourself:"]
            for item in shoot.left { lines.append("  \(EditShoot.count(item.count, item.what))") }
        }
        let opening = those(pieces.filter(\.isOpening).flatMap(\.phrases))
        if let first = opening.first {
            let words = Self.quoted(opening)
            lines += ["", "THE TEASER is a copy of \(words.isEmpty ? "a moment from the video" : words) (\(source(first)))."]
        }
        lines += ["", "In the lists below the time in front is the place in the new project, and the time in parentheses the place in the clip."]
        if !changes.isEmpty { lines += ["", "WHAT YOU CHANGED"] + changes }
        // Which line makes the best teaser is a matter of taste.
        let others = those(decision.openings.sorted()).filter { !$0.isSilent }
        if !opening.isEmpty, !others.isEmpty {
            lines += ["", "OTHER LINES THAT WOULD DO FOR THE TEASER, if you like one better:"] + others.map { "  \(place(of: $0))  \(Self.quoted([$0], longest: 240)) (\(source($0)))" }
        }

        lines += ["", (style == .vlog ? "EXCHANGES THAT WENT, WITH THE REASON" : "LINES THAT WENT THOUGH THEY WERE SAID ONLY ONCE") + ". These are the ones to look over."]
        let once = reasons(decision.once, between: "\n        ")
        // Only at the desk, where a line that is not said again was meant to be in the video. Out with friends that is nearly every line.
        let unnamed = Set(style == .tech ? decision.unnamed(phrases) : [])
        if once.isEmpty { lines.append(unnamed.isEmpty ? "  None." : looked?.decided.once.isEmpty == false ? "  None but what you have decided about yourself." : "  \(mind) named none.") } else if !leaveCuts {
            lines.append("To have one back, choose \(style.title) with this project open, and open the last picks. There every line and every take is one click away, and it makes a new project of them. By hand it goes too: each has a marker in the timeline. Pull out the end of the clip before the marker, or the beginning of the clip after it. Begin with the last one: then the other places stay right. A clip that went as a whole\(decision.moved.isEmpty ? "" : ", or a line beside a take from another clip,") has to be copied from “\(project)”.")
        }
        lines += once
        if !unnamed.isEmpty {
            lines += ["", "THESE SEEM TO HAVE BEEN SAID ONLY ONCE\(once.isEmpty ? "" : " TOO"), and went without a reason given\(leaveCuts ? "" : ". They have no marker"):"]
            lines += reasons(Self.joined(spoken) { unnamed.contains($0.id) }.map { .init(ids: $0.map(\.id), why: "") }, between: "")
        }

        let wordless = Self.wordless(shoot, phrases, pieces, dropped: decision.dropped), isLeft = pieces.contains { piece in wordless.named.contains { $0.isIn(piece) } }
        lines += list("SHOTS IN WHICH NOBODY SPEAKS. There is nothing to judge them by, so they " + (isLeft ? "went too:" : "went. A marker stands where they were. Copy from “\(project)” what the video needs:"), wordless)
        // A clip without sound stays as it is. One that could not be listened to stays too, and is named among the notes.
        lines += list("CLIPS WITHOUT SOUND. Nothing says what of them is worth seeing, so they are in the video as a whole. Trim them to what it needs:", Self.shots(of: shoot, shoot.recordings.indices.filter { shoot.recordings[$0].isMute && !shoot.recordings[$0].isUnheard && !decision.dropped.contains($0) }))

        // Two within a couple of seconds are found together. The ones that are switched off nobody will hear.
        let starts = self.starts, tones = pieces.indices.filter { pieces[$0].isBleeped }, audible = tones.filter { pieces[$0].isOn }.map { starts[$0] }
        if !tones.isEmpty {
            let places = audible.reduce(into: [Int]()) { if let last = $0.last, Double($1 - last) < 2 * shoot.fps { return } else { $0.append($1) } }
            let off = tones.count - audible.count
            lines += ["", places.isEmpty ? "BLEEPED only in what is switched off." : "BLEEPED. A tone can lie a little beside its word, so listen to each: \(places.map(shown).joined(separator: ", "))." + (off > 0 ? " There \(off == 1 ? "is one more" : "are \(off) more") in what is switched off." : "")]
        }
        // Only a language model notices these. That nobody looked must not read as if there was nothing.
        let hasRead = [EditJudge.Mind.claude, .codex].contains { $0.title == mind }
        // The teaser is a copy. Bleeped only in its place, what is private would still be heard there. And a line can be named for a
        // word that has its tone already.
        let copied = Set(opening.map(\.id))
        let careful = reasons(decision.careful.map { cut in
            let more = (copied.isDisjoint(with: cut.ids) ? [] : ["also in the teaser"]) + (those(cut.ids).contains(where: hasTone) ? ["one word of it is bleeped already"] : [])
            guard !more.isEmpty else { return cut }
            let why = cut.why.hasSuffix(".") ? String(cut.why.dropLast()) : cut.why
            return .init(ids: cut.ids, why: ([why].filter { !$0.isEmpty } + more).joined(separator: ", "))
        }, between: " – ")
        if !careful.isEmpty {
            lines += ["", "PRIVATE THINGS SAID ALOUD in what stayed. Bleep or cut them if they are not for everybody."] + careful
        } else {
            lines += ["", hasRead ? "PRIVATE THINGS SAID ALOUD: \(mind) noticed none in what stayed." : "PRIVATE THINGS SAID ALOUD were not looked for, because the rules on this Mac do not know what is said. Listen for names, addresses and numbers yourself."]
        }
        // Nobody has read these with that in mind: what went was not in the video, and so nobody was asked about it.
        let new = Set(looked?.rows.enumerated().filter { looked!.isOn($0.offset) && looked!.isChanged($0.offset) && (!$0.element.wasPicked || looked!.choices.takes[$0.offset] != $0.element.home) && !$0.element.line.takes.isEmpty }.map(\.offset) ?? [])
        if hasRead, !new.isEmpty { lines.append("\(new.count == 1 ? "The line" : "The \(new.count) lines") you put back or changed to another take \(new.count == 1 ? "was" : "were") not checked for this. Listen to \(new.count == 1 ? "it" : "them") yourself.") }
        let close = Self.joined(spoken) { decision.keep.contains($0.id) && decision.unsure.contains($0.id) }
        if !close.isEmpty {
            lines += ["", "CLOSE CALLS THAT STAYED. If the video feels long, start with these."]
            for said in close {
                let length = said[said.count - 1].stretch.end - said[0].stretch.start
                lines.append("  \(place(of: said[0]))  \(Self.quoted(said, longest: 240))\(length >= 10 ? " (\(Self.clock(length)) long)" : "")")
            }
        }

        let named = unnamed.union(decision.once.flatMap(\.ids)).union(decision.byHand)
        let rest = Self.joined(spoken) { !decision.keep.contains($0.id) && !named.contains($0.id) }
        if !rest.isEmpty { lines += ["", "EVERYTHING ELSE THAT WENT\(style == .vlog ? "" : ": earlier tries, broken-off lines and scraps"). \(MixReport.count(rest.reduce(0) { $0 + $1.count }, "line")), clip by clip."] }
        let used = Set(pieces.filter { $0.isOn && !$0.isOpening }.map(\.recording))
        var last = -1
        for said in rest {
            if said[0].recording != last {
                last = said[0].recording
                lines.append("  \(shoot.recordings[last].name)\(used.contains(last) ? "" : ", of which nothing stayed")")
            }
            lines.append("    \(place(of: said[0]))  \(Self.quoted(said)) (\(Self.clock(said[0].stretch.start)))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Files

    /// Where reports and project files go.
    static var folder: URL { FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Edits", isDirectory: true) }

    /// A place for this edit's files, named after the new project and the time.
    static func file(_ name: String, date: Date = Date(), in folder: URL = EditReport.folder) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        var plain = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if plain.hasPrefix(".") { plain = "-" + plain.dropFirst() }
        while plain.utf8.count > 200 { plain.removeLast() }
        return folder.appendingPathComponent("\(plain) \(stamp.string(from: date))")
    }
}
