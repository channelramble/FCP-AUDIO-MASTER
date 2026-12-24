import Foundation

/// Builds what Final Cut puts on the clipboard for a timeline or a clip, with only the fields the helper reads.
/// Shared by the caption checks and the balance checks. The shapes follow real copies (Final Cut Pro 13.0).
struct ClipFixture {
    private var objects: [Plist] = [.string("$null")]
    private var kinds = [String: Plist]()
    private var assets = [Plist]()
    let frame: RationalTime, bounds: String

    /// A timeline with the given frame duration, 1/25 s unless told otherwise, and the given frame.
    init(frame: RationalTime = RationalTime(1, 25), bounds: String = "{{0, 0}, {1920, 1080}}") { (self.frame, self.bounds) = (frame, bounds) }

    mutating func add(_ value: Plist) -> Plist {
        objects.append(value)
        return .uid(objects.count - 1)
    }
    mutating func list(_ items: [Plist]) -> Plist { add(.dict(["NS.objects": .array(items)])) }
    mutating func table(_ entries: [(String, Plist)]) -> Plist {
        add(.dict(["NS.keys": .array(entries.map { .string($0.0) }), "NS.objects": .array(entries.map(\.1))]))
    }
    private mutating func kind(_ name: String) -> Plist {
        if let known = kinds[name] { return known }
        let made = add(.dict(["$classname": .string(name), "$classes": .array([.string(name), .string("NSObject")])]))
        kinds[name] = made
        return made
    }
    mutating func object(_ name: String, _ fields: [String: Plist]) -> Plist {
        let descriptor = kind(name)
        return add(.dict(fields.merging(["$class": descriptor]) { first, _ in first }))
    }

    /// A time range on a clip's clock, in seconds.
    static func range(_ start: Double, _ duration: Double) -> Plist {
        .string("{(\(Int64((start * 6000).rounded()))/6000),(\(Int64((duration * 6000).rounded()))/6000)}")
    }

    /// Puts a media file in the event and returns what a component needs to refer to it. `origin` is its first timecode. With `known`
    /// it comes with Final Cut's bookmark for the file, which has to be there then. Final Cut's name for it is given by its number, unless
    /// it is told.
    mutating func media(_ path: String, origin: Double = 0, seconds: Double = 600, size: Int64 = 1000, hasAudio: Bool = true, known: Bool = false, called name: String? = nil) -> Plist {
        let identifier = name ?? "media-\(assets.count + 1)"
        var fields: [String: Plist] = ["projectRelativePath": .string(path), "fileSize": .int(size)]
        if known, let bookmark = try? URL(fileURLWithPath: path).bookmarkData() { fields["metadata"] = table([("bookmark", add(.data(bookmark)))]) }
        let file = object("FFAssetRep", fields)
        assets.append(object("FFAsset", ["mediaIdentifier": .string(identifier), "mediaRange": Self.range(origin, seconds), "hasAudio": .bool(hasAudio), "originalMediaRep": file]))
        return object("FFMediaRef", ["mediaIdentifier": .string(identifier), "library": .string("library-1")])
    }

    /// The Loudness enhancement as Final Cut stores it: a compressor, its threshold at 100 minus the Amount.
    mutating func loudness(amount: Double, ratio: Double = 85) -> Plist {
        let xml = "<parameter name=\"Compressor\" id=\"1\"><flags>0</flags><parameter name=\"Threshold [dB]\" id=\"2\"><curve type=\"1\" default=\"0\" value=\"\(100 - amount)\"/></parameter>"
            + "<parameter name=\"Ratio\" id=\"3\"><curve type=\"1\" default=\"0\" value=\"\(ratio)\"/></parameter></parameter>"
        let data = add(.data(Data(xml.utf8)))
        let effect = object("FFEffect", ["displayName": .string("Compressor"), "channelData": data])
        return object("FFEffectStack", ["intrinsicEffects": list([effect])])
    }

    /// The box "60 converted to 59.94" in a clip's inspector, as Final Cut 13.0.1 stores it.
    mutating func converted(_ name: String, ticked: Bool = true) -> Plist {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ozml version=\"5.15\">\n<parameter name=\"Rate Conform\" id=\"4219725813\" factoryID=\"3\">\n\t<flags>4112</flags>\n"
            + "\t<parameter name=\"\(name)\" id=\"1001\" factoryID=\"1\">\n\t\t<flags>32784</flags>\n\t\t<curve type=\"0\" default=\"0\" value=\"\(ticked ? 1 : 0)\" round=\"0\"/>\n\t</parameter>\n"
            + "\t<parameter name=\"Frame Sampling\" id=\"1002\" factoryID=\"2\">\n\t\t<curve type=\"0\" default=\"0\" value=\"1\">\n\t\t</curve>\n\t</parameter>\n</parameter>\n</ozml>\n"
        let data = add(.data(Data(xml.utf8)))
        let effect = object("FFRateConformVideoEffect", ["displayName": .string("Rate Conform"), "effectID": .string("FFRateConformVideo"), "channelData": data])
        return object("FFEffectStack", ["intrinsicEffects": list([effect])])
    }

    /// An ordinary clip: a picture with its sound, or a sound file (`video` false). It plays `from` seconds into its media.
    mutating func clip(_ name: String, media: Plist, from: Double, seconds: Double, origin: Double = 0, video: Bool = true, hung: [Plist] = [], extra: [String: Plist] = [:]) -> Plist {
        let component = object("FFAnchoredMediaComponent", ["displayName": .string(name + " - v1"), "hasVideo": .bool(video), "hasAudio": .bool(true), "media": media, "clippedRange": Self.range(origin, 600)])
        var fields: [String: Plist] = ["displayName": .string(name), "persistentID": .string("id-" + name), "clippedRange": Self.range(from, seconds), "unclippedStart": .string("0/1"), "containedItems": list([component])]
        if !hung.isEmpty { fields["anchoredItems"] = list(hung) }
        return object("FFAnchoredCollection", fields.merging(extra) { _, new in new })
    }

    /// A clip of sound alone, as Final Cut keeps a recorded voice-over or audio detached from its video: a clip holding a
    /// gap, with the sound hung on the gap.
    mutating func voiceOver(_ name: String, media: Plist, from: Double, seconds: Double, at anchor: (own: Double, parent: Double)? = nil, extra: [String: Plist] = [:]) -> Plist {
        let piece = object("FFAnchoredMediaComponent", ["displayName": .string(name + " - a1"), "persistentID": .string("piece-" + name), "hasVideo": .bool(false), "hasAudio": .bool(true), "media": media,
                                                        "clippedRange": Self.range(0, 600), "anchorPair": .string("{(0/1),(3600/1)}")])
        let descriptor = add(.dict(["$classname": .string("FFAnchoredGapGeneratorComponent"), "$classes": .array([.string("FFAnchoredGapGeneratorComponent"), .string("FFAnchoredGeneratorComponent"), .string("NSObject")])]))
        let gap = add(.dict(["$class": descriptor, "clippedRange": Self.range(3600, 600), "anchoredItems": list([piece])]))
        var fields: [String: Plist] = ["displayName": .string(name), "persistentID": .string("id-" + name), "clippedRange": Self.range(from, seconds), "unclippedStart": .string("0/1"),
                                       "containedItems": list([gap]), "audioComponentsLayoutMap": table([]), "anchoredLane": .int(-1), "videoProps": format()]
        if let anchor { fields["anchorPair"] = .string("{(\(Int64(anchor.own * 6000))/6000),(\(Int64(anchor.parent * 6000))/6000)}") }
        return object("FFAnchoredCollection", fields.merging(extra) { _, new in new })
    }

    /// The kinds of clips that hold other clips, as Final Cut 13.0.1 keeps them. Looked at on 2026-12-23, in a project made for it.
    enum Holding: CaseIterable { case compound, multicam, synchronized }

    /// A clip that holds others. What is inside a compound or a multicam clip lies in a timeline of its own, beside the media files;
    /// a synchronized clip holds its clips itself.
    mutating func holding(_ kind: Holding, _ name: String, _ inside: [Plist], seconds: Double, at anchor: (own: Double, parent: Double)? = nil, hung: [Plist] = []) -> Plist {
        var fields: [String: Plist] = ["displayName": .string(name), "persistentID": .string("id-" + name), "clippedRange": Self.range(0, seconds), "audioComponentsLayoutMap": table([])]
        if !hung.isEmpty { fields["anchoredItems"] = list(hung) }
        if let anchor { (fields["anchorPair"], fields["anchoredLane"]) = (.string("{(\(Int64(anchor.own * 6000))/6000),(\(Int64(anchor.parent * 6000))/6000)}"), .int(1)) }
        if kind == .synchronized {
            fields.merge(["isCompoundClip": .bool(true), "isSyncronized": .bool(true), "unclippedStart": .string("0/1"), "containedItems": list(inside)]) { $1 }
            return object("FFAnchoredCollection", fields)
        }
        var held: [String: Plist] = ["displayName": .string(name), "isCompoundClip": .bool(true), "clippedRange": Self.range(0, 600), "containedItems": list(inside)]
        if kind == .multicam { held["isMultiAngle"] = .bool(true) }
        let own = object("FFAnchoredCollection", held), identifier = "sequence-" + name
        assets.append(object("FFAnchoredSequence", ["displayName": .string(name), "mediaIdentifier": .string(identifier), "primaryObject": own]))
        fields["media"] = object("FFClipRef", ["mediaIdentifier": .string(identifier), "displayName": .string(name), "library": .string("library-1")])
        return object(kind == .compound ? "FFAnchoredClip" : "FFAnchoredAngle", fields)
    }

    /// An audition, showing the first of its clips. In the main storyline it has neither a name nor a range of its own.
    mutating func audition(_ takes: [Plist]) -> Plist {
        object("FFAnchoredStack", ["displayName": .string(""), "persistentID": .string("audition"), "activeVariant": takes[0], "stackItems": list(takes)])
    }

    /// A connected storyline, which has no range of its own.
    mutating func storyline(_ items: [Plist], at anchor: (own: Double, parent: Double)) -> Plist {
        object("FFAnchoredCollection", ["displayName": .string("Storyline"), "isSpine": .bool(true), "unclippedStart": .string("0/1"), "anchoredLane": .int(2), "containedItems": list(items),
                                        "anchorPair": .string("{(\(Int64(anchor.own * 6000))/6000),(\(Int64(anchor.parent * 6000))/6000)}")])
    }

    private mutating func format() -> Plist {
        let value = add(.int(frame.value)), scale = add(.int(frame.timescale))
        let rate = table([("value", value), ("timescale", scale)])
        let bounds = add(.string(self.bounds))
        return table([("FRD", rate), ("PB", bounds)])
    }

    /// The clipboard for clips of the main storyline, inside the container that stands for the timeline.
    mutating func timeline(_ items: [Plist], seconds: Double) -> Data {
        let container = object("FFAnchoredCollection", ["displayName": .string("__timelineContainerClip"), "videoProps": format(), "clippedRange": Self.range(0, seconds), "containedItems": list(items)])
        return clipboard([container])
    }

    /// The clipboard for a connected sound clip, which Final Cut copies bare.
    mutating func bare(_ item: Plist) -> Data { clipboard([item]) }

    private mutating func clipboard(_ copied: [Plist]) -> Data {
        let root = table([("objects", list(copied))]), event = list(assets)
        let archive = Plist.dict(["$version": .int(100000), "$archiver": .string("NSKeyedArchiver"), "$top": .dict(["root": root, "media": event]), "$objects": .array(objects)])
        return BinaryPlist.write(.dict(["ffpasteboardobject": .data(BinaryPlist.write(archive))]))
    }
}
