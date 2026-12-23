import CoreGraphics
import Foundation

/// A media file the way a Final Cut project file describes it.
struct EditAsset: Equatable {
    var identifier: String
    var name: String
    /// Its first timecode and its length.
    var start: RationalTime
    var length: RationalTime
    var hasVideo = true
    var hasAudio = true
    /// Final Cut's name for the format, for example `FFVideoFormat3840x2160p60`. A phone held upright records a level picture and
    /// says that it is to be turned, so its films have the same name. Nil for sizes that have none.
    var format: String?
    var frame: RationalTime?
    var width = 0
    var height = 0
    /// Color primaries, transfer and matrix, a byte each. 0 for colors known to be none of those with a name.
    var color: Int64?
    var isStill = false
    var videoSources = 1
    var audioSources = 1
    var channels = 2
    var rate = 48000
    /// Set when the recording has a second picture inside, as a phone's cinematic ones do. Handed back as it is.
    var auxiliary: Int64?
    /// Its timecode is shown as drop frame.
    var dropsFrames = false

    /// How long each picture is there, going by the format's name first.
    var picture: RationalTime? { format.flatMap { EditShoot.parse(format: $0) }?.frame ?? frame }

    /// "1-1-1 (Rec. 709)", as project files write a color space. Nil for one whose name is not known: Final Cut then goes by
    /// the file.
    static func colorName(_ code: Int64?) -> String? {
        switch code {
        case 0x010101: return "1-1-1 (Rec. 709)"
        case 0x060106: return "6-1-6 (Rec. 601 (NTSC))"
        case 0x050106: return "5-1-6 (Rec. 601 (PAL))"
        case 0x090109: return "9-1-9 (Rec. 2020)"
        case 0x091209: return "9-18-9 (Rec. 2020 HLG)"
        case 0x091009: return "9-16-9 (Rec. 2020 PQ)"
        // Pictures. The format has no name for it, only the numbers.
        case 0x010D01: return "1-13-1"
        default: return nil
        }
    }

    /// The same three numbers for a color profile. For a recording in a standard format a copy has nothing else that says
    /// whether it is HDR.
    static func colorCode(profile: Data) -> Int64 {
        switch CGColorSpace(iccData: profile as CFData)?.name {
        case CGColorSpace.itur_709?: return 0x010101
        case let name? where name as String == "kCGColorSpaceCoreMedia709": return 0x010101
        case CGColorSpace.itur_2020?: return 0x090109
        case CGColorSpace.itur_2100_HLG?: return 0x091209
        case CGColorSpace.itur_2100_PQ?: return 0x091009
        case CGColorSpace.sRGB?: return 0x010D01
        default: return 0
        }
    }
}

/// How a clip is set in the timeline. That goes along to every piece of it.
struct EditSetting: Equatable {
    /// A clip at this volume, or below it, is not to be heard. It is as low as Final Cut's slider goes.
    static let silence = -96.0

    /// The roles of its sound and its picture, with a subrole if there is one: "dialogue.Boom".
    var role: String?
    var videoRole: String?
    var volume = 0.0
    var loudness: Double?
    var uniformity = 50.0
    var isolation: Double?
    /// Moved or scaled in the picture.
    var placement: MixPlacement?
    /// Its file has a picture, and in the timeline there is only the sound of it.
    var isUnseen = false
    /// The channels each part of its sound plays, when they were laid out by hand: a voice recorded on one of two channels.
    var channels: [[Int]]?
}

/// What is selected in the timeline, as recordings to be cut.
struct EditShoot {
    /// One recording: a file, or as much of it as the selection holds. A file that was cut up before, for example by a
    /// silence remover, is one recording again.
    struct Recording {
        var name: String
        var asset: EditAsset
        var media: MediaReference
        /// What of the file is there, in seconds from its start, in order and without overlaps.
        var parts: [EditStretch]
        /// How its clips are set in the timeline: each from this second of the file on, up to the next. It can change in the middle
        /// of a part, where two clips go on in each other: a sentence that was cut through is still one sentence.
        var settings: [(from: Double, setting: EditSetting)]
        /// Without sound there is nothing to judge it by, so it stays whole.
        var isMute: Bool

        init(name: String, asset: EditAsset, media: MediaReference, parts: [EditStretch], role: String? = nil, volume: Double = 0, loudness: (amount: Double, uniformity: Double)? = nil, isolation: Double? = nil, isMute: Bool = false) {
            (self.name, self.asset, self.media, self.parts, self.isMute) = (name, asset, media, parts, isMute)
            settings = [(0, EditSetting(role: role, volume: volume, loudness: loudness?.amount, uniformity: loudness?.uniformity ?? 50, isolation: isolation))]
        }

        var seconds: Double { parts.reduce(0) { $0 + $1.length } }
        // What is said of the recording as a whole is said of its beginning. Its role is the main one, because the balance goes by that.
        var role: String? { settings.first?.setting.role.map { String($0.prefix { $0 != "." }) } }
        var volume: Double { settings.first?.setting.volume ?? 0 }
        var loudness: Double? { settings.first?.setting.loudness }
        var isolation: Double? { settings.first?.setting.isolation }
    }

    var frame: RationalTime
    var format: String?
    var width: Int
    var height: Int
    var color: Int64?
    var recordings = [Recording]()
    /// The length of the selection, in seconds.
    var seconds = 0.0
    /// What is not taken into the cut, in words, with how many of each.
    var left = [(what: String, count: Int)]()

    var fps: Double { 1 / frame.seconds }

    init(clipboard: Data) throws {
        let timeline = try MixTimeline(clipboard: clipboard)
        guard let outer = try BinaryPlist.read(clipboard).dict, let inner = outer["ffpasteboardobject"]?.data else {
            throw CaptionError("Final Cut did not put the selection on the clipboard.")
        }
        let archive = try KeyedArchive(data: inner)
        guard let root = archive.top["root"]?.uid, let container = archive.members(archive.entries(root)["objects"]).first else {
            throw CaptionError("Could not read the selection. Select the clips in the timeline and try again.")
        }
        let props = archive.entries(archive.reference(container, "videoProps"))
        frame = timeline.frame
        format = props["FFVideoFormat.name"].flatMap { archive.objects[$0].string }.flatMap { $0 == "$null" ? nil : $0 }
        (width, height) = Self.size(props["PB"].flatMap { archive.objects[$0].string })
        color = props["CSE"].flatMap { archive.objects[$0].int }
        guard width > 0, height > 0 else { throw CaptionError("Could not read this project's frame size.") }

        var assets = [String: EditAsset]()
        for index in archive.members(archive.top["media"]?.uid) { if let asset = Self.asset(index, in: archive) { assets[asset.identifier] = asset } }
        take(timeline, assets: assets)
    }

    init(frame: RationalTime, width: Int, height: Int) { (self.frame, self.width, self.height) = (frame, width, height) }

    // MARK: Sorting

    /// Sorts the clips into recordings, and what cannot be cut or does not come along into `left`.
    mutating func take(_ timeline: MixTimeline, assets: [String: EditAsset]) {
        var missed = [String: Int]()
        func miss(_ what: String, _ number: Int = 1) { if number > 0 { missed[what, default: 0] += number } }
        let hung = timeline.clips.filter { $0.row != .main }
        var rejoined = Set<String>()
        for clip in timeline.clips where clip.row == .main {
            let length = Double(clip.frames) * timeline.frameSeconds
            seconds += length
            guard clip.enabled else { miss("clip that is switched off"); continue }
            guard !clip.nested else { miss("compound, multicam or synchronized clip"); continue }
            guard let (media, begins) = clip.media.map({ ($0, clip.sourceStart) }) ?? clip.picture.map({ ($0.media, $0.start) }) else { miss("title or generator"); continue }
            guard !clip.retimed, clip.picture?.retimed != true else { miss("clip with a speed change"); continue }
            guard let asset = media.identifier.flatMap({ assets[$0] }) else { miss("clip that could not be read"); continue }
            guard !asset.isStill else { miss("still image"); continue }
            // Footage of nearly the project's rate runs a little faster or slower there. Of such a clip Final Cut's project files give the
            // beginning in the footage's time and the length in the project's. Should a copy give both in the footage's, a little more
            // is taken than the clip shows, and nothing of it is lost.
            let pace = Self.pace(of: asset.picture, in: timeline.frame)
            var part = EditStretch(start: max(0, begins), end: min(begins + length * max(1, pace), asset.length.seconds))
            guard part.length > 0 else { miss("clip that could not be read"); continue }

            // The sound: the clip's own, or the one that was detached from it.
            var sound = clip.hasAudio ? clip : nil
            if sound == nil {
                let found = Self.detached(from: clip, begins: begins, file: media.identifier, among: hung, timeline.frameSeconds)
                rejoined.formUnion(found.map(\.id))
                sound = found.first
            }
            let setting = Self.setting(clip, sound: sound, asset), isMute = !asset.hasAudio || setting.volume <= EditSetting.silence
            if clip.dressed || (sound?.id != clip.id && sound?.dressed == true) { miss("effects on a clip") }
            if sound?.keyframed == true { miss("volume keyframes on a clip") }
            if clip.audition { miss("other takes of an audition") }

            // The next clip of the same file goes on in the same recording. A moment that both show is taken once, and is set like the
            // later one. More than half a second is a repeat that somebody wanted.
            if var last = recordings.last, last.asset.identifier == asset.identifier, last.isMute == isMute, let before = last.parts.last,
               part.start > before.start, before.end - part.start <= 0.5 + before.length * abs(pace - 1) {
                let from = max(part.start, last.settings.last?.from ?? 0)
                part.start = max(part.start, min(before.end, part.end))
                guard part.length > 0 else { continue }
                if part.start - before.end < timeline.frameSeconds / 2 { last.parts[last.parts.count - 1].end = part.end } else { last.parts.append(part) }
                if setting != last.settings.last?.setting { last.settings.append((from, setting)) }
                recordings[recordings.count - 1] = last
                continue
            }
            // An editor who has named a clip looks for that name. One that an earlier edit had taken out was named by it.
            var recording = Recording(name: clip.name.isEmpty || clip.name.hasPrefix("CUT · ") ? asset.name : clip.name, asset: asset, media: media, parts: [part], isMute: isMute)
            recording.settings = [(part.start, setting)]
            recordings.append(recording)
        }
        miss("connected clip", hung.filter { !rejoined.contains($0.id) }.count)
        miss("title", timeline.titles.count)
        miss("transition", timeline.transitions)
        left = missed.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// What a clip's inspector says that every piece of it has to have as well.
    private static func setting(_ clip: MixClip, sound: MixClip?, _ asset: EditAsset) -> EditSetting {
        var setting = EditSetting(videoRole: clip.roles.picture, placement: clip.placement, isUnseen: clip.audioOnly && asset.hasVideo)
        guard let sound, asset.hasAudio else {
            // The file has sound, and in the timeline there is none: it was taken off, and must not come back.
            setting.volume = asset.hasAudio ? EditSetting.silence : 0
            return setting
        }
        setting.role = sound.roles.sound ?? sound.role
        // Final Cut keeps a volume that is all the way down as -96 or a little above it.
        if !sound.keyframed { setting.volume = sound.volume < EditSetting.silence + 1 ? EditSetting.silence : sound.volume }
        if sound.loudness, let amount = sound.loudnessAmount { (setting.loudness, setting.uniformity) = (amount, sound.loudnessUniformity ?? 50) }
        if sound.voiceIsolation { setting.isolation = sound.isolationAmount }
        // All channels in one part is how every clip begins.
        if let channels = sound.channels, channels != [Array(1...max(1, asset.channels))] { setting.channels = channels }
        return setting
    }

    /// The sound of a clip that is there as clips of its own, as Detach Audio leaves it: cut from the same file, and in step with
    /// the picture. Nothing when a tenth or more of it was taken away or moved. Then the clip is as silent as in the timeline.
    private static func detached(from clip: MixClip, begins: Double, file: String?, among hung: [MixClip], _ frame: Double) -> [MixClip] {
        let found = hung.filter { sound in
            sound.audioOnly && sound.enabled && !sound.retimed && sound.media?.identifier == file && sound.start < clip.start + clip.frames && sound.start + sound.frames > clip.start &&
                abs((sound.sourceStart - Double(sound.start) * frame) - (begins - Double(clip.start) * frame)) < frame * 1.5
        }
        let there = found.reduce(0) { $0 + min($1.start + $1.frames, clip.start + clip.frames) - max($1.start, clip.start) }
        return Double(there) > Double(clip.frames) * 0.9 ? found : []
    }

    /// The rates Final Cut fits to that of a project, frame by frame, in hundredths. Measured (13.0.1) with projects and footage of
    /// every rate it knows.
    private static let fitted = [2398: [2400, 2500, 5000, 12000], 2400: [2398, 2500, 4795, 5000, 11988], 2500: [2398, 2400], 2997: [3000, 6000, 12000], 3000: [2997, 5994, 11988], 5000: [2398, 2400], 5994: [3000, 6000, 12000], 6000: [2997, 5994, 11988]]

    /// How many seconds of a file are shown in one second of a project: 1, unless its frames were fitted to the project's. Of 24 in
    /// a project of 25 it is 25/24.
    static func pace(of picture: RationalTime?, in frame: RationalTime) -> Double {
        func name(_ frame: RationalTime) -> Int { Int((100 / frame.seconds).rounded()) }
        guard let picture, picture.value > 0, let rates = fitted[name(frame)], rates.contains(name(picture)) else { return 1 }
        let pictures = frame.seconds / picture.seconds
        return (pictures > 1 ? pictures.rounded() : 1 / (1 / pictures).rounded()) / pictures
    }

    /// "1 title", "3 clips that are switched off", "effects on 2 clips".
    static func count(_ number: Int, _ what: String) -> String {
        for (one, some) in [(" on a ", " on "), (" of an ", " of ")] {
            guard let place = what.range(of: one) else { continue }
            return "\(what[..<place.lowerBound])\(some)\(count(number, String(what[place.upperBound...])))"
        }
        guard number != 1 else { return "1 \(what)" }
        for (one, many) in [("clip that is ", "clips that are "), ("clip that ", "clips that "), ("clip with ", "clips with "), ("title or generator", "titles or generators")] where what.hasPrefix(one) { return "\(number) \(many)\(what.dropFirst(one.count))" }
        return "\(number) \(what)s"
    }

    // MARK: Frames

    /// The frame of the project that a file begins on, or the one nearest to that. Frames of a recording are counted from it.
    ///
    /// Clips begin on frames of the project, counted from timecode zero, and a file begins where it likes: one of a phone's at
    /// 8:20:00.83. So the first of these frames can lie up to half a frame before the file, or after its beginning.
    func origin(of asset: EditAsset) -> Int { Int((asset.start.seconds / frame.seconds).rounded()) }

    /// The frames of the project that lie in a file from end to end. A clip that reaches beyond them shows nothing there, and one
    /// that begins a hair before its file is moved by Final Cut. So this is worked out in whole numbers.
    func frames(of asset: EditAsset) -> Range<Int> {
        let start = asset.start, length = asset.length, origin = origin(of: asset)
        func count(_ value: Int128, _ scale: Int128) -> (whole: Int, isEven: Bool) {
            let (whole, rest) = (value * Int128(frame.timescale)).quotientAndRemainder(dividingBy: scale * Int128(frame.value))
            return (Int(rest < 0 ? whole - 1 : whole), rest == 0)
        }
        let first = count(Int128(start.value), Int128(start.timescale))
        let end = count(Int128(start.value) * Int128(length.timescale) + Int128(length.value) * Int128(start.timescale), Int128(start.timescale) * Int128(length.timescale))
        let low = first.whole + (first.isEven ? 0 : 1) - origin
        return low..<max(low, end.whole - origin)
    }

    /// Where a moment of a recording's file lies on the project's frames, counted from `origin`: 12.25 is a quarter into frame 12.
    func place(of second: Double, in recording: Int) -> Double {
        let asset = recordings[recording].asset
        return (asset.start.seconds + second) / frame.seconds - Double(origin(of: asset))
    }

    /// The frames each part of a recording covers.
    func parts(of recording: Int) -> [Range<Int>] {
        let whole = frames(of: recordings[recording].asset)
        return recordings[recording].parts.map { part in
            let first = max(whole.lowerBound, Int(place(of: part.start, in: recording).rounded()))
            return first..<max(first, min(whole.upperBound, Int(place(of: part.end, in: recording).rounded())))
        }
    }

    /// How a piece of a recording is set, from which of its frames on. More than one setting when clips meet in it that were set
    /// differently.
    func settings(of piece: EditPiece) -> [(first: Int, setting: EditSetting)] {
        let all = recordings[piece.recording].settings
        func first(_ index: Int) -> Int { Int(place(of: all[index].from, in: piece.recording).rounded()) }
        // The last one that begins before the piece, looked for by halves: a silence remover leaves thousands of clips.
        var low = 0, high = all.count
        while high - low > 1 { let middle = (low + high) / 2; if first(middle) <= piece.first { low = middle } else { high = middle } }
        var out = [(first: piece.first, setting: all.isEmpty ? EditSetting() : all[low].setting)]
        for index in all.indices.dropFirst(low + 1) {
            let first = first(index)
            guard first < piece.end else { break }
            // Of two on one frame the later one holds.
            if first == out[out.count - 1].first { out.removeLast() }
            out.append((first, all[index].setting))
        }
        return out
    }

    // MARK: Reading

    /// The width and height in an archived rectangle: `{{0, 0}, {3840, 2160}}`.
    static func size(_ bounds: String?) -> (Int, Int) {
        let numbers = (bounds ?? "").split(whereSeparator: { !$0.isNumber && $0 != "." && $0 != "-" }).compactMap { Double($0) }
        return numbers.count == 4 ? (Int(numbers[2].rounded()), Int(numbers[3].rounded())) : (0, 0)
    }

    /// What an archive says about a media file.
    static func asset(_ index: Int, in archive: KeyedArchive) -> EditAsset? {
        guard let identifier = archive.string(index, "mediaIdentifier"), !archive.className(index).hasPrefix("FFAnchored") else { return nil }
        let fields = archive.fields(index)
        let range = parseTimeRange(archive.string(index, "mediaRange"))
        var asset = EditAsset(identifier: identifier, name: archive.string(index, "displayName") ?? "Clip", start: range?.start ?? RationalTime(0, 1), length: range?.duration ?? RationalTime(0, 1))
        asset.hasVideo = fields["hasVideo"]?.bool ?? false
        asset.hasAudio = fields["hasAudio"]?.bool ?? false
        asset.format = archive.string(index, "videoFormatName").flatMap { $0 == "$null" ? nil : $0 }
        asset.auxiliary = fields["auxVideoFlags"]?.int
        asset.audioSources = Int(fields["audioSourceCount"]?.int ?? 1)
        asset.channels = Int(fields["audioChannelCount"]?.int ?? 2)
        if let rate = fields["audioSampleRate"]?.number, rate > 0 { asset.rate = Int(rate) }
        if let drops = archive.field(index, "timecodeDisplayDropFrame") { asset.dropsFrames = drops.bool ?? (drops.int != 0) }
        // The picture: from its sources, or from the properties of a file that is in no standard format.
        let sources = archive.entries(archive.reference(index, "videoSourceDict"))
        asset.isStill = sources["still"] != nil
        asset.videoSources = max(1, sources.count)
        if let picture = sources["v1"] ?? sources["still"] {
            (asset.width, asset.height) = size(archive.string(picture, "pixelSpaceFrameBounds"))
            asset.frame = archive.string(picture, "frameDuration").flatMap { RationalTime($0) }.flatMap { $0.value > 0 ? $0 : nil }
            if let profile = archive.field(picture, "colorSpaceData")?.data { asset.color = EditAsset.colorCode(profile: profile) }
        }
        let props = archive.entries(archive.reference(index, "videoProps"))
        if !props.isEmpty {
            let own = size(props["PB"].flatMap { archive.objects[$0].string })
            if own.0 > 0 { (asset.width, asset.height) = own }
            if let color = props["CSE"].flatMap({ archive.objects[$0].int }) { asset.color = color }
            let rate = archive.entries(props["FRD"])
            if let value = rate["value"].flatMap({ archive.objects[$0].int }), let scale = rate["timescale"].flatMap({ archive.objects[$0].int }), value > 0, scale > 0 { asset.frame = RationalTime(value, scale) }
            if props["FRU"].flatMap({ archive.objects[$0].bool }) == true { asset.isStill = true }
        }
        return asset
    }

    /// The width, height and frame duration a format's name stands for: `FFVideoFormat1080p2997`, `FFVideoFormat3840x2160p60`.
    /// The number of an interlaced one counts fields: `FFVideoFormat1080i5994` has 29.97 frames.
    static func parse(format name: String) -> (width: Int, height: Int, frame: RationalTime)? {
        guard name.hasPrefix("FFVideoFormat") else { return nil }
        let rest = name.dropFirst(13)
        guard let mark = rest.lastIndex(where: { $0 == "p" || $0 == "i" }), let rate = Int64(rest[rest.index(after: mark)...]), (1..<100_000).contains(rate) else { return nil }
        // Four numbers and more are hundredths, of a rate that is a thousandth slower than a whole one: 2997 is 30/1.001.
        var frame = rate < 1000 ? RationalTime(100, rate * 100) : RationalTime(1001, (rate + 99) / 100 * 1000)
        if rest[mark] == "i" { frame.value *= 2 }
        let size = rest[..<mark].split(separator: "x").compactMap { Int($0) }
        switch size {
        case [1080]: return (1920, 1080, frame)
        case [720]: return (1280, 720, frame)
        default: return size.count == 2 ? (size[0], size[1], frame) : nil
        }
    }

    /// The name Final Cut gives a format, for the frame sizes it has names for.
    static func name(width: Int, height: Int, frame: RationalTime) -> String? {
        for rate in ["2398", "24", "25", "2997", "30", "50", "5994", "60"] {
            for size in ["1080", "720", "\(width)x\(height)"] {
                guard let found = parse(format: "FFVideoFormat\(size)p\(rate)"), found.width == width, found.height == height,
                      abs(found.frame.seconds - frame.seconds) < 1e-6 else { continue }
                // Other sizes are not all known to it, and a name it does not know is an error. These are.
                guard size.count < 5 || ["3840x2160", "4096x2160", "2048x1080", "7680x4320", "5120x2880"].contains(size) else { return nil }
                return "FFVideoFormat\(size)p\(rate)"
            }
        }
        return nil
    }
}
