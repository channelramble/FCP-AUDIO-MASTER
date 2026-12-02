import Foundation

/// What the balancer changed on one clip, kept so the run can be undone.
struct MixUndoEntry: Codable {
    var id: String
    var name: String
    var volume: Double
    var gain: Double?
    var loudness: Bool
}

/// How a project's clips were before its first audio balance. Each project has its own record,
/// so balancing one project never costs another its undo.
struct MixUndoRecord: Codable {
    var project: String
    var date: Date
    var entries: [MixUndoEntry]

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

    static func file(for project: String, in folder: URL) -> URL {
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
        read(file(for: project, in: folder), project: project) ?? read(single(in: folder), project: project)
    }

    func save(in folder: URL = MixUndoRecord.folder) {
        guard !entries.isEmpty, let data = try? JSONEncoder().encode(self) else { return }
        guard (try? data.write(to: Self.file(for: project, in: folder), options: .atomic)) != nil else { return }
        // The old single record is spent once this project has a record of its own.
        if Self.read(Self.single(in: folder), project: project) != nil { try? FileManager.default.removeItem(at: Self.single(in: folder)) }
    }

    static func remove(project: String, in folder: URL = MixUndoRecord.folder) {
        try? FileManager.default.removeItem(at: file(for: project, in: folder))
        if read(single(in: folder), project: project) != nil { try? FileManager.default.removeItem(at: single(in: folder)) }
    }

    /// Names of the projects that have a balance to undo.
    static func projects(in folder: URL = MixUndoRecord.folder) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var names = Set(files.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("undo ") }.compactMap { read($0, project: nil)?.project })
        if let earlier = read(single(in: folder), project: nil) { names.insert(earlier.project) }
        return names.sorted()
    }
}
