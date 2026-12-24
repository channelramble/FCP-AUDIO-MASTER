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

    /// Which project a cut is of, and those that were made of it. A small file of its own, because all of them are read whenever an edit
    /// begins.
    struct About: Codable {
        var style: EditStyle
        var project: String
        var library: URL
        var made = [String]()
    }

    /// What the start window says about a cut that is there already.
    struct Last: Equatable {
        enum Found {
            /// It is of the same stretches of the same files.
            case footage
            /// The open project was made of it.
            case made
            /// It is of the open project, but of other clips.
            case project
        }
        var found = Found.footage
        var folder: URL
        var date: Date
        var changes: Int
        var seconds: Double
    }

    var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FCP Audio Master/reviews", isDirectory: true)

    private enum Part { static let kept = "cut.json", changes = "changes.json", unread = "changes-unread.json", about = "about.json", timeline = "timeline.archive", heard = "heard.json" }

    // MARK: Names

    /// The name of a cut without its date: the same for the same stretches of the same files in the same order, however their clips are
    /// set and whatever the project is called. Nil when a file cannot be looked at.
    static func key(_ style: EditStyle, _ shoot: EditShoot, files: [URL], language: String) -> String? {
        var text = language
        for (recording, file) in zip(shoot.recordings, files) {
            guard let name = AIEdit.key(recording.asset.identifier, file) else { return nil }
            text += "\n\(name) \(stretches(recording))"
        }
        return "\(style.rawValue)-\(stamp(text).prefix(24))"
    }

    private static func stretches(_ recording: EditShoot.Recording) -> String { recording.parts.map { String(format: "%.2f-%.2f", $0.start, $0.end) }.joined(separator: " ") }

    /// Two texts have the same one only when they are the same.
    private static func stamp(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Which recordings the numbers in a cut count. A timeline can be read in another way by a later version of the helper.
    private static func stamp(_ shoot: EditShoot) -> String { stamp(shoot.recordings.map { "\($0.asset.identifier) \(stretches($0))" }.joined(separator: "\n")) }

    // MARK: Keeping

    /// Puts a cut down with everything a project is made of, and gives its folder.
    func keep(_ job: AIEdit.Job, _ thought: AIEdit.Thought, _ review: EditReview, style: EditStyle, timeline: Data, key: String?, date: Date = Date()) throws -> URL {
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let place = folder.appendingPathComponent("\(key ?? "\(style.rawValue)-\(UUID().uuidString)")-\(name.string(from: date))", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try timeline.write(to: place.appendingPathComponent(Part.timeline), options: .atomic)
        try JSONEncoder().encode(thought.heard).write(to: place.appendingPathComponent(Part.heard), options: .atomic)
        try JSONEncoder().encode(About(style: style, project: job.project, library: job.home.library)).write(to: place.appendingPathComponent(Part.about), options: .atomic)
        try write(job, thought, review.rows, seconds: review.seconds, style: style, date: date, in: place)
        return place
    }

    private func write(_ job: AIEdit.Job, _ thought: AIEdit.Thought, _ rows: [EditReview.Row], seconds: Double, style: EditStyle, date: Date, in place: URL) throws {
        let kept = Kept(date: date, style: style, project: job.project, name: job.name, home: job.home, files: job.files, form: job.form, hasTitle: job.hasTitle, options: job.options, mind: thought.mind, notes: thought.notes,
                        recordings: Self.stamp(job.shoot), unheard: thought.unheard, phrases: thought.phrases, decided: thought.decision, rows: rows, seconds: seconds)
        // The last thing to be written. A folder without it is no cut.
        try JSONEncoder().encode(kept).write(to: place.appendingPathComponent(Part.kept), options: .atomic)
    }

    /// Takes over what may have changed since the cut was kept: the name of the new project, its place and the choices of the start window.
    /// With the same footage also the files, and how the clips are set in the timeline. Another timeline has other clips, and the numbers
    /// in the cut do not count those: then `timeline` is nil.
    func renew(_ place: URL, for job: AIEdit.Job, timeline: Data?) throws {
        let cut = try open(place)
        var thought = cut.thought, own = cut.job
        if let timeline {
            (own, thought.shoot) = (job, job.shoot)
            for index in thought.unheard { thought.shoot.recordings[index].isMute = true }
            try timeline.write(to: place.appendingPathComponent(Part.timeline), options: .atomic)
        } else {
            (own.name, own.home, own.options, own.form, own.hasTitle, own.shoot) = (job.name, job.home, job.options, job.form, job.hasTitle, cut.job.shoot)
        }
        try write(own, thought, cut.review.rows, seconds: cut.seconds, style: cut.style, date: cut.date, in: place)
    }

    /// Notes that a project was made of a cut, so that the cut is found again when that project is open.
    func made(_ name: String, in place: URL) {
        let file = place.appendingPathComponent(Part.about)
        guard var about = try? JSONDecoder().decode(About.self, from: Data(contentsOf: file)), !about.made.contains(name) else { return }
        about.made.append(name)
        try? JSONEncoder().encode(about).write(to: file, options: .atomic)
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
        } catch { throw CaptionError("These picks cannot be opened any more. Choose Edit from Scratch.") }
    }

    /// The cut that can be opened again: one of this footage, or else the one the open project was made of, or else one of other clips of
    /// that project. Of several it is the newest with changes: an edit from scratch does not hide the work on the one before it.
    func last(_ key: String?, _ style: EditStyle, project: String, library: URL) -> Last? {
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("\(style.rawValue)-") }.map { folder.appendingPathComponent($0, isDirectory: true) }
        // By the date at the end of their names. What stands before it is another one for other footage.
        let sorted = all.sorted { $0.lastPathComponent.suffix(19) > $1.lastPathComponent.suffix(19) }
        func best(_ found: Last.Found, _ places: [URL]) -> Last? {
            var plain: Last?
            for place in places {
                guard let cut = try? open(place) else { continue }
                let last = Last(found: found, folder: place, date: cut.changes?.date ?? cut.date, changes: cut.changes?.count ?? 0, seconds: cut.changes?.seconds ?? cut.seconds)
                if last.changes > 0 { return last }
                if plain == nil { plain = last }
            }
            return plain
        }
        if let key, let last = best(.footage, sorted.filter { $0.lastPathComponent.hasPrefix(key + "-") }) { return last }
        let known = sorted.compactMap { place in (try? JSONDecoder().decode(About.self, from: Data(contentsOf: place.appendingPathComponent(Part.about)))).map { (place: place, about: $0) } }
            .filter { $0.about.library.resolvingSymlinksInPath().path == library.resolvingSymlinksInPath().path }
        return best(.made, known.filter { $0.about.made.contains(project) }.map(\.place)) ?? best(.project, known.filter { $0.about.project == project }.map(\.place))
    }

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
