import Foundation

/// What the balancer changed on one clip, kept so the run can be undone.
struct MixUndoEntry: Codable {
    var id: String
    var name: String
    var volume: Double
    var gain: Double?
    var loudness: Bool
    /// The Loudness Amount and Uniformity the clip had, when it had Loudness at all.
    var amount: Double?
    var uniformity: Double?
    /// True when a balance set this clip's Loudness, so Undo knows to put it back as it was.
    var dialled: Bool?
    /// Voice Isolation as the clip had it before Reduce Project Echo set it: on or off, and its Amount when the clip
    /// carried the enhancement. `isolated` marks a clip that command changed, so Undo knows to put it back.
    var isolation: Bool?
    var isolationAmount: Double?
    var isolated: Bool?
    /// The Amount that command set, and the stretch of which recording the clip covered then. A piece cut from the
    /// clip later is a new clip to Final Cut: it is known by lying inside that stretch and still carrying that Amount.
    var isolationSet: Double?
    var isolationMedia: String?
    var isolationStart: Double?
    var isolationSeconds: Double?
    /// The entry was made by Reduce Project Echo alone. Its volume, Gain and Loudness are only what the clip happened
    /// to have then: Undo leaves them be, and a balance that comes later records them afresh.
    var echoOnly: Bool?
    /// The balancer gave this clip volume keyframes. It had one flat volume before, and Undo puts that back.
    var rides: Bool?
    /// The clip's media file, for a clip given keyframes. A piece cut from the clip later is found by it.
    var media: String?
    /// The stretch of that media file the clip covered when it was given keyframes: where it began, and how long it ran.
    /// A piece cut from the clip lies inside it. Another clip made from the same recording does not.
    var sourceStart: Double?
    var sourceSeconds: Double?
    /// The volume line the balancer wrote, as time and level in turn. A clip still carrying these points has the
    /// balancer's keyframes. One whose points differ has been worked on by the editor, and is theirs.
    var line: [Double]?

    /// Whether a clip's volume line is the one written here. An entry from version 2.5.0 holds no line and cannot say no.
    func wrote(_ curve: VolumeCurve?) -> Bool {
        guard let line else { return true }
        guard let curve, !curve.points.isEmpty else { return false }
        return curve.points.allSatisfy { point in
            stride(from: 0, to: line.count - 1, by: 2).contains { abs(line[$0] - point.time) <= 0.02 && abs(line[$0 + 1] - point.level) <= 0.3 }
        }
    }
}

/// How a project's clips were before its first audio balance. Each project has its own record,
/// so balancing one project never costs another its undo.
struct MixUndoRecord: Codable {
    var project: String
    var date: Date
    var entries: [MixUndoEntry]
    /// Written by version 2.5.0 only, and no longer used: each entry now says which stretch of which file it covered.
    var riddenMedia: [String]?

    /// The entry of a clip that Reduce Project Echo set, for a clip with no entry of its own that still carries the
    /// Amount it set: a piece cut from that clip since.
    func isolationParent(media: String?, sourceStart: Double, seconds: Double, amount: Double?) -> MixUndoEntry? {
        guard let media, let amount else { return nil }
        return entries.first { entry in
            guard entry.isolated == true, entry.isolationMedia == media, let set = entry.isolationSet, abs(set - amount) <= 1,
                  let from = entry.isolationStart, let length = entry.isolationSeconds else { return false }
            return sourceStart >= from - 0.05 && sourceStart + seconds <= from + length + 0.05
        }
    }

    /// The entry of the evened-out clip that a keyframed clip is, or is a piece of. Nil when the keyframes are not
    /// the balancer's: then they are the editor's own, and are left alone.
    func ride(for id: String, media: String?, sourceStart: Double, seconds: Double, curve: VolumeCurve?) -> MixUndoEntry? {
        if let own = entries.first(where: { $0.id == id }), own.rides == true { return own.wrote(curve) ? own : nil }
        return covering(media: media, sourceStart: sourceStart, seconds: seconds, curve: curve, besides: id)
    }

    /// An evened-out clip, other than `id`, that a clip is a piece of: the same file, inside the stretch that clip
    /// covered, and still carrying the volume line written for it.
    func covering(media: String?, sourceStart: Double, seconds: Double, curve: VolumeCurve?, besides id: String) -> MixUndoEntry? {
        guard let media else { return nil }
        return entries.first { entry in
            guard entry.id != id, entry.rides == true, entry.media == media, entry.wrote(curve) else { return false }
            // A record written by version 2.5.0 holds no stretch. There the media file alone decides.
            guard let from = entry.sourceStart, let length = entry.sourceSeconds else { return true }
            return sourceStart >= from - 0.1 && sourceStart + seconds <= from + length + 0.1
        }
    }

    /// Where the records are kept.
    static var folder: URL {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("FCP Audio Master", isDirectory: true)
        // Versions before 2.2 kept this folder under the helper's old name. Carry it over once, record and all.
        let earlier = support.appendingPathComponent("SF Outline Captions", isDirectory: true)
        if !files.fileExists(atPath: folder.path), files.fileExists(atPath: earlier.path) {
            try? files.moveItem(at: earlier, to: folder)
        }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Versions before 2.3 kept one record, for whichever project was balanced last.
    private static func single(in folder: URL) -> URL { folder.appendingPathComponent("last-audio-balance.json") }

    /// A file name for a project's record. Two different project names never share one: characters a file name cannot
    /// hold are written as codes, and a short fingerprint of the whole name follows, which also keeps long names apart.
    static func file(for project: String, in folder: URL) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_.()"))
        let readable = String((project.addingPercentEncoding(withAllowedCharacters: allowed) ?? "project").prefix(80))
        var fingerprint: UInt64 = 0xcbf29ce484222325
        for byte in project.utf8 { fingerprint = (fingerprint ^ UInt64(byte)) &* 0x100000001b3 }
        return folder.appendingPathComponent("undo \(readable) \(String(fingerprint, radix: 16)).json")
    }

    /// The file name version 2.3.0 used, which let two names differing only in a slash or colon share a record.
    private static func earlierFile(for project: String, in folder: URL) -> URL {
        let name = String(project.map { "/:\\".contains($0) ? "-" : $0 })
        return folder.appendingPathComponent("undo \(name).json")
    }

    private static func read(_ file: URL, project: String?) -> MixUndoRecord? {
        guard let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(MixUndoRecord.self, from: data),
              project == nil || record.project == project else { return nil }
        return record
    }

    /// The record for a project, or nil when it has not been balanced.
    static func load(project: String, in folder: URL = MixUndoRecord.folder) -> MixUndoRecord? {
        read(file(for: project, in: folder), project: project) ?? read(earlierFile(for: project, in: folder), project: project)
            ?? read(single(in: folder), project: project)
    }

    /// Writes the record. False when it could not be written. A record with nothing in it needs no file.
    @discardableResult
    func save(in folder: URL = MixUndoRecord.folder) -> Bool {
        guard !entries.isEmpty else { return true }
        guard let data = try? JSONEncoder().encode(self),
              (try? data.write(to: Self.file(for: project, in: folder), options: .atomic)) != nil else { return false }
        // Records from earlier versions are spent once this project has a record of its own.
        Self.removeEarlier(project: project, in: folder)
        return true
    }

    static func remove(project: String, in folder: URL = MixUndoRecord.folder) {
        try? FileManager.default.removeItem(at: file(for: project, in: folder))
        removeEarlier(project: project, in: folder)
    }

    private static func removeEarlier(project: String, in folder: URL) {
        for earlier in [earlierFile(for: project, in: folder), single(in: folder)] where read(earlier, project: project) != nil {
            try? FileManager.default.removeItem(at: earlier)
        }
    }

    /// Names of the projects that have a balance to undo.
    static func projects(in folder: URL = MixUndoRecord.folder) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var names = Set(files.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("undo ") }.compactMap { read($0, project: nil)?.project })
        if let earlier = read(single(in: folder), project: nil) { names.insert(earlier.project) }
        return names.sorted()
    }
}
