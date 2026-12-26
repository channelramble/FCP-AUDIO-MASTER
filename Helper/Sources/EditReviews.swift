import CryptoKit
import Foundation

/// The cuts of the last month, each in a folder of its own: everything a project is made of, what was picked, and what the editor
/// has made of it.
///
/// So a cut can wait for its editor for as long as it likes without anything running, the same footage can be looked over again on
/// another day without listening and asking once more, and nothing is lost when the window is closed, the project does not come in or
/// the Mac goes off. What was heard is in there too, because macOS may empty the cache it comes from. All of it is on this Mac only.
struct EditReviews {
    /// What the project is made of. Written once, when the picks are there.
    struct Kept: Codable {
        /// Raised when the numbers mean something else, so that nothing older is taken for a cut of today.
        static let version = 1
        var version = Kept.version
        var date = Date()
        var style: EditStyle
        /// The project the footage is in, and the new one.
        var project: String
        var name: String
        var home: EditHome
        /// The recordings' files, one for each.
        var files: [URL]
        var form: URL?
        var hasTitle: Bool
        var options: EditOptions
        /// Who decided, as the report names it.
        var mind: String
        var notes: [String]
        /// Which recordings the phrases count, and those of them that could not be listened to.
        var recordings: String
        var unheard: [Int]
        var phrases: [EditPhrase]
        var decided: EditDecision
        /// The rows as they were shown the first time, and how long the video was as it was picked, in seconds.
        var rows: [EditReview.Row]
        var seconds: Double
    }

    /// What the editor has made of it. Written after every change.
    struct Changes: Codable {
        var date = Date()
        var choices: EditReview.Choices
        /// How many things are not as they were picked, and how long the video is, in seconds.
        var count = 0
        var seconds = 0.0
        /// The places that need no other look, by their number. Not known of a cut that was kept before there was such a thing.
        var looked: Set<Int>?
    }

    /// Which project a cut is of, what the start window says about it, and the projects that were made of it. A small file of its own,
    /// because all of them are read whenever an edit begins.
    struct About: Codable {
        var style: EditStyle
        var project: String
        var home: EditHome
        /// Final Cut's names for its files.
        var media: Set<String>
        var date: Date
        /// How long the video was as it was picked, in seconds.
        var seconds: Double
        var made = [String]()
        /// How often its window has closed by itself since it last closed as it should. Nil for never.
        var lost: Int?
        /// The project that was open when its picks were opened again the last time. What was changed since was changed for that one.
        var owner: String?
    }

    /// What the start window says about a cut that is there already.
    struct Last: Equatable {
        enum Found {
            /// It is of the same stretches of the same files.
            case footage
            /// The open project was made of it.
            case made
            /// It has most of the clips at hand in it: the open project was renamed, or it is a part of the same shoot.
            case clips
            /// It is of the open project, but of other clips.
            case project
        }
        var found = Found.footage
        var folder: URL
        var date: Date
        var changes: Int
        var seconds: Double
        /// The changes as they were when a project was made. There were others after that. Nil when these are the picks as they are now.
        var state: URL?
        /// That project's name. Nil when it is not known any more.
        var made: String?
        /// They were changed after the open project was made, and no other project has these changes.
        var isAhead = false
        /// Its window has closed by itself, and once more when it was opened again. The project is made without it then.
        var isStuck = false
        /// The levels chosen for it. Only known of the one that is offered first.
        var levels: BalanceLevels?

        /// What tells one from the others.
        var id: URL { state ?? folder }
        /// They are of this very video, and not only of some of its clips.
        var isOwn: Bool { found == .footage || found == .made }
    }

    var folder = Toolkit.support.appendingPathComponent("reviews", isDirectory: true)

    private enum Part { static let kept = "cut.json", changes = "changes.json", unread = "changes-unread.json", about = "about.json", timeline = "timeline.archive", heard = "heard.json", proof = "proofreading.json" }

    // MARK: Names

    /// The name of a cut without its date: the same for the same stretches of the same files in the same order, whatever the project is
    /// called and however their clips are set, as long as the same ones can be heard. Nil when a file cannot be looked at.
    static func key(_ style: EditStyle, _ shoot: EditShoot, files: [URL], language: String) -> String? {
        var text = language
        for (recording, file) in zip(shoot.recordings, files) {
            guard let name = AIEdit.key(recording.asset.identifier, file) else { return nil }
            // A clip that was turned all the way down is in the video as a whole. With its sound back it has lines nobody has judged.
            text += "\n\(name) \(stretches(recording))\(recording.isMute ? " silent" : "")"
        }
        return "\(style.rawValue)-\(stamp(text).prefix(24))"
    }

    private static func stretches(_ recording: EditShoot.Recording) -> String { recording.parts.map { String(format: "%.2f-%.2f", $0.start, $0.end) }.joined(separator: " ") }

    /// Two texts have the same one only when they are the same.
    private static func stamp(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Each set of picks owns its own caption reviews. Keep the approved changes and the
    /// positions of intentionally unchanged lines, without keeping a second copy of the transcript.
    /// This file follows a fork of the picks and expires with them. Never cache a failed response.
    struct Proof: Codable {
        private var context: String
        private var agent: EditJudge.Agent
        private var fullEffort: Bool
        private var checked = [String: String]()

        init(in folder: URL?, agent: EditJudge.Agent, fullEffort: Bool, transcript: String) {
            context = stamp(EditJudge.readingRules + "\n" + EditJudge.readingForm + "\n" + transcript)
            self.agent = agent
            self.fullEffort = fullEffort
            guard let folder, let data = try? Data(contentsOf: Self.path(folder)),
                  let saved = try? JSONDecoder().decode(Self.self, from: data),
                  saved.context == context, saved.agent == agent, saved.fullEffort == fullEffort else { return }
            checked = saved.checked
        }

        private static func path(_ folder: URL) -> URL { folder.appendingPathComponent(Part.proof) }

        private func key(_ line: EditJudge.Line) -> String {
            stamp("\(line.recording) \(line.second.bitPattern) \(line.text)")
        }

        /// Empty text records a reviewed line that stays as heard. Treat damaged wording
        /// like a miss, and apply the same bleep and length rules on disk and on the wire.
        func correction(_ line: EditJudge.Line) -> String? {
            guard let text = checked[key(line)] else { return nil }
            if text.isEmpty { return text }
            let answer = ["fixes": [["n": 1, "text": text] as [String: Any]]]
            // Labels were stripped in the original batch. A leading "1." here is dialogue,
            // even though this isolated check temporarily numbers every line as the first.
            guard EditJudge.fixes(from: answer, for: [line.text], strippingLabels: false)[0] == text else { return nil }
            return text
        }

        mutating func record(_ line: EditJudge.Line, correction: String?) {
            checked[key(line)] = correction ?? ""
        }

        func save(in folder: URL) throws {
            try JSONEncoder().encode(self).write(to: Self.path(folder), options: .atomic)
        }
    }

    /// The changes a project was made with, in the folder of its cut.
    private static func state(_ project: String, in place: URL) -> URL { place.appendingPathComponent("made-\(stamp(project).prefix(12)).json") }

    /// All of those that are in a folder.
    private func states(_ place: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).filter { $0.hasPrefix("made-") && $0.hasSuffix(".json") }.sorted().map { place.appendingPathComponent($0) }
    }

    private func read(_ file: URL) -> Changes? { try? JSONDecoder().decode(Changes.self, from: Data(contentsOf: file)) }

    /// Whether two of them come to the same video. As it was picked there may be no file at all.
    private static func isSame(_ one: Changes?, _ other: Changes?) -> Bool { one?.choices == other?.choices || (one?.count ?? 0 == 0 && other?.count ?? 0 == 0) }

    /// Whether no project was made of the picks in a folder as they are now.
    private func isLoose(_ place: URL) -> Bool {
        let now = changes(place)
        return !states(place).contains { Self.isSame(read($0), now) }
    }

    /// The end of a folder's name. The latest is the last by name as well.
    private static func moment(_ date: Date) -> String {
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return name.string(from: date)
    }

    /// Which recordings the numbers in a cut count. A timeline can be read in another way by a later version of the helper.
    private static func stamp(_ shoot: EditShoot) -> String { stamp(shoot.recordings.map { "\($0.asset.identifier) \(stretches($0))" }.joined(separator: "\n")) }

    // MARK: Keeping

    /// Puts a cut down with everything a project is made of, and gives its folder.
    func keep(_ job: AIEdit.Job, _ thought: AIEdit.Thought, _ review: EditReview, style: EditStyle, timeline: Data, key: String?, date: Date = Date()) throws -> URL {
        let place = folder.appendingPathComponent("\(key ?? "\(style.rawValue)-\(UUID().uuidString)")-\(Self.moment(date))", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try timeline.write(to: place.appendingPathComponent(Part.timeline), options: .atomic)
        try JSONEncoder().encode(thought.heard).write(to: place.appendingPathComponent(Part.heard), options: .atomic)
        try write(About(style: style, project: job.project, home: job.home, media: job.media, date: date, seconds: review.seconds), in: place)
        try write(job, thought, review.rows, seconds: review.seconds, style: style, date: date, in: place)
        return place
    }

    private func write(_ job: AIEdit.Job, _ thought: AIEdit.Thought, _ rows: [EditReview.Row], seconds: Double, style: EditStyle, date: Date, in place: URL) throws {
        let kept = Kept(date: date, style: style, project: job.project, name: job.name, home: job.home, files: job.files, form: job.form, hasTitle: job.hasTitle, options: job.options, mind: thought.mind, notes: thought.notes,
                        recordings: Self.stamp(job.shoot), unheard: thought.unheard, phrases: thought.phrases, decided: thought.decision, rows: rows, seconds: seconds)
        // The last thing to be written. A folder without it is no cut.
        try JSONEncoder().encode(kept).write(to: place.appendingPathComponent(Part.kept), options: .atomic)
    }

    private func write(_ about: About, in place: URL) throws { try JSONEncoder().encode(about).write(to: place.appendingPathComponent(Part.about), options: .atomic) }

    /// Takes over what may have changed since the cut was kept: the name of the new project, its place, where the files are and the
    /// choices of the start window. With the same footage also how the clips are set in the timeline. Another timeline has other clips, and
    /// the numbers in the cut do not count those: then `timeline` is nil, and `find` says where a file is that those clips do not need.
    func renew(_ place: URL, for job: AIEdit.Job, timeline: Data?, find: (MediaReference) -> URL? = { _ in nil }) throws {
        let cut = try open(place)
        var thought = cut.thought, own = cut.job
        if let timeline {
            (own, thought.shoot) = (job, job.shoot)
            for index in thought.unheard { thought.shoot.recordings[index].isMute = true }
            try timeline.write(to: place.appendingPathComponent(Part.timeline), options: .atomic)
        } else {
            // Footage that was moved, or whose drive has another name by now. Final Cut finds it, and so the cut has to. What it cannot find
            // stays where it was.
            var found = Dictionary(zip(job.shoot.recordings.map(\.asset.identifier), job.files).filter { !$1.path.hasPrefix(AIEdit.nowhere.path) }, uniquingKeysWith: { first, _ in first })
            own.files = zip(own.shoot.recordings, own.files).map { recording, file in
                let now = found[recording.asset.identifier] ?? find(recording.media) ?? file
                found[recording.asset.identifier] = now
                return now
            }
            (own.name, own.home, own.options, own.form, own.hasTitle) = (job.name, job.home, job.options, job.form, job.hasTitle)
        }
        own.options.opens = nil
        try write(own, thought, cut.review.rows, seconds: cut.seconds, style: cut.style, date: cut.date, in: place)
        guard var about = about(place) else { return }
        (about.project, about.home, about.owner) = (own.project, own.home, job.project)
        try write(about, in: place)
    }

    /// Notes that a project was made of a cut, so that the cut is found again when that project is open. Its name can have been that of
    /// another one, which is gone or has another name by now. From now on it leads to this cut alone.
    func made(_ name: String, in place: URL) {
        guard var own = about(place) else { return }
        for other in places() where other.lastPathComponent != place.lastPathComponent {
            guard let about = about(other), about.made.contains(name), Self.isSame(about.home, own.home) else { continue }
            forget(name, in: other)
        }
        // The picks can be changed after this, for another project. Whoever comes back to this one finds them as they are in it.
        let state = Self.state(name, in: place)
        if FileManager.default.fileExists(atPath: state.path), !Self.isSame(read(state), changes(place)) { putAside(state) }
        try? ((try? Data(contentsOf: place.appendingPathComponent(Part.changes))) ?? Data("{}".utf8)).write(to: state, options: .atomic)
        own.lost = nil
        // What was changed here after one project was made has become this one, and the other has a version of its own elsewhere.
        own.made.removeAll { $0 == name || !FileManager.default.fileExists(atPath: Self.state($0, in: place).path) }
        own.made.append(name)
        try? write(own, in: place)
    }

    /// The project of these changes has another name by now, or it is gone. They are still there to be opened.
    private func putAside(_ state: URL) {
        try? FileManager.default.moveItem(at: state, to: state.deletingLastPathComponent().appendingPathComponent("made-\(Self.moment(Date())).json"))
    }

    private func forget(_ project: String, in place: URL) {
        guard var about = about(place) else { return }
        about.made.removeAll { $0 == project }
        try? write(about, in: place)
        let state = Self.state(project, in: place), then = read(state)
        // Not when they are there once more: as they are now, or of another project.
        if Self.isSame(then, changes(place)) || states(place).contains(where: { $0.lastPathComponent != state.lastPathComponent && Self.isSame(read($0), then) }) { try? FileManager.default.removeItem(at: state) } else { putAside(state) }
    }

    /// The folder to go on in with some picks. Those a project was made with, when they were changed after that, become a cut of their own:
    /// neither version is lost. What they were changed to stays with that project as well, unless it has become another one.
    func part(_ last: Last, of project: String, date: Date = Date()) throws -> URL {
        guard let state = last.state else { return last.folder }
        let files = FileManager.default, old = last.folder, place = folder.appendingPathComponent(old.lastPathComponent.dropLast(Self.moment(date).count) + Self.moment(date), isDirectory: true)
        try files.copyItem(at: old, to: place)
        for name in try files.contentsOfDirectory(atPath: place.path) where name == Part.changes || name == Part.unread || name.hasPrefix("made-") { try files.removeItem(at: place.appendingPathComponent(name)) }
        let then = try Data(contentsOf: state)
        if (try? JSONDecoder().decode(Changes.self, from: then)) != nil { try then.write(to: place.appendingPathComponent(Part.changes), options: .atomic) }
        try then.write(to: Self.state(project, in: place), options: .atomic)
        if var about = about(place) {
            (about.made, about.lost) = ([project], nil)
            try write(about, in: place)
        }
        if let its = about(old), its.made.contains(project), its.owner == project, isLoose(old) { try? files.removeItem(at: Self.state(project, in: old)) } else { forget(project, in: old) }
        return place
    }

    /// Notes how the window of a cut has closed.
    func closed(_ place: URL, byItself: Bool) {
        guard var own = about(place), byItself || own.lost != nil else { return }
        own.lost = byItself ? (own.lost ?? 0) + 1 : nil
        try? write(own, in: place)
    }

    /// Whether a project of this name was made of picks that are still here. In which library, only its clips can say.
    func hasMade(_ name: String, _ style: EditStyle) -> Bool { places(style).contains { about($0)?.made.contains(name) == true } }

    private func places(_ style: EditStyle? = nil) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { name in (style.map { [$0] } ?? EditStyle.allCases).contains { name.hasPrefix("\($0.rawValue)-") } }.map { folder.appendingPathComponent($0, isDirectory: true) }
    }

    private func about(_ place: URL) -> About? { try? JSONDecoder().decode(About.self, from: Data(contentsOf: place.appendingPathComponent(Part.about))) }

    private static func isSame(_ one: EditHome, _ other: EditHome, event: Bool = true) -> Bool {
        one.library.resolvingSymlinksInPath().path == other.library.resolvingSymlinksInPath().path && (!event || one.event == other.event)
    }

    func save(_ review: EditReview, looked: Set<Int> = [], in place: URL, date: Date = Date()) throws {
        let changes = Changes(date: date, choices: review.choices, count: review.changes, seconds: review.seconds, looked: looked)
        try JSONEncoder().encode(changes).write(to: place.appendingPathComponent(Part.changes), options: .atomic)
    }

    /// Puts changes that cannot be read aside. The next ones are written into the same place.
    func setAside(_ place: URL) {
        let file = place.appendingPathComponent(Part.changes), aside = place.appendingPathComponent(Part.unread)
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: file, to: aside)
    }

    // MARK: Opening

    /// A cut as it was kept.
    struct Cut {
        var style: EditStyle
        var date: Date
        var job: AIEdit.Job
        var thought: AIEdit.Thought
        var review: EditReview
        /// How long the video was as it was picked, in seconds, and what was changed since. Nil when nothing was.
        var seconds: Double
        var changes: Changes?
        /// There are changes, and they cannot be read.
        var isDamaged = false
    }

    func open(_ place: URL) throws -> Cut {
        func read<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value { try JSONDecoder().decode(type, from: Data(contentsOf: place.appendingPathComponent(name))) }
        do {
            let kept = try read(Part.kept, as: Kept.self)
            guard kept.version == Kept.version else { throw CaptionError("") }
            var shoot = try EditShoot(clipboard: Data(contentsOf: place.appendingPathComponent(Part.timeline)))
            guard Self.stamp(shoot) == kept.recordings, shoot.recordings.count == kept.files.count, kept.phrases.allSatisfy({ shoot.recordings.indices.contains($0.recording) }) else { throw CaptionError("") }
            let job = AIEdit.Job(project: kept.project, shoot: shoot, files: kept.files, home: kept.home, name: kept.name, options: kept.options, form: kept.form, hasTitle: kept.hasTitle)
            for index in kept.unheard where shoot.recordings.indices.contains(index) { shoot.recordings[index].isMute = true }
            let thought = AIEdit.Thought(shoot: shoot, heard: try read(Part.heard, as: [String: EditHearing].self), phrases: kept.phrases, decision: kept.decided, mind: kept.mind, notes: kept.notes, unheard: kept.unheard)
            var changes = try? read(Part.changes, as: Changes.self)
            // Changes of other rows than these are none.
            if let choices = changes?.choices, choices.takes.count != kept.rows.count || choices.on.count != kept.rows.count { changes = nil }
            let review = EditReview(shoot, phrases: kept.phrases, decided: kept.decided, style: kept.style, kept: (kept.rows, changes?.choices))
            return Cut(style: kept.style, date: kept.date, job: job, thought: thought, review: review, seconds: kept.seconds, changes: changes, isDamaged: changes == nil && FileManager.default.fileExists(atPath: place.appendingPathComponent(Part.changes).path))
        } catch { throw CaptionError("These picks cannot be opened any more. A new edit makes new ones.") }
    }

    /// The cuts that can be opened again: what the open project was made of and those of this footage, or else those with most of these clips
    /// in them, or else those of other clips of the open project. The one that was worked on last comes first: what somebody has just closed
    /// is what they mean, also when they left it as it was picked. `media` are Final Cut's names for the files of the clips at hand.
    func last(_ key: String?, _ style: EditStyle, project: String, home: EditHome, media: Set<String>) -> [Last] {
        typealias One = (place: URL, about: About)
        let known: [One] = places(style).compactMap { place in about(place).map { (place, $0) } }
        func those(_ found: Last.Found, _ cuts: [One]) -> [Last] {
            // A copy of the library can have cuts of the same footage. Then only those of the one that is open count. One that is not where it
            // was is no such copy: it was renamed or moved, or its drive has another name today.
            let here = cuts.filter { Self.isSame($0.about.home, home, event: false) || !FileManager.default.fileExists(atPath: $0.about.home.library.path) }
            var out = (here.isEmpty ? cuts : here).map { place, about in
                let now = changes(place)
                var last = Last(found: found, folder: place, date: now?.date ?? about.date, changes: now?.count ?? 0, seconds: now?.seconds ?? about.seconds, isStuck: about.lost ?? 0 > 1), others = [Last]()
                func then(_ state: URL) -> Last? {
                    let then = read(state)
                    guard !Self.isSame(then, now) else { return nil }
                    return Last(found: found, folder: place, date: then?.date ?? about.date, changes: then?.count ?? 0, seconds: then?.seconds ?? about.seconds, state: state, made: about.made.first { Self.state($0, in: place).lastPathComponent == state.lastPathComponent })
                }
                switch found {
                case .made: others = FileManager.default.fileExists(atPath: Self.state(project, in: place).path) ? [then(Self.state(project, in: place))].compactMap { $0 } : []
                // Perhaps it is a project that was made of them and has another name by now.
                case .clips:
                    others = states(place).compactMap(then).sorted { $0.date > $1.date }.reduce(into: []) { known, one in
                        if !known.contains(where: { Self.isSame($0.state.flatMap(read), one.state.flatMap(read)) }) { known.append(one) }
                    }
                case .footage, .project: break
                }
                // Somebody has come back to the picks of the open project, changed something and closed the window: they go on with that. When the
                // changes have become another project, or were made in another one, the picks come first as they are in this one.
                last.isAhead = found == .made && !others.isEmpty && about.owner == project && isLoose(place)
                return (all: found == .made && !last.isAhead ? others + [last] : [last] + others, date: last.date)
            }.sorted { $0.date > $1.date }.map(\.all)
            // The first of them is offered, so it has to open. Whether the others do is seen when one is chosen.
            while let first = out.first?.first {
                if let cut = try? open(first.folder) { out[0][0].levels = cut.job.options.levels; break }
                out.removeFirst()
            }
            return Array(out.joined())
        }
        // Two events can have projects of the same name, and only the one that was saved last is known to be open. Their files tell them
        // apart: those it has the most of. A clip that was put into the project by hand is in none of them.
        let named = known.filter { $0.about.made.contains(project) }, most = named.map { $0.about.media.intersection(media).count }.max() ?? 0
        let shared = named.filter { $0.about.media.intersection(media).count == most }, own = shared.filter { Self.isSame($0.about.home, home) }
        var out = those(.made, own.isEmpty && most > 0 ? shared : own)
        // The finished project may have been cut once more, on purpose or by mistake. What it was made of is still what is meant first.
        if let key { out += those(.footage, known.filter { cut in cut.place.lastPathComponent.hasPrefix(key + "-") && !out.contains { $0.folder.lastPathComponent == cut.place.lastPathComponent } }) }
        if out.isEmpty { out = those(.clips, known.filter { 2 * $0.about.media.intersection(media).count > media.count }) }
        if out.isEmpty { out = those(.project, known.filter { $0.about.project == project && Self.isSame($0.about.home, home) }) }
        return Array(out.prefix(8))
    }

    private func changes(_ place: URL) -> Changes? { read(place.appendingPathComponent(Part.changes)) }

    /// Forgets the cuts that nobody has opened or changed for a month.
    func tidy(days: Double = 30) {
        let files = FileManager.default, cutoff = Date().addingTimeInterval(-days * 86400)
        let names: Set<String> = [Part.kept, Part.changes, Part.unread, Part.about, Part.timeline, Part.heard, Part.proof]
        let timestamp = #"[0-9]{8}-[0-9]{6}-[0-9]{3}"#
        for place in places() {
            // A real cut is named with a recording key or UUID and the time it was made.
            // Never walk a link or recursively delete a folder containing the editor's notes.
            let name = String(place.lastPathComponent.drop { $0 != "-" }.dropFirst())
            guard name.range(of: #"^([a-f0-9]{24}|[A-Fa-f0-9-]{36})-"# + timestamp + "$", options: .regularExpression) != nil,
                  let info = try? files.attributesOfItem(atPath: place.path), info[.type] as? FileAttributeType == .typeDirectory else { continue }
            let dates = [Part.kept, Part.changes, Part.unread, Part.proof].compactMap {
                (try? files.attributesOfItem(atPath: place.appendingPathComponent($0).path))?[.modificationDate] as? Date
            }
            guard let date = dates.max() ?? info[.modificationDate] as? Date, date < cutoff else { continue }
            for entry in (try? files.contentsOfDirectory(atPath: place.path)) ?? [] {
                guard names.contains(entry) || entry.range(of: #"^made-([a-f0-9]{12}|"# + timestamp + #")\.json$"#, options: .regularExpression) != nil else { continue }
                let file = place.appendingPathComponent(entry, isDirectory: false)
                if (try? files.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType) == .typeRegular { unlink(file.path) }
            }
            rmdir(place.path)
        }
    }
}
