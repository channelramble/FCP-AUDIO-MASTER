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
        /// The changes as they were when the open project was made. There were others after that, for another project. Nil when these are
        /// the picks as they are now.
        var state: URL?
        /// Its window has closed by itself, and once more when it was opened again. The project is made without it then.
        var isStuck = false
        /// The levels chosen for it. Only known of the one that is offered first.
        var levels: BalanceLevels?

        /// What tells one from the others.
        var id: URL { state ?? folder }
        /// They are of this very video, and not only of some of its clips.
        var isOwn: Bool { found == .footage || found == .made }
    }

    var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FCP Audio Master/reviews", isDirectory: true)

    private enum Part { static let kept = "cut.json", changes = "changes.json", unread = "changes-unread.json", about = "about.json", timeline = "timeline.archive", heard = "heard.json" }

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

    /// The changes a project was made with, in the folder of its cut.
    private static func state(_ project: String, in place: URL) -> URL { place.appendingPathComponent("made-\(stamp(project).prefix(12)).json") }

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
            // Footage that was moved, or whose drive has another name by now. Final Cut finds it, and so the cut has to.
            var found = Dictionary(zip(job.shoot.recordings.map(\.asset.identifier), job.files), uniquingKeysWith: { first, _ in first })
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
        (about.project, about.home) = (own.project, own.home)
        try write(about, in: place)
    }

    /// Notes that a project was made of a cut, so that the cut is found again when that project is open. Its name can have been that of
    /// another one, which is gone. From now on it leads to this cut alone.
    func made(_ name: String, in place: URL) {
        guard var own = about(place) else { return }
        for other in places() where other.lastPathComponent != place.lastPathComponent {
            guard let about = about(other), about.made.contains(name), Self.isSame(about.home, own.home) else { continue }
            forget(name, in: other)
        }
        // The picks can be changed after this, for another project. Whoever comes back to this one finds them as they are in it.
        try? ((try? Data(contentsOf: place.appendingPathComponent(Part.changes))) ?? Data("{}".utf8)).write(to: Self.state(name, in: place), options: .atomic)
        guard !own.made.contains(name) || own.lost != nil else { return }
        own.lost = nil
        if !own.made.contains(name) { own.made.append(name) }
        try? write(own, in: place)
    }

    private func forget(_ project: String, in place: URL) {
        guard var about = about(place) else { return }
        about.made.removeAll { $0 == project }
        try? write(about, in: place)
        try? FileManager.default.removeItem(at: Self.state(project, in: place))
    }

    /// The folder to go on in with some picks. Those of a project that was made of them, when they were changed after that, become a cut of
    /// their own: neither version is lost.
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
        forget(project, in: old)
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

    /// The cuts that can be opened again: those of this footage, or else what the open project was made of, or else those with most of these
    /// clips in them, or else those of other clips of the open project. The one that was worked on last comes first: what somebody has just
    /// closed is what they mean, also when they left it as it was picked. `media` are Final Cut's names for the files of the clips at hand.
    func last(_ key: String?, _ style: EditStyle, project: String, home: EditHome, media: Set<String>) -> [Last] {
        typealias One = (place: URL, about: About)
        let known: [One] = places(style).compactMap { place in about(place).map { (place, $0) } }
        func those(_ found: Last.Found, _ cuts: [One]) -> [Last] {
            // A library that was renamed or moved has the same footage in it. Only when there are such cuts in both, those of this one count.
            let here = cuts.filter { Self.isSame($0.about.home, home, event: false) }
            var out = (here.isEmpty ? cuts : here).map { place, about in
                let now = changes(place), last = Last(found: found, folder: place, date: now?.date ?? about.date, changes: now?.count ?? 0, seconds: now?.seconds ?? about.seconds, isStuck: about.lost ?? 0 > 1)
                // The picks as the open project was made of them come first, and then what became of them.
                guard found == .made, let data = try? Data(contentsOf: Self.state(project, in: place)) else { return [last] }
                let then = try? JSONDecoder().decode(Changes.self, from: data)
                if then?.choices == now?.choices || (then?.count ?? 0 == 0 && now?.count ?? 0 == 0) { return [last] }
                return [Last(found: found, folder: place, date: then?.date ?? about.date, changes: then?.count ?? 0, seconds: then?.seconds ?? about.seconds, state: Self.state(project, in: place)), last]
            }.sorted { $0.last!.date > $1.last!.date }
            // The first of them is offered, so it has to open. Whether the others do is seen when one is chosen.
            while let first = out.first?.first {
                if let cut = try? open(first.folder) { out[0][0].levels = cut.job.options.levels; break }
                out.removeFirst()
            }
            return Array(out.joined().prefix(8))
        }
        if let key {
            let same = those(.footage, known.filter { $0.place.lastPathComponent.hasPrefix(key + "-") })
            if !same.isEmpty { return same }
        }
        // Two events can have projects of the same name, and only the one that was saved last is known to be open. Their files tell them
        // apart. A clip that was put into the project by hand has none of them.
        let named = known.filter { $0.about.made.contains(project) }, shared = named.filter { !$0.about.media.isDisjoint(with: media) }
        let made = those(.made, shared.isEmpty ? named.filter { Self.isSame($0.about.home, home) } : shared)
        if !made.isEmpty { return made }
        let some = those(.clips, known.filter { 2 * $0.about.media.intersection(media).count > media.count })
        return some.isEmpty ? those(.project, known.filter { $0.about.project == project && Self.isSame($0.about.home, home) }) : some
    }

    private func changes(_ place: URL) -> Changes? { try? JSONDecoder().decode(Changes.self, from: Data(contentsOf: place.appendingPathComponent(Part.changes))) }

    /// Forgets the cuts that nobody has opened or changed for a month.
    func tidy(days: Double = 30) {
        for place in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let dates = [Part.kept, Part.changes].compactMap { (try? FileManager.default.attributesOfItem(atPath: place.appendingPathComponent($0).path))?[.modificationDate] as? Date }
            // One that is being written has no file with a date yet.
            let date = dates.max() ?? (try? FileManager.default.attributesOfItem(atPath: place.path))?[.modificationDate] as? Date ?? Date()
            if Date().timeIntervalSince(date) > days * 86400 { try? FileManager.default.removeItem(at: place) }
        }
    }
}
