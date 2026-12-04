import Foundation

/// What the balancer changed on one clip, kept so the run can be undone.
struct MixUndoEntry: Codable {
    var id: String
    var name: String
    var volume: Double
    var gain: Double?
    var loudness: Bool
    /// The balancer gave this clip volume keyframes. It had one flat volume before, and Undo puts that back.
    var rides: Bool?
    /// The clip's media file, for a clip given keyframes. A piece cut from the clip later is found by it.
    var media: String?
}

/// How a project's clips were before its first audio balance. Each project has its own record,
/// so balancing one project never costs another its undo.
struct MixUndoRecord: Codable {
    var project: String
    var date: Date
    var entries: [MixUndoEntry]
    /// Media files whose clips the balancer gave volume keyframes. After such a clip is cut, its pieces are new
    /// clips with the same keyframes. This is how a later run knows those keyframes are its own.
    var riddenMedia: [String]?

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
