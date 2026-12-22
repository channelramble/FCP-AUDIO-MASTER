import Foundation

/// What a clip carries of what a balance sets. A piece cut from the clip carries the same.
struct MixState: Codable {
    /// Nil when the clip has volume keyframes.
    var volume: Double?
    var gain: Double
    var loudness: Bool
    var amount: Double?
    var uniformity: Double?

    /// What a clip carries now.
    init(_ clip: MixClip) {
        volume = clip.keyframed ? nil : clip.volume
        gain = clip.gain ?? 0
        loudness = clip.loudness
        amount = clip.loudnessAmount
        uniformity = clip.loudnessUniformity
    }

    /// What a clip carried before its first run.
    init(_ entry: MixUndoEntry) {
        volume = entry.volume
        gain = entry.gain ?? 0
        loudness = entry.loudness
        amount = entry.amount
        uniformity = entry.uniformity
    }

    /// What a clip is to carry when a run is done with it. `gain` is the amount of its Gain effect, when that is set.
    init(_ decision: MixDecision, gain total: Double? = nil) {
        self.init(decision.clip)
        if decision.rideIsNew { volume = decision.rides.count == 1 ? decision.rides[0].volume : nil }
        else if !decision.clip.keyframed { volume = decision.volumeAfter }
        if decision.loudnessOff { loudness = false }
        if decision.loudnessNew, let setting = decision.loudness { (loudness, amount, uniformity) = (true, Double(setting.amount), Double(setting.uniformity)) }
        gain = total ?? (decision.gainOff ? 0 : gain)
    }
}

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
    /// The Amount the clip had when the run that set `isolationSet` began, until that run has ended. Stopped, the run
    /// can have left the clip at either.
    var isolationEarlier: Double?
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
    /// What the last balance left on the clip, and the stretch of which recording the clip covered then (since 3.4.2).
    /// A piece cut from the clip later is known by lying inside that stretch and still carrying what was set.
    /// After a run that ended this is one state. While a run is under way, and after one that was stopped, it is two:
    /// what the clip had when the run began and what it was to get. The clip may have either, value by value.
    var balanced: [MixState]?
    var balancedMedia: String?
    var balancedStart: Double?
    var balancedSeconds: Double?

    /// Notes what a clip carries, or may carry until a run has ended, and where in its recording it lies.
    mutating func mark(_ clip: MixClip, frameSeconds: Double, _ states: [MixState]) {
        balanced = states
        balancedMedia = clip.mediaKey
        balancedStart = clip.sourceStart
        balancedSeconds = Double(clip.frames) * frameSeconds
    }

    /// Which of the values a balance left here a clip still carries.
    private func carried(by clip: MixClip) -> (volume: Bool, gain: Bool, loudness: Bool) {
        let states = balanced ?? []
        func near(_ a: Double?, _ b: Double?, _ most: Double) -> Bool { a.map { abs($0 - (b ?? -9)) <= most } ?? (b == nil) }
        // Volume goes a decibel at a time, so a run that was stopped can have left it anywhere on the way.
        let volumes = states.compactMap(\.volume)
        let volume = !clip.keyframed && !volumes.isEmpty && clip.volume >= volumes.min()! - 0.15 && clip.volume <= volumes.max()! + 0.15
        let loudness = states.contains { $0.loudness == clip.loudness }
            && (!clip.loudness || (states.contains { near($0.amount, clip.loudnessAmount, 1) } && states.contains { near($0.uniformity, clip.loudnessUniformity, 1.5) }))
        return (volume, states.contains { near($0.gain, clip.gain ?? 0, 0.6) }, loudness)
    }

    /// The entry for a clip that was cut from this one: what this clip had before is what the piece goes back to.
    /// Nil when the clip does not carry what was set here, or when there is nothing on it to put back.
    func passed(to clip: MixClip) -> MixUndoEntry? {
        let still = carried(by: clip)
        guard echoOnly != true, still.loudness else { return nil }
        let back = clip.loudness == loudness && (!loudness || amount == nil || (abs((clip.loudnessAmount ?? -9) - amount!) <= 1 && abs((clip.loudnessUniformity ?? -9) - (uniformity ?? -9)) <= 1.5))
        // Loudness that a balance set is mark enough: the Amount is worked out for each clip. Without it the volume and
        // the Gain must be what was set.
        guard (clip.loudness && dialled == true && !back) || (still.volume && still.gain) else { return nil }
        guard !back || (still.volume && abs(clip.volume - volume) > 0.15) || (still.gain && abs((clip.gain ?? 0) - (gain ?? 0)) > 0.6) else { return nil }
        var piece = MixUndoEntry(id: clip.id, name: clip.name, volume: volume, gain: gain, loudness: loudness, amount: amount, uniformity: uniformity)
        // A volume or Gain the editor has set on the piece since is theirs, and is what the piece goes back to.
        if !clip.keyframed, !still.volume { piece.volume = clip.volume }
        if !still.gain { piece.gain = clip.gain }
        piece.dialled = dialled
        return piece
    }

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
    /// Every clip that was in the timeline during a run (since 3.4.2). One of them that has no entry was left alone on
    /// purpose, and must never be taken for a piece of a clip that was changed.
    var seen: [String]?

    /// Gives every piece that was cut since from a clip on record an entry of its own.
    ///
    /// Of the two pieces of a cut only one keeps the clip's identifier. The other is a new clip to Final Cut, with no
    /// entry: until 3.4.2 Undo left it as the balance had set it, said that everything was put back and deleted the
    /// record. And a balance or an echo run after the cut noted down what the earlier run had set as how the piece was
    /// before. Every run and Undo call this first, so from there on a piece is a clip like any other.
    mutating func adopt(_ clips: [MixClip], frameSeconds: Double) {
        let known = Set(entries.map(\.id)).union(seen ?? [])
        let standing = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pieces = [MixUndoEntry]()
        for clip in clips where !known.contains(clip.id) {
            let seconds = Double(clip.frames) * frameSeconds
            // Where the piece came from: the clip evened out inside whose volume line it has, or one that was balanced.
            let ridden = clip.keyframed ? covering(media: clip.mediaKey, sourceStart: clip.sourceStart, seconds: seconds, curve: clip.curve, besides: clip.id) : nil
            let whole = ridden ?? balancedParent(of: clip, seconds: seconds, standing: standing, frameSeconds: frameSeconds)
            let echo = clip.voiceIsolation ? isolationParent(media: clip.mediaKey, sourceStart: clip.sourceStart, seconds: seconds, amount: clip.isolationAmount) : nil
            guard whole != nil || echo != nil else { continue }
            var piece: MixUndoEntry
            if let ridden {
                piece = MixUndoEntry(id: clip.id, name: clip.name, volume: ridden.volume, gain: ridden.gain, loudness: ridden.loudness, amount: ridden.amount, uniformity: ridden.uniformity)
                (piece.dialled, piece.rides, piece.line) = (ridden.dialled, true, ridden.line)
                (piece.media, piece.sourceStart, piece.sourceSeconds) = (clip.mediaKey, clip.sourceStart, seconds)
            } else if let passed = whole?.passed(to: clip) {
                piece = passed
            } else {
                piece = MixUndoEntry(id: clip.id, name: clip.name, volume: clip.volume, gain: clip.gain, loudness: clip.loudness, amount: clip.loudnessAmount, uniformity: clip.loudnessUniformity)
                piece.echoOnly = true
            }
            if piece.echoOnly != true { piece.mark(clip, frameSeconds: frameSeconds, whole?.balanced ?? [MixState(clip)]) }
            if let echo {
                (piece.isolation, piece.isolationAmount, piece.isolated) = (echo.isolation, echo.isolationAmount, true)
                (piece.isolationSet, piece.isolationEarlier) = (echo.isolationSet, echo.isolationEarlier)
                (piece.isolationMedia, piece.isolationStart, piece.isolationSeconds) = (clip.mediaKey, clip.sourceStart, seconds)
            }
            pieces.append(piece)
        }
        entries += pieces
    }

    /// The entry of the balanced clip that a clip without one is a piece of: the same recording, inside the stretch that
    /// clip covered, and still carrying what was set. Where the same footage is in the timeline twice, the clip that
    /// covers the piece no longer is the one it was cut from.
    private func balancedParent(of clip: MixClip, seconds: Double, standing: [String: MixClip], frameSeconds: Double) -> MixUndoEntry? {
        guard let media = clip.mediaKey else { return nil }
        let end = clip.sourceStart + seconds
        var best: (entry: MixUndoEntry, misfit: Double)?
        for entry in entries where entry.id != clip.id && entry.balancedMedia == media {
            guard let from = entry.balancedStart, let length = entry.balancedSeconds, clip.sourceStart >= from - 0.1, end <= from + length + 0.1, entry.passed(to: clip) != nil else { continue }
            var misfit = max(0, from - clip.sourceStart) + max(0, end - from - length)
            if let now = standing[entry.id] { misfit += max(0, min(end, now.sourceStart + Double(now.frames) * frameSeconds) - max(clip.sourceStart, now.sourceStart)) }
            if best == nil || misfit < best!.misfit - 0.001 { best = (entry, misfit) }
        }
        return best?.entry
    }

    /// Notes, when a run has ended, what each balanced clip really carries and where it lies, and which clips there are.
    /// Call `adopt` first: a piece cut while the run was under way is known by what was noted before.
    mutating func settle(_ clips: [MixClip], frameSeconds: Double) {
        let standing = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in entries.indices where entries[index].echoOnly != true {
            if let clip = standing[entries[index].id] { entries[index].mark(clip, frameSeconds: frameSeconds, [MixState(clip)]) }
        }
        see(clips)
    }

    /// Notes that these clips were in the timeline during a run.
    mutating func see(_ clips: [MixClip]) { seen = Set(seen ?? []).union(clips.map(\.id)).sorted() }

    /// The entry of a clip that Reduce Project Echo set, for a clip with no entry of its own that still carries the
    /// Amount it set: a piece cut from that clip since.
    func isolationParent(media: String?, sourceStart: Double, seconds: Double, amount: Double?) -> MixUndoEntry? {
        guard let media, let amount else { return nil }
        return entries.first { entry in
            guard entry.isolated == true, entry.isolationMedia == media, [entry.isolationSet, entry.isolationEarlier].contains(where: { $0.map { abs($0 - amount) <= 1 } ?? false }),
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
