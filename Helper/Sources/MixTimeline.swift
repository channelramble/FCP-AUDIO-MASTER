import Foundation

/// Where a clip's audio comes from on disk.
struct MediaReference {
    /// Final Cut's own name for the file, made from its contents. The same in every event the file is in.
    var identifier: String?
    var relativePath: String?
    var fileSize: Int64?
    var bookmark: Data?
    var libraryID: String?
    /// Seconds from the start of the media file to its first sample of timecode.
    var origin = 0.0

    /// The media file. `editor` is the running Final Cut process.
    func url(editor: pid_t) -> URL? {
        var stale = false
        if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let relativePath { return MediaLocator.find(relativePath: relativePath, libraryID: libraryID, fileSize: fileSize, editor: editor) }
        return nil
    }
}

/// Where the picture of a clip was moved and how it was scaled, in the numbers Final Cut's project files take: percent of the
/// frame's height from the middle, and factors.
struct MixPlacement: Equatable {
    var x = 0.0
    var y = 0.0
    var width = 1.0
    var height = 1.0
}

/// How a picture is fitted into the frame when somebody chose another way than Fit: Spatial Conform in the inspector, in the words of
/// a project file.
enum MixFit: String { case fill, unscaled = "none" }

/// One clip in the timeline that carries sound.
struct MixClip {
    enum Row: String { case main, connected, storyline }

    /// Final Cut's own identifier. It stays the same between two readings of a timeline.
    var id: String
    var name: String
    var row: Row
    /// Position in timeline frames, counted from the start of the project.
    var start: Int
    var frames: Int
    /// Final Cut draws a clip that follows a transition as starting this many frames earlier.
    var startPad = 0
    var media: MediaReference?
    /// Seconds into the media file where the clip begins.
    var sourceStart = 0.0
    /// Clip volume in decibels. Final Cut allows up to +12.
    var volume = 0.0
    var keyframed = false
    /// Amount of an existing Gain effect, in decibels.
    var gain: Double?
    var loudness = false
    /// The Loudness enhancement's Amount, 0 to 100, whether it is ticked or not. Nil when the clip never had Loudness.
    var loudnessAmount: Double?
    /// The Loudness enhancement's Uniformity, 0 to 100.
    var loudnessUniformity: Double?
    var voiceIsolation = false
    /// The Amount of Voice Isolation, 0 to 100, when the clip carries the enhancement (ticked or not).
    var isolationAmount: Double?
    var retimed = false
    /// For a clip with a speed change: from where to where in its media file it plays, in seconds. `sourceStart` is of no
    /// use then, because Final Cut stretches the clip's whole clock, the recording's first timecode with it. Nil when the
    /// place cannot be told.
    var played: ClosedRange<Double>?
    /// The stretch of its recording the clip plays, by the clip's clock. Nil for a clip with a speed change whose place cannot be
    /// told. To read the file, ask `recorded`.
    func stretch(_ frameSeconds: Double) -> (start: Double, seconds: Double)? {
        retimed ? played.map { ($0.lowerBound, $0.upperBound - $0.lowerBound) } : (sourceStart, Double(frames) * frameSeconds)
    }
    /// A clip whose footage Final Cut has fitted to the project's frame rate plays a little slower or faster than it was recorded
    /// (`KeyedArchive.pace`), and `sourceStart` and `played` go by its clock, which is off by as much. That does to tell the clips
    /// of a recording apart, and it is how the records for Undo have them. A moment of theirs is `pace` times that in the file,
    /// and `shift` later.
    var fitted: (pace: Double, shift: Double) = (1, 0)
    func inFile(_ moment: Double) -> Double { moment * fitted.pace + fitted.shift }
    /// The stretch of its media file the clip plays, in the file's own seconds. This is what to read of the file.
    func recorded(_ frameSeconds: Double) -> (start: Double, seconds: Double)? { stretch(frameSeconds).map { (inFile($0.start), $0.seconds * fitted.pace) } }
    /// A sound file with no picture: music, or a sound effect.
    var audioOnly = false
    var hasAudio = true
    /// False for a clip that was switched off with V.
    var enabled = true
    /// It holds other clips (a compound, multicam or synchronized clip), and with them sound that can be heard. It has no sound file of its
    /// own to measure.
    var nested = false
    /// It holds other clips, whatever they are. One made of a title or a logo has nothing to balance.
    var holdsClips = false
    // The next six are for the edits, which write clips of the main storyline anew. The balance has no use for them.
    /// For a clip without sound the file of its picture, where in it the clip begins in the file's seconds, and whether it has a
    /// speed change.
    var picture: (media: MediaReference, start: Double, retimed: Bool)?
    /// The roles of its sound and its picture as project files write them, with a subrole of the editor's own: "dialogue.Boom".
    var roles: (sound: String?, picture: String?) = (nil, nil)
    var placement: MixPlacement?
    var fit: MixFit?
    /// The channels of the file it plays, counted from 1, by the parts its sound has in the inspector. Nil when Final Cut
    /// never had to lay them out.
    var channels: [[Int]]?
    /// It has an effect, a crop, a correction or the like that none of these fields tells.
    var dressed = false
    /// The main role of its sound.
    var role: String?
    var audition = false
    /// The clip's volume over time, when Final Cut holds any. Its times are on the clip's own clock.
    var curve: VolumeCurve?
    /// The time, on the clip's own clock, at which the clip starts.
    var curveOrigin = 0.0
    /// The clip's volume keyframes were put there by the balancer, so it may replace them.
    var ridden = false
    /// The clip's volume at a moment given in seconds from its start.
    func volume(at seconds: Double) -> Double { curve.map { $0.isFlat ? volume : $0.level(at: curveOrigin + seconds) } ?? volume }
    /// A short piece of a sound file that plays as music elsewhere in the timeline. It is music too.
    var partOfMusic = false
    /// A sound file that turned out to be someone talking: a voice-over. It is balanced as speech.
    var narration = false
    /// Why a sound file that could be someone talking could not be listened to. Such a clip is left alone.
    var unheard: String?
    /// Identifies the media file, to find other clips cut from it.
    var mediaKey: String? {
        guard let media, media.relativePath != nil || media.fileSize != nil else { return nil }
        return (media.relativePath ?? "") + "|" + String(media.fileSize ?? 0)
    }
}

/// A title in the timeline.
struct MixTitle {
    var name: String
    var text: String
    var effect: String
    var start: Int
    var frames: Int
}

/// Everything the audio balancer reads from one copy of a whole timeline.
struct MixTimeline {
    var frame: RationalTime
    var totalFrames = 0
    var clips = [MixClip]()
    var titles = [MixTitle]()
    var gaps = 0
    /// Between the clips of the main storyline.
    var transitions = 0

    var frameSeconds: Double { frame.seconds }
    var rate: Int { Int((1 / frame.seconds).rounded()) }

    /// An empty timeline with the given frame duration.
    init(frame: RationalTime) { self.frame = frame }

    init(clipboard: Data) throws {
        guard let outer = try BinaryPlist.read(clipboard).dict, let inner = outer["ffpasteboardobject"]?.data else {
            throw CaptionError("Final Cut did not put the timeline on the clipboard.")
        }
        let archive = try KeyedArchive(data: inner)
        guard let root = archive.top["root"]?.uid,
              let container = archive.members(archive.entries(root)["objects"]).first,
              archive.string(container, "displayName") == "__timelineContainerClip" else {
            throw CaptionError("Could not read the timeline. Click in the timeline and try again.")
        }
        let props = archive.entries(archive.reference(container, "videoProps"))
        let rateEntries = archive.entries(props["FRD"])
        guard let value = rateEntries["value"].flatMap({ archive.objects[$0].int }),
              let scale = rateEntries["timescale"].flatMap({ archive.objects[$0].int }), value > 0, scale > 0 else {
            throw CaptionError("Could not read this timeline's frame rate.")
        }
        frame = RationalTime(value, scale)
        var reader = Reader(archive: archive, frame: frame.seconds)
        reader.readAssets()
        reader.readRoles()
        reader.walkSequence(archive.members(archive.reference(container, "containedItems")), from: 0, row: .main)
        clips = reader.clips
        titles = reader.titles
        gaps = reader.gaps
        transitions = reader.transitions
        totalFrames = reader.end
    }
}

extension MixTimeline {
    /// Clips sorted by where they start, for reports.
    static func keepingOrder(_ timeline: MixTimeline) -> MixTimeline {
        var copy = timeline
        copy.clips.sort { $0.start < $1.start }
        return copy
    }
}

/// Walks the archived object graph of a timeline.
extension MixTimeline {
    /// True when an enhancement's settings say its check box is unticked.
    ///
    /// Modify › Enhance Audio puts Loudness, Noise Removal and Hum Removal on a clip and leaves them there, ticked or
    /// not. Unticked, the flags of the effect's outermost parameter carry the bit 0x8000. Going by the effect's presence
    /// alone, such a clip was reported as "Loudness off" on every run, and each run counted it as a change.
    /// The Amount and Uniformity of a Loudness enhancement, from its settings.
    ///
    /// Loudness is a compressor. Its Threshold parameter holds 100 minus the Amount, which is a threshold of minus half
    /// the Amount in dB. Its Ratio parameter holds 0 for a Uniformity of 0, 68.5 for 50 and 85 for 100
    /// (measured on Final Cut Pro 13.0 by importing clips with known settings).
    static func loudnessSettings(_ settings: Data?) -> (amount: Double, uniformity: Double)? {
        guard let settings, let xml = String(data: settings, encoding: .utf8) else { return nil }
        func value(_ name: String) -> Double? {
            guard let parameter = xml.range(of: "<parameter name=\"\(name)\""),
                  let curve = xml.range(of: "<curve ", range: parameter.upperBound..<xml.endIndex),
                  let key = xml.range(of: " value=\"", range: curve.upperBound..<xml.endIndex),
                  let end = xml.range(of: "\"", range: key.upperBound..<xml.endIndex) else { return nil }
            return Double(xml[key.upperBound..<end.lowerBound])
        }
        guard let threshold = value("Threshold [dB]"), let ratio = value("Ratio") else { return nil }
        // Between the three measured points the ratio is taken to move in straight lines.
        let uniformity = ratio <= 68.5 ? ratio / 68.5 * 50 : 50 + (ratio - 68.5) / (85 - 68.5) * 50
        return (max(0, min(100, 100 - threshold)), max(0, min(100, uniformity)))
    }

    /// The Amount of a Voice Isolation enhancement as the inspector shows it, from its settings.
    ///
    /// Final Cut stores the mix of the system's Sound Isolation audio unit, and the Amount is not that mix: every
    /// doubling of the Amount adds 25 to it. Amount 50 is a mix of 75, 100 is 100, 25 is 50, and under about 8 the two
    /// are the same number (measured 2026-12-19 by moving the slider and copying the clip: `isomap` in the probe).
    static func isolationAmount(_ settings: Data?) -> Double? {
        guard let settings, let xml = String(data: settings, encoding: .utf8),
              let parameter = xml.range(of: "<parameter name=\"Wet/Dry Mix\""),
              let curve = xml.range(of: "<curve ", range: parameter.upperBound..<xml.endIndex),
              let key = xml.range(of: " value=\"", range: curve.upperBound..<xml.endIndex),
              let end = xml.range(of: "\"", range: key.upperBound..<xml.endIndex),
              let value = Double(xml[key.upperBound..<end.lowerBound]) else { return nil }
        return isolationAmount(mix: value)
    }

    /// The mix, 0 to 100, that a Voice Isolation Amount stands for.
    static func isolationMix(amount: Double) -> Double {
        let amount = max(0, min(100, amount))
        return amount <= 0 ? 0 : max(amount, min(100, 75 + 25 * log2(amount / 50)))
    }

    /// The Voice Isolation Amount that gives a mix.
    static func isolationAmount(mix: Double) -> Double {
        let mix = max(0, min(100, mix))
        let curved = 50 * pow(2, (mix - 75) / 25)
        // Under the crossing, near 8, the Amount is the mix itself.
        return curved >= mix ? mix : curved
    }

    /// True when a speed change changes nothing: its time map gives every moment from `start` to `end` as itself.
    ///
    /// Set back to normal speed, a clip can keep the effect (one in a real project of 496 clips had such a map). Until
    /// 3.4.2 it still counted as a speed change, and the clip got its neighbours' Amount and not one of its own. The map
    /// has to be exact to a thousandth of a second, cover the clip and run straight, or the speed change counts. What the
    /// map says after the clip's end is about another piece of the recording.
    static func keepsTime(_ settings: Data?, from start: Double, to end: Double) -> Bool {
        guard let settings, let xml = String(data: settings, encoding: .utf8),
              let map = xml.range(of: "<parameter name=\"Time Map\""),
              let close = xml.range(of: "</curve>", range: map.upperBound..<xml.endIndex) else { return false }
        var moments = [Double]()
        for point in xml[map.upperBound..<close.lowerBound].components(separatedBy: "<keypoint ").dropFirst() {
            func value(_ name: String) -> String? {
                guard let open = point.range(of: "<\(name)>"), let end = point.range(of: "</\(name)>", range: open.upperBound..<point.endIndex) else { return nil }
                return String(point[open.upperBound..<end.lowerBound])
            }
            // A time is written as "value timescale flags epoch". Tangents of -1 are ones nobody has set.
            let time = (value("time") ?? "").split(separator: " ").compactMap { Double($0) }
            guard time.count >= 2, time[1] > 0, let plays = value("value").flatMap({ Double($0) }), abs(time[0] / time[1] - plays) < 0.001,
                  value("inputTangentValue") == "-1", value("outputTangentValue") == "-1" else { return false }
            moments.append(time[0] / time[1])
            if time[0] / time[1] >= end - 0.001 { break }
        }
        guard moments.count >= 2, let first = moments.min(), let last = moments.max() else { return false }
        return first <= start + 0.001 && last >= end - 0.001
    }

    /// The settings an effect holds, by the names that lead to each: "Position/X". Without a value for one that changes over time.
    /// `isUsual` says that it is as when nobody has touched it.
    static func values(_ settings: Data?) -> [(name: String, value: Double?, isUsual: Bool)] {
        // Most effects hold no values at all until somebody sets one, and there can be four of them on each of a thousand clips.
        guard let settings, settings.range(of: Data("<curve ".utf8)) != nil,
              let root = try? XMLDocument(data: settings, options: [.nodeLoadExternalEntitiesNever]).rootElement() else { return [] }
        var found = [(name: String, value: Double?, isUsual: Bool)]()
        func look(_ parameter: XMLElement, _ way: String) {
            for inner in parameter.elements(forName: "parameter") {
                func text(_ element: XMLElement, _ name: String) -> String { element.attribute(forName: name)?.stringValue ?? "" }
                // These say how the inspector behaves, and are set in effects nobody has touched.
                guard !["Link Dimensions", "Can Apply Speed", "Ease In On First Keyframe"].contains(text(inner, "name")) else { continue }
                let name = way + text(inner, "name")
                if let curve = inner.elements(forName: "curve").first {
                    if !curve.elements(forName: "keypoint").isEmpty { found.append((name, nil, false)) }
                    else if let value = Double(text(curve, "value")) { found.append((name, value, abs(value - (Double(text(curve, "default")) ?? 0)) <= 1e-9)) }
                }
                look(inner, name + "/")
            }
        }
        // The outermost parameter is the effect itself.
        for effect in root.elements(forName: "parameter") { look(effect, "") }
        return found
    }

    /// The settings of an effect that are not as they are when nobody has touched them.
    static func changes(_ settings: Data?) -> [(name: String, value: Double?)] { values(settings).filter { !$0.isUsual }.map { ($0.name, $0.value) } }

    static func switchedOff(_ settings: Data?) -> Bool {
        guard let settings, let xml = String(data: settings, encoding: .utf8),
              let parameter = xml.range(of: "<parameter name="),
              let open = xml.range(of: "<flags>", range: parameter.upperBound..<xml.endIndex),
              let close = xml.range(of: "</flags>", range: open.upperBound..<xml.endIndex),
              let flags = Int(xml[open.upperBound..<close.lowerBound]) else { return false }
        return flags & 0x8000 != 0
    }
}

private struct Reader {
    let archive: KeyedArchive
    let frame: Double
    var clips = [MixClip]()
    var titles = [MixTitle]()
    var gaps = 0
    var transitions = 0
    var end = 0
    private var assets = [String: MediaReference]()
    private var assetHasAudio = [String: Bool]()
    /// The timelines of compound and multicam clips, which come with the files.
    private var sequences = [String: Int]()
    private var roles = [String: String]()
    /// The same with their subroles.
    private var fullRoles = [String: String]()

    init(archive: KeyedArchive, frame: Double) {
        self.archive = archive
        self.frame = frame
    }

    private func frames(_ seconds: Double) -> Int { Int((seconds / frame).rounded()) }
    private func range(_ index: Int) -> (start: Double, duration: Double)? {
        parseTimeRange(archive.string(index, "clippedRange")).map { ($0.start.seconds, $0.duration.seconds) }
    }

    // MARK: Media and roles

    mutating func readAssets() {
        for asset in archive.members(archive.top["media"]?.uid) {
            // A compound clip's own timeline is not a file. Taken for one, it would be measured by a file inside it.
            guard let identifier = archive.string(asset, "mediaIdentifier") else { continue }
            guard !archive.className(asset).hasPrefix("FFAnchored") else { sequences[identifier] = asset; continue }
            var reference = MediaReference()
            reference.identifier = identifier
            if let rep = archive.reference(asset, "originalMediaRep") {
                reference.relativePath = archive.string(rep, "projectRelativePath")
                reference.fileSize = archive.fields(rep)["fileSize"]?.int ?? archive.field(rep, "fileSize")?.int
            }
            reference.bookmark = bookmark(from: asset)
            reference.origin = parseTimeRange(archive.string(asset, "mediaRange"))?.start.seconds ?? 0
            assets[identifier] = reference
            assetHasAudio[identifier] = archive.fields(asset)["hasAudio"]?.bool ?? true
        }
    }

    private func bookmark(from asset: Int) -> Data? {
        var seen = Set<Int>()
        var queue = [asset]
        while let index = queue.popLast() {
            guard seen.insert(index).inserted, seen.count < 400 else { continue }
            if let target = archive.entries(index)["bookmark"], let data = archive.objects[target].data { return data }
            for (key, value) in archive.fields(index) where key != "$class" && key != "media" {
                if let target = value.uid, target > 0 { queue.append(target) }
                for item in value.list ?? [] { if let target = item.uid, target > 0 { queue.append(target) } }
            }
        }
        return nil
    }

    mutating func readRoles() {
        guard let data = archive.top["sourceRoleSetData"]?.uid.flatMap({ archive.fields($0)["NS.data"]?.data }),
              let set = try? KeyedArchive(data: data), let main = set.top["mainRoles"]?.uid else { return }
        for role in set.members(main) {
            let name = set.string(role, "name") ?? ""
            if let id = set.string(role, "uuid") { (roles[id], fullRoles[id]) = (name, name) }
            for child in set.members(set.reference(role, "subRoles")) {
                guard let id = set.string(child, "uuid") else { continue }
                roles[id] = name
                // Those Final Cut makes by itself have no name here.
                fullRoles[id] = set.string(child, "name").flatMap { $0.isEmpty || $0 == "$null" ? nil : "\(name).\($0)" } ?? name
            }
        }
    }

    // MARK: Structure

    /// Items laid end to end: the main storyline, or a connected storyline. Transitions overlap their neighbours and take no room.
    mutating func walkSequence(_ items: [Int], from origin: Double, row: MixClip.Row) {
        var time = origin
        var pad = 0
        for item in items {
            let kind = archive.className(item)
            if kind == "FFAnchoredTransition" {
                if row == .main { transitions += 1 }
                pad = frames((range(item)?.duration ?? 0) / 2)
                continue
            }
            var clip = item
            var audition = false
            if kind == "FFAnchoredStack", let active = archive.reference(item, "activeVariant") {
                clip = active
                audition = true
            }
            guard let own = range(clip) else { continue }
            if archive.classes(clip).contains("FFAnchoredGapGeneratorComponent") {
                if row == .main { gaps += 1 }
            } else {
                emit(clip, at: time, row: row, pad: pad, audition: audition)
            }
            walkConnected(clip, at: time, range: own)
            time += own.duration
            pad = 0
            if row == .main { end = max(end, frames(time)) }
        }
    }

    /// Items attached to a clip: titles, connected clips and connected storylines.
    private mutating func walkConnected(_ parent: Int, at parentTime: Double, range parentRange: (start: Double, duration: Double)) {
        for hung in archive.members(archive.reference(parent, "anchoredItems")) {
            // An audition stands for the clip it is showing, as in the main storyline. Until 3.4.2 one that hangs on a clip
            // was passed over without a word, so music being tried out that way was never set.
            let shown = archive.className(hung) == "FFAnchoredStack" ? archive.reference(hung, "activeVariant") : nil
            let item = shown ?? hung
            // A connected storyline has no range of its own. Its clock starts at zero.
            let own = range(item)
            var time = parentTime
            if let pair = parseTimeRange(archive.string(hung, "anchorPair") ?? archive.string(item, "anchorPair")) {
                // The pair holds the item's own time first, then the matching time on the clip it hangs from.
                time = parentTime + (pair.duration.seconds - parentRange.start) - (pair.start.seconds - ((range(hung) ?? own)?.start ?? 0))
            }
            let kind = archive.className(item)
            if kind == "FFAnchoredCollection", isStoryline(item) {
                walkSequence(archive.members(archive.reference(item, "containedItems")), from: time, row: .storyline)
            } else if let own {
                if kind == "FFAnchoredGeneratorComponent" {
                    title(item, at: time, duration: own.duration)
                } else if kind == "FFAnchoredCollection" || kind == "FFAnchoredMediaComponent" || archive.holdsClips(item) {
                    emit(item, at: time, row: .connected, pad: 0, audition: shown != nil)
                    walkConnected(item, at: time, range: own)
                }
            }
        }
    }

    /// A clip wraps exactly one media item. A storyline holds several items, or items that are clips themselves. So does a
    /// synchronized clip, and what is in that does not play one after the other.
    private func isStoryline(_ index: Int) -> Bool {
        if archive.isSoundClip(index) || archive.holdsClips(index) { return false }
        let contained = archive.members(archive.reference(index, "containedItems"))
        return contained.count > 1 || contained.contains { archive.className($0) != "FFAnchoredMediaComponent" }
    }

    private mutating func title(_ index: Int, at time: Double, duration: Double) {
        var text = ""
        var effectID = ""
        if let stack = archive.reference(index, "effectStack"), let effect = archive.reference(stack, "customEffect") {
            effectID = archive.string(effect, "effectID") ?? ""
            for value in archive.members(archive.reference(effect, "effectValues")) {
                guard let data = archive.field(value, "data")?.data, let xml = String(data: data, encoding: .utf8),
                      let open = xml.range(of: "<text>"), let close = xml.range(of: "</text>", range: open.upperBound..<xml.endIndex) else { continue }
                text = String(xml[open.upperBound..<close.lowerBound])
                    .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&amp;", with: "&")
            }
        }
        titles.append(MixTitle(name: archive.string(index, "displayName") ?? "", text: text, effect: effectID, start: frames(time), frames: frames(duration)))
    }

    // MARK: Clips

    private mutating func emit(_ index: Int, at time: Double, row: MixClip.Row, pad: Int, audition: Bool) {
        guard let own = range(index), let id = archive.string(index, "persistentID") else { return }
        var clip = MixClip(id: id, name: archive.string(index, "displayName") ?? "", row: row, start: frames(time), frames: frames(own.duration))
        clip.startPad = pad
        // Set for every clip, also one whose volume was never touched and so has no volume line yet:
        // the first line written for it must be on the clip's clock too.
        clip.curveOrigin = own.start
        clip.audition = audition
        if let plays = archive.field(index, "playEnable") { clip.enabled = plays.bool ?? (plays.int != 0) }
        // What it holds has files, volumes and settings of its own. None of them stands for the whole.
        if archive.holdsClips(index) {
            (clip.hasAudio, clip.holdsClips) = (false, true)
            clip.nested = clip.enabled && archive.holdsSound(index, sequences: sequences) != false
            clips.append(clip)
            return
        }
        let isRetimed = row == .main && dress(&clip, from: index)

        // Find the component that plays the sound, and where the clip starts inside its media file.
        var component: Int?
        var componentTime = own.start
        var hasVideo = false
        /// The first component with a picture: for its role, and for a clip in which nothing sounds.
        var pictured: (item: Int, time: Double)?
        if archive.className(index) == "FFAnchoredMediaComponent" {
            component = index
            hasVideo = archive.fields(index)["hasVideo"]?.bool ?? false
            if hasVideo { pictured = (index, own.start) }
        } else {
            let start = RationalTime(archive.string(index, "unclippedStart") ?? "")?.seconds
            // The media item itself, or for a clip of sound alone the gap its sound hangs on (`isSoundClip`).
            let sound = archive.isSoundClip(index)
            for item in archive.members(archive.reference(index, "containedItems"))
            where archive.className(item) == "FFAnchoredMediaComponent" || (sound && archive.classes(item).contains("FFAnchoredGapGeneratorComponent")) {
                var itemTime = own.start
                if let start, let inner = range(item) { itemTime = inner.start + (own.start - start) }
                if archive.fields(item)["hasVideo"]?.bool == true {
                    hasVideo = true
                    if pictured == nil { pictured = (item, itemTime) }
                }
                if archive.fields(item)["hasAudio"]?.bool == true { component = item; componentTime = itemTime; break }
                for attached in archive.members(archive.reference(item, "anchoredItems"))
                where archive.className(attached) == "FFAnchoredMediaComponent" && archive.fields(attached)["hasAudio"]?.bool == true {
                    var audioTime = itemTime
                    if let pair = parseTimeRange(archive.string(attached, "anchorPair")) {
                        audioTime = pair.start.seconds + (itemTime - pair.duration.seconds)
                    }
                    component = attached
                    componentTime = audioTime
                    break
                }
                if component != nil { break }
            }
        }
        clip.audioOnly = !hasVideo
        let pace = archive.pace(index)
        clip.fitted.pace = pace
        clip.roles.picture = pictured.flatMap { archive.string($0.item, "roleUID") }.flatMap { fullRoles[$0] }
        guard let component, let reference = archive.reference(component, "media"),
              let identifier = archive.string(reference, "mediaIdentifier"), var media = assets[identifier] else {
            clip.hasAudio = false
            clip.nested = holdsClips(index, sound: component)
            if row == .main, component == nil, let pictured, let reference = archive.reference(pictured.item, "media"),
               let identifier = archive.string(reference, "mediaIdentifier"), var media = assets[identifier] {
                media.libraryID = archive.string(reference, "library")
                clip.picture = (media, pictured.time - own.start * (1 - pace) - media.origin, isRetimed)
            }
            clips.append(clip)
            return
        }
        media.libraryID = archive.string(reference, "library")
        clip.media = media
        // A clip with a picture and no sound, such as a still image, is a bare media component that says so itself. Its file
        // does not: Final Cut leaves the mark out there. Until 3.4.2 only the file was asked, so such a clip counted as
        // having sound, and one with a speed change was planned as dialogue.
        clip.hasAudio = archive.fields(component)["hasAudio"]?.bool != false && (assetHasAudio[identifier] ?? true)
        clip.sourceStart = componentTime - media.origin
        clip.fitted.shift = (clip.sourceStart - own.start) * (1 - pace)
        clip.role = archive.string(component, "roleUID").flatMap { roles[$0] }
        clip.roles.sound = archive.string(component, "roleUID").flatMap { fullRoles[$0] }

        // Volume, and whether it changes over time.
        if let stack = archive.reference(index, "audioEffects") {
            if let levels = archive.entries(archive.reference(stack, "audioChannelsData"))["audioLevelChannelData"],
               let xml = archive.objects[levels].data.flatMap({ String(data: $0, encoding: .utf8) }),
               let volume = xml.range(of: "<parameter name=\"Volume\"") {
                let body = String(xml[volume.lowerBound...])
                clip.keyframed = body.contains("<keypoint")
                clip.curve = VolumeCurve(document: xml)
                if let value = Self.attribute("value", after: "<curve", in: body), let linear = Double(value) {
                    clip.volume = linear > 0 ? 20 * log10(linear) : -96
                }
            }
            for effect in archive.members(archive.reference(stack, "effects")) where archive.string(effect, "displayName") == "Gain" {
                if let xml = archive.field(effect, "channelData")?.data.flatMap({ String(data: $0, encoding: .utf8) }),
                   let gain = xml.range(of: "name=\"Gain [dB]\""),
                   let value = Self.attribute("value", after: "<curve", in: String(xml[gain.upperBound...])), let raw = Double(value) {
                    clip.gain = raw / 10 - 96
                }
            }
        }
        for name in enhancements(of: index) {
            switch name {
            case "Compressor": clip.loudness = true
            case "AUSoundIsolation": clip.voiceIsolation = true
            case "Retiming": clip.retimed = true
            default: break
            }
        }
        if clip.retimed, let map = archive.timeMaps(index).first(where: { $0.count > 1 }), let moments = Self.moments(map, from: own.start, to: own.start + own.duration) {
            // `sourceStart` takes the clip's clock for the recording's. The map says how far it is from that.
            let start = clip.sourceStart + moments.lowerBound - own.start, end = clip.sourceStart + moments.upperBound - own.start
            // The beginning of the file, by the clip's clock.
            let first = -clip.fitted.shift / clip.fitted.pace
            if start > first - 0.05, end - start > 0.01 { clip.played = max(first, start)...max(first + 0.01, end) }
        }
        clip.loudnessAmount = loudnessFound?.amount
        clip.loudnessUniformity = loudnessFound?.uniformity
        clip.isolationAmount = isolationFound
        clips.append(clip)
    }

    /// Fills in what the edits want to know about a clip of the main storyline: where its picture was moved to, how its sound is
    /// laid out, and whether there is anything on it that no field tells. Says whether it has a speed change.
    private func dress(_ clip: inout MixClip, from index: Int) -> Bool {
        func effects(_ stack: Int?, _ list: String) -> [(name: String, settings: Data?)] {
            guard let stack else { return [] }
            return archive.members(archive.reference(stack, list)).map { (archive.string($0, "displayName") ?? "", archive.field($0, "channelData")?.data) }
        }
        let items = archive.members(archive.reference(index, "containedItems")), hung = items.flatMap { archive.members(archive.reference($0, "anchoredItems")) }
        let layout = archive.reference(index, "audioComponentsLayoutMap").flatMap { archive.reference($0, "primaryLayout") }.map { archive.members(archive.reference($0, "layoutItems")) } ?? []
        let channels = layout.map { archive.members(archive.reference($0, "channelMap")).compactMap { archive.objects[$0].int.map { Int($0) + 1 } } }
        if !channels.isEmpty, !channels.contains(where: \.isEmpty) { clip.channels = channels }

        let pictures = [archive.reference(index, "videoEffects"), archive.reference(index, "effectStack")] + (items + hung).map { archive.reference($0, "effectStack") }
        let sounds = [archive.reference(index, "audioEffects")] + layout.map { archive.reference($0, "effectStack") }
        // Effects somebody put on.
        clip.dressed = (pictures + sounds).contains { stack in effects(stack, "effects").contains { !MixTimeline.switchedOff($0.settings) } }
        // And those every clip has. In a copy most are there without any settings, which means that they do nothing. Loudness and
        // Voice Isolation have fields of their own. Final Cut sets Color Conform by itself, and Rate Conform on footage of another
        // rate than the project's.
        var isRetimed = false
        for (stacks, isSound) in [(pictures, false), (sounds, true)] {
            for effect in stacks.flatMap({ effects($0, "intrinsicEffects") }) where effect.settings != nil && !MixTimeline.switchedOff(effect.settings) {
                switch effect.name {
                case "Compressor", "AUSoundIsolation", "Color Conform", "Rate Conform": break
                case "Retiming":
                    if let own = range(index), !MixTimeline.keepsTime(effect.settings, from: own.start, to: own.start + own.duration) { isRetimed = true }
                case "Transform":
                    let changes = MixTimeline.changes(effect.settings), known = ["Position/X", "Position/Y", "Scale (All)/Scale X", "Scale (All)/Scale Y"]
                    func value(_ place: Int) -> Double? { changes.first { $0.name == known[place] }?.value }
                    if changes.contains(where: { $0.value == nil || !known.contains($0.name) }) { clip.dressed = true }
                    let placement = MixPlacement(x: value(0) ?? 0, y: value(1) ?? 0, width: value(2) ?? 1, height: value(3) ?? 1)
                    if placement != MixPlacement(), !changes.contains(where: { $0.value == nil }) { clip.placement = placement }
                // Without settings, or not there at all, until somebody switches them on. Their usual values do something too.
                case "Cinematic", "Stabilization", "Rolling Shutter", "Natural Motion Blur": clip.dressed = true
                // Fit is 0, and is there only when somebody went back to it. Fill is 1 and None is 2.
                case "Spatial Conform":
                    for change in MixTimeline.changes(effect.settings) {
                        if change.name == "Type", let fit = [1: MixFit.fill, 2: .unscaled][change.value], clip.fit ?? fit == fit { clip.fit = fit } else { clip.dressed = true }
                    }
                default: if isSound || !MixTimeline.changes(effect.settings).isEmpty { clip.dressed = true }
                }
            }
        }
        return isRetimed
    }

    /// The moments of the recording that go by while an item plays from `start` to `end` of its own clock.
    static func moments(_ map: [(time: Double, media: Double)], from start: Double, to end: Double) -> ClosedRange<Double>? {
        func moment(_ time: Double) -> Double? {
            for (here, next) in zip(map, map.dropFirst()) where next.time > here.time && time > here.time - 0.05 && time < next.time + 0.05 {
                return here.media + (next.media - here.media) * (time - here.time) / (next.time - here.time)
            }
            return nil
        }
        guard let first = moment(start), let last = moment(end) else { return nil }
        // A clip can play backwards, or turn around on the way.
        let all = [first, last] + map.filter { $0.time > start && $0.time < end }.map(\.media)
        return all.min()!...all.max()!
    }

    /// Whether a clip for which no sound file was found holds other clips all the same. The three kinds Final Cut makes today are
    /// known by their marks (`KeyedArchive.holdsClips`). These two signs are for what an older library may hold: a clip or an
    /// audition inside it, or a part with sound whose media is not among the files of the copy. Pictures, titles and gaps are
    /// neither.
    private func holdsClips(_ index: Int, sound component: Int?) -> Bool {
        if let component, archive.fields(component)["hasAudio"]?.bool == true,
           let reference = archive.reference(component, "media"), archive.string(reference, "mediaIdentifier") != nil { return true }
        return archive.members(archive.reference(index, "containedItems")).contains { item in
            archive.classes(item).contains("FFAnchoredCollection") || archive.className(item) == "FFAnchoredStack"
        }
    }

    /// The Loudness settings of the clip last looked at by `enhancements`.
    private var loudnessFound: (amount: Double, uniformity: Double)?
    private var isolationFound: Double?

    /// Names of the audio enhancements switched on for a clip. Final Cut stores Loudness as a compressor.
    private mutating func enhancements(of clip: Int) -> Set<String> {
        var names = Set<String>()
        loudnessFound = nil
        isolationFound = nil
        var seen = Set<Int>()
        var queue: [(Int, Int)] = [(clip, 0)]
        let skipped: Set<String> = ["$class", "media", "persistedAnchoredObject", "metadata", "videoEffects", "savedAnalyzingAudioEffects", "effects"]
        let own = range(clip)
        while let (index, depth) = queue.popLast() {
            guard seen.insert(index).inserted, depth <= 7, seen.count < 600 else { continue }
            let item = archive.fields(index)
            for effect in archive.members(item["intrinsicEffects"]?.uid) {
                if archive.string(effect, "displayName") == "Retiming", let own, MixTimeline.keepsTime(archive.field(effect, "channelData")?.data, from: own.start, to: own.start + own.duration) { continue }
                if let name = archive.string(effect, "displayName"), !MixTimeline.switchedOff(archive.field(effect, "channelData")?.data) { names.insert(name) }
                if archive.string(effect, "displayName") == "Compressor", let settings = MixTimeline.loudnessSettings(archive.field(effect, "channelData")?.data) {
                    loudnessFound = settings
                }
                if archive.string(effect, "displayName") == "AUSoundIsolation", let amount = MixTimeline.isolationAmount(archive.field(effect, "channelData")?.data) {
                    isolationFound = amount
                }
            }
            for (key, value) in item where !skipped.contains(key) {
                // Items attached to the clip itself are separate clips and titles.
                if depth == 0 && key == "anchoredItems" { continue }
                if let target = value.uid, target > 0 { queue.append((target, depth + 1)) }
                for member in value.list ?? [] { if let target = member.uid, target > 0 { queue.append((target, depth + 1)) } }
            }
        }
        return names
    }

    /// Reads `name="…"` from the first tag that starts with `tag`.
    private static func attribute(_ name: String, after tag: String, in text: String) -> String? {
        guard let open = text.range(of: tag), let close = text.range(of: ">", range: open.upperBound..<text.endIndex),
              let key = text.range(of: " \(name)=\"", range: open.upperBound..<close.lowerBound),
              let end = text.range(of: "\"", range: key.upperBound..<close.lowerBound) else { return nil }
        return String(text[key.upperBound..<end.lowerBound])
    }
}
