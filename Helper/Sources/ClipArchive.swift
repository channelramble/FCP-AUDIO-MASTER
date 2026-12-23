import Foundation

struct CaptionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Final Cut's private clipboard type for timeline items.
let finalCutClipboardType = "com.apple.flexo.proFFPasteboardUTI"

/// What the helper needs to know about the timeline it pastes into.
struct TimelineFormat: Equatable {
    /// Duration of one timeline frame.
    var frameDuration: RationalTime
    /// Archived frame rectangle, for example `{{0, 0}, {3840, 2160}}`.
    var frameBounds: String
    var colorSpace: Int64?
    /// The library's archived role set, passed back unchanged with pasted titles.
    var roleSet: Data?
    /// Role assigned to pasted titles.
    var titleRole: String?

    var frameSize: (width: Double, height: Double)? {
        let numbers = frameBounds.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
        return numbers.count == 4 ? (numbers[2], numbers[3]) : nil
    }
}

extension KeyedArchive {
    /// A clip of sound with no picture of its own: a recorded voice-over, or audio detached from its video. Final Cut
    /// keeps it as a clip that holds one gap, with the sound hung on the gap. The clip carries the name the timeline
    /// shows ("vo1"), the volume and the enhancements; the piece on the gap ("vo1 - a1") carries none of them.
    ///
    /// Until 3.2 the balance took such a clip for a storyline of one gap, and the piece on the gap for the clip: so its
    /// Loudness read as off whatever it was set to. Found on 2026-12-20, when the user's voice-overs, set to
    /// Loudness 31 like the clips around them, were reported as playing 12 dB under the rest. Until 3.4.2 the caption
    /// command looked for the sound beside the gap only, and refused every such clip: "has no media file to transcribe".
    func isSoundClip(_ index: Int) -> Bool {
        let contained = members(reference(index, "containedItems"))
        guard contained.count == 1, classes(contained[0]).contains("FFAnchoredGapGeneratorComponent") else { return false }
        let hung = members(reference(contained[0], "anchoredItems"))
        guard !hung.isEmpty, hung.allSatisfy({ className($0) == "FFAnchoredMediaComponent" && fields($0)["hasVideo"]?.bool != true }) else { return false }
        return fields(index)["audioComponentsLayoutMap"] != nil || hung.count == 1
    }

    /// A clip that holds other clips. A compound clip and a multicam clip are of a class of their own and point to a timeline
    /// that comes with the media of the copy; a synchronized clip is a collection like any other, marked as a compound one.
    /// The container of the whole timeline has that mark as well, a connected storyline has another ("isSpine").
    func holdsClips(_ index: Int) -> Bool {
        ["FFAnchoredClip", "FFAnchoredAngle"].contains(className(index)) || fields(index)["isCompoundClip"]?.bool == true
    }

    /// Whether something in a clip that holds others has sound. What a compound or a multicam clip holds lies in a timeline of its own,
    /// which comes with the media of the copy: `sequences`, by their identifiers. Without it the answer is nil. Titles and logos are
    /// made into compound clips as well, and there is nothing to balance in those. What hangs on the clip itself is not inside it.
    func holdsSound(_ index: Int, sequences: [String: Int]) -> Bool? {
        var seen = Set<Int>(), isMissing = false
        func sounds(_ item: Int) -> Bool {
            guard seen.insert(item).inserted else { return false }
            if className(item) == "FFAnchoredMediaComponent", fields(item)["hasAudio"]?.bool == true { return true }
            var inside = (item == index ? ["containedItems"] : ["containedItems", "anchoredItems", "stackItems"]).flatMap { members(reference(item, $0)) }
            if let media = reference(item, "media"), className(media) == "FFClipRef" {
                if let own = string(media, "mediaIdentifier").flatMap({ sequences[$0] }).flatMap({ reference($0, "primaryObject") }) { inside.append(own) } else { isMissing = true }
            }
            return inside.contains(where: sounds)
        }
        return sounds(index) ? true : isMissing ? nil : false
    }

    /// How many seconds of its recording go by in one second of an item's own clock: 1, unless Final Cut has fitted the footage to
    /// the project's frame rate. It does that by itself where the two are nearly the same, frame by frame: 60 becomes 59.94, 25
    /// becomes 24. Such a clip plays a little slower or faster than it was recorded, and its clock goes at that pace from timecode
    /// zero on. By a phone's timecode, which is the time of day, it is more than a minute off in the evening.
    ///
    /// The effect is a box in the inspector, named "60 converted to 59.94" in Final Cut's own language, and can be unticked. Seen
    /// on 2026-12-23 with every pair of common rates. Until 3.4.2 nothing here knew of it: a caption was made of another part of the
    /// recording, and levels were measured there.
    func pace(_ index: Int) -> Double {
        let effects = ["videoEffects", "audioEffects", "effectStack"].flatMap { key in reference(index, key).map { members(reference($0, "intrinsicEffects")) } ?? [] }
        for effect in effects where string(effect, "displayName") == "Rate Conform" || className(effect).hasPrefix("FFRateConform") {
            guard let xml = field(effect, "channelData")?.data.flatMap({ String(data: $0, encoding: .utf8) }),
                  let end = xml.range(of: "\" id=\"1001\""), let open = xml.range(of: "<parameter name=\"", options: .backwards, range: xml.startIndex..<end.lowerBound),
                  let value = xml.range(of: " value=\"", range: end.upperBound..<xml.endIndex), xml[value.upperBound...].hasPrefix("1\"") else { continue }
            let rates = xml[open.upperBound..<end.lowerBound].split { !($0.isASCII && $0.isNumber) && $0 != "." && $0 != "," }
                .compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }.map { $0 == $0.rounded() ? $0 : $0.rounded(.up) * 1000 / 1001 }
            if rates.count == 2, rates.allSatisfy({ $0 > 0 }) { return rates[1] / rates[0] }
        }
        return 1
    }

    /// The speed of an item as Final Cut keeps it: an effect named "Retiming" with a "Time Map", points that say which moment
    /// of the recording (`media`) plays at which moment of the item's own clock (`time`), both in seconds. One for each
    /// place the item keeps effects in. A piece cut from a clip carries the points of the whole clip.
    func timeMaps(_ index: Int) -> [[(time: Double, media: Double)]] {
        let effects = ["audioEffects", "videoEffects", "effectStack"].flatMap { key in reference(index, key).map { members(reference($0, "intrinsicEffects")) } ?? [] }
        return effects.compactMap { effect in
            guard string(effect, "displayName") == "Retiming" || className(effect).hasPrefix("FFRetiming"),
                  let xml = field(effect, "channelData")?.data.flatMap({ String(data: $0, encoding: .utf8) }),
                  let name = xml.range(of: "name=\"Time Map\""), let end = xml.range(of: "</curve>", range: name.upperBound..<xml.endIndex) else { return nil }
            func number(_ tag: String, in point: String) -> String? {
                guard let open = point.range(of: "<\(tag)>"), let close = point.range(of: "</\(tag)>", range: open.upperBound..<point.endIndex) else { return nil }
                return String(point[open.upperBound..<close.lowerBound])
            }
            return xml[name.upperBound..<end.lowerBound].components(separatedBy: "<keypoint ").dropFirst().compactMap { point -> (time: Double, media: Double)? in
                // A time is written "value timescale flags epoch".
                let time = number("time", in: point)?.split(separator: " ").compactMap { Double($0) } ?? []
                guard time.count >= 2, time[1] > 0, let media = number("value", in: point).flatMap({ Double($0) }) else { return nil }
                return (time[0] / time[1], media)
            }
        }
    }

    /// Whether an item plays at another speed than it was recorded, or another part of the recording than its clock says.
    /// The effect also stays on an item that was put back to 100 %, so its presence says nothing. The map does: between any
    /// two of its points as much of the recording must go by as time. What comes after the item's end does not count,
    /// give or take a frame: a clip that is sped up further on, and cut before that, plays as it was recorded.
    func hasSpeedChange(_ index: Int) -> Bool {
        let end = parseTimeRange(string(index, "clippedRange")).map { $0.start.seconds + $0.duration.seconds } ?? .infinity
        return timeMaps(index).contains { points in
            zip(points, points.dropFirst()).contains { here, next in
                let time = next.time - here.time, media = next.media - here.media
                return here.time < end - 0.05 && abs(media - time) > max(0.005, abs(time) * 0.001)
            }
        }
    }
}

/// The selected timeline clip, read from what Final Cut puts on the clipboard for it.
struct SourceClip {
    var name: String
    /// Final Cut's bookmark for the media file holding the clip's audio, when the file lives outside the library.
    var bookmark: Data?
    /// Path of the media inside its event, for example `Original Media/IMG_0602.mov`.
    var relativePath: String?
    var libraryID: String?
    var fileSize: Int64?
    /// Seconds from the start of the media file to the first frame of the clip.
    var mediaStart: Double
    /// Length of the whole media file in seconds, when Final Cut recorded it.
    var mediaDuration: Double?
    /// How many seconds of the media file go by in one second of the timeline (`KeyedArchive.pace`).
    var pace = 1.0
    /// Length of the clip in timeline frames.
    var frames: Int
    var format: TimelineFormat
    /// The clip was copied without its timeline, and `format` is that of its own film (`play(in:)`).
    var isBare = false
    /// How long the clip says it is, in seconds. A sound need not end with a frame.
    private var length: Double

    var duration: Double { Double(frames) * format.frameDuration.seconds }
    /// Where in the media file the clip ends, in seconds.
    var mediaEnd: Double { mediaStart + duration * pace }

    /// Words timed in the media file's seconds, as the timeline plays them from the clip's first frame on.
    func played(_ words: [SpokenWord]) -> [SpokenWord] {
        pace == 1 ? words : words.map { word in
            var word = word
            (word.start, word.end) = (mediaStart + (word.start - mediaStart) / pace, mediaStart + (word.end - mediaStart) / pace)
            return word
        }
    }

    /// What was copied: a clip inside the container that stands for the timeline, or bare.
    private static func opened(_ clipboard: Data) throws -> (archive: KeyedArchive, container: Int, bare: Bool) {
        guard let outer = try BinaryPlist.read(clipboard).dict, let inner = outer["ffpasteboardobject"]?.data else {
            throw CaptionError("Final Cut did not put a timeline clip on the clipboard.")
        }
        let archive = try KeyedArchive(data: inner)
        // A clip of the main storyline is copied inside a container that stands for the timeline. A sound clip connected
        // to another clip is copied bare.
        guard let root = archive.top["root"]?.uid else { throw CaptionError("Select one clip in the timeline, then press ⇧⌘J.") }
        let copied = archive.members(archive.entries(root)["objects"])
        guard copied.count == 1, let first = copied.first else { throw CaptionError("Select one speaking clip, then press ⇧⌘J.") }
        guard archive.string(first, "displayName") != "__timelineContainerClip" else { return (archive, first, false) }
        // Several takes of a voice-over are an audition, which stands for the one it plays.
        let clip = archive.className(first) == "FFAnchoredStack" ? archive.reference(first, "activeVariant") ?? first : first
        guard archive.fields(clip)["anchoredLane"] != nil, archive.reference(clip, "videoProps") != nil else {
            throw CaptionError("Select one clip in the timeline, then press ⇧⌘J.")
        }
        return (archive, clip, true)
    }

    private static func format(_ archive: KeyedArchive, _ container: Int) throws -> TimelineFormat {
        let props = archive.entries(archive.reference(container, "videoProps"))
        let rate = archive.entries(props["FRD"])
        guard let frameValue = rate["value"].flatMap({ archive.objects[$0].int }),
              let frameScale = rate["timescale"].flatMap({ archive.objects[$0].int }), frameValue > 0, frameScale > 0,
              let bounds = props["PB"].flatMap({ archive.objects[$0].string }) else {
            throw CaptionError("Could not read this timeline's frame rate.")
        }
        let roles = archive.top["sourceRoleSetData"]?.uid.flatMap { archive.fields($0)["NS.data"]?.data }
        return TimelineFormat(
            frameDuration: RationalTime(frameValue, frameScale),
            frameBounds: bounds,
            colorSpace: props["CSE"].flatMap { archive.objects[$0].int },
            roleSet: roles,
            titleRole: roles.flatMap { subtitleRole(in: $0) })
    }

    /// The format of the timeline something was copied from. Nil for a copy that does not say.
    static func timeline(of clipboard: Data) -> TimelineFormat? {
        guard let copy = try? opened(clipboard), !copy.bare else { return nil }
        return try? format(copy.archive, copy.container)
    }

    /// Puts a clip that was copied bare into its timeline. It says how long it is in seconds, and its film may have another frame rate.
    /// Until 3.4.2 its captions were laid on the frames of the film: beside those of the timeline, one of them reached past the clip, and
    /// all were taken back as misplaced. None reaches past the end of a sound that ends within a frame.
    mutating func play(in timeline: TimelineFormat) {
        guard isBare else { return }
        format = timeline
        frames = max(1, Int((length / timeline.frameDuration.seconds + 0.02).rounded(.down)))
    }

    init(clipboard: Data) throws {
        let (archive, container, bare) = try Self.opened(clipboard)
        isBare = bare
        format = try Self.format(archive, container)

        // A connected clip is copied inside a gap that carries it.
        var items = bare ? [container] : archive.members(archive.reference(container, "containedItems"))
        if !bare, items.count == 1, archive.className(items[0]) == "FFAnchoredGapGeneratorComponent" {
            items = archive.members(archive.reference(items[0], "anchoredItems"))
        }
        guard items.count == 1, let selected = items.first else {
            throw CaptionError("Select one speaking clip, then press ⇧⌘J.")
        }
        // An audition stands for the clip it is showing.
        let clip = archive.className(selected) == "FFAnchoredStack" ? archive.reference(selected, "activeVariant") ?? selected : selected
        name = archive.string(clip, "displayName") ?? "Clip"
        let kind = archive.className(clip)
        guard kind == "FFAnchoredCollection" || kind == "FFAnchoredMediaComponent", !archive.holdsClips(clip) else {
            if archive.classes(clip).contains("FFAnchoredGeneratorComponent") {
                throw CaptionError("That is a title or generator. Select the speaking clip under it.")
            }
            throw CaptionError("“\(name)” is a compound, multicam or synced clip. Open it and caption the clip inside.")
        }
        guard let range = parseTimeRange(archive.string(clip, "clippedRange")),
              let timeline = parseTimeRange(archive.string(container, "clippedRange")) else {
            throw CaptionError("Could not read the range of “\(name)”.")
        }
        let frame = format.frameDuration.seconds
        length = timeline.duration.seconds
        frames = Int((length / frame).rounded())
        guard frames > 0 else { throw CaptionError("“\(name)” is empty.") }

        // A speed change makes the timeline length differ from the source length.
        let retimed = abs(range.duration.seconds - timeline.duration.seconds) > frame / 2 ||
            archive.fields(clip).keys.contains { $0.lowercased().contains("retim") || $0.lowercased().contains("timemap") }
        guard !retimed else {
            throw CaptionError("“\(name)” has a speed change. Captions need a clip at normal speed.")
        }

        // Find the component that plays the audio and map clip time to its media file.
        pace = archive.pace(clip)
        var clipTime = range.start.seconds * pace
        var component: Int?
        if kind == "FFAnchoredMediaComponent" {
            component = clip
        } else {
            let start = RationalTime(archive.string(clip, "unclippedStart") ?? "")?.seconds
            let contained = archive.members(archive.reference(clip, "containedItems"))
            var fallback: (index: Int, time: Double)?
            // The media item itself, or for a clip of sound alone the gap its sound hangs on (`isSoundClip`).
            let sound = archive.isSoundClip(clip)
            for item in contained where sound || archive.className(item) == "FFAnchoredMediaComponent" {
                // The primary item starts where the clip's own time starts.
                var itemTime = clipTime
                if let start, let own = parseTimeRange(archive.string(item, "clippedRange")) {
                    itemTime = own.start.seconds + (clipTime - start)
                }
                if archive.fields(item)["hasAudio"]?.bool == true { component = item; clipTime = itemTime; break }
                for anchored in archive.members(archive.reference(item, "anchoredItems"))
                where archive.className(anchored) == "FFAnchoredMediaComponent" && archive.fields(anchored)["hasAudio"]?.bool == true {
                    var audioTime = itemTime
                    if let pair = parseTimeRange(archive.string(anchored, "anchorPair")) {
                        // The pair holds the audio's own time first, then the matching time on the video.
                        audioTime = pair.start.seconds + (itemTime - pair.duration.seconds)
                    }
                    component = anchored
                    clipTime = audioTime
                    break
                }
                if component != nil { break }
                if fallback == nil { fallback = (item, itemTime) }
            }
            if component == nil, let fallback { component = fallback.index; clipTime = fallback.time }
        }
        guard let component, let reference = archive.reference(component, "media") else {
            throw CaptionError("“\(name)” has no media file to transcribe.")
        }
        // Until 3.4.2 only the test above looked for a speed change, and it never found one: the clip's length and its range
        // are both in timeline time. The caption then came from another part of the recording, or the clip was said to lie
        // outside its media file.
        guard !archive.hasSpeedChange(clip), !archive.hasSpeedChange(component) else {
            throw CaptionError("“\(name)” has a speed change. Captions need a clip at normal speed.")
        }
        let identifier = archive.string(reference, "mediaIdentifier")
        let assets = archive.members(archive.top["media"]?.uid)
        guard let asset = assets.first(where: { archive.string($0, "mediaIdentifier") == identifier }) ?? (assets.count == 1 ? assets.first : nil) else {
            throw CaptionError("“\(name)” is a compound, multicam or synced clip. Open it and caption the clip inside.")
        }
        guard archive.fields(asset)["hasAudio"]?.bool != false else {
            throw CaptionError("“\(name)” has no audio to transcribe.")
        }
        let mediaRange = parseTimeRange(archive.string(asset, "mediaRange"))
        mediaStart = clipTime - (mediaRange?.start.seconds ?? 0)
        mediaDuration = mediaRange?.duration.seconds

        bookmark = Self.bookmark(in: archive, from: asset)
        libraryID = archive.string(reference, "library")
        if let rep = archive.reference(asset, "originalMediaRep") {
            relativePath = archive.string(rep, "projectRelativePath")
            fileSize = archive.fields(rep)["fileSize"]?.int ?? archive.field(rep, "fileSize")?.int
        }
        guard bookmark != nil || relativePath != nil else {
            throw CaptionError("Final Cut did not say where the media for “\(name)” is stored.")
        }
    }

    /// The media file on disk. `editor` is the running Final Cut process.
    func media(editor: pid_t) throws -> URL {
        var stale = false
        if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let relativePath, let url = MediaLocator.find(relativePath: relativePath, libraryID: libraryID, fileSize: fileSize, editor: editor) {
            return url
        }
        // A folder that macOS keeps the helper out of looks the same as a drive that is not there.
        throw CaptionError("Could not find the media for “\(name)”. Connect its drive, or allow its folder in System Settings › Privacy & Security › Files & Folders.")
    }

    /// Finds the file bookmark stored with an asset's original media.
    private static func bookmark(in archive: KeyedArchive, from asset: Int) -> Data? {
        var seen = Set<Int>()
        var queue = [asset]
        while let index = queue.popLast() {
            guard seen.insert(index).inserted, seen.count < 4000 else { continue }
            if let target = archive.entries(index)["bookmark"], let data = archive.objects[target].data { return data }
            func follow(_ value: Plist) {
                switch value {
                case .uid(let target): if target > 0, target < archive.objects.count { queue.append(target) }
                case .array(let items), .set(let items): items.forEach(follow)
                default: break
                }
            }
            for (key, value) in archive.fields(index) where key != "$class" { follow(value) }
        }
        return nil
    }
}

/// Picks the role Final Cut gives generated subtitles, from a library's archived role set.
func subtitleRole(in roleSet: Data, language: String = "en") -> String? {
    guard let archive = try? KeyedArchive(data: roleSet), let main = archive.top["mainRoles"]?.uid else { return nil }
    func subroles(_ name: String) -> [Int]? {
        guard let role = archive.members(main).first(where: { archive.string($0, "name") == name }) else { return nil }
        let children = archive.members(archive.reference(role, "subRoles"))
        return children.isEmpty ? [role] : children
    }
    if let subtitles = subroles("subtitles") {
        let spoken = subtitles.filter { archive.string($0, "languageIdentifier") != nil }
        let match = spoken.first { archive.string($0, "languageIdentifier")?.hasPrefix(language) == true } ?? spoken.first ?? subtitles.first
        if let match, let id = archive.string(match, "uuid") { return id }
    }
    return subroles("titles")?.first.flatMap { archive.string($0, "uuid") }
}
