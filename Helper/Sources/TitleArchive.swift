import Foundation

/// One caption title, placed relative to the first frame of the captioned clip.
struct CaptionTitle: Equatable {
    var text: String
    var startFrame: Int
    var frames: Int
}

/// Builds clipboard data for connected SF Outline titles.
///
/// `ConnectedTitle.plist` is the archive Final Cut itself writes when one SF Outline
/// title is copied. The builder repeats that title once per caption and fills in the
/// words, timing, frame format and roles of the timeline being pasted into.
enum TitleArchive {
    static let effectID = "~/Titles.localized/Outline Captions/SF Outline/SF Outline.moti"
    static let textToken = "@@CAPTION@@"
    static let lengthToken = "@@LENGTH@@"
    /// Titles keep their own clock, which starts at one hour like every Final Cut generator.
    static let titleStart: Int64 = 3600

    static func clipboard(template: Data, titles: [CaptionTitle], clipFrames: Int, format: TimelineFormat, templateFile: URL) throws -> Data {
        guard !titles.isEmpty else { throw CaptionError("There are no captions to add.") }
        var archive = try KeyedArchive(data: template)
        guard let root = archive.top["root"]?.uid,
              let container = archive.members(archive.entries(root)["objects"]).first,
              let gap = archive.members(archive.reference(container, "containedItems")).first,
              let anchored = archive.reference(gap, "anchoredItems"),
              let prototype = archive.members(anchored).first,
              let info = archive.entries(archive.entries(root)["userInfo"])["copiedItemsPasteboardInfo"],
              let sources = archive.entries(info)["nonAudioComponentSources"] else {
            throw CaptionError("The caption template inside SF Outline Quotes is damaged. Reinstall it.")
        }
        let scale = format.frameDuration.timescale
        let perFrame = format.frameDuration.value
        func time(_ frames: Int) -> String { "(\(Int64(frames) * perFrame)/\(scale))" }
        let origin = "(\(titleStart * scale)/\(scale))"

        var copies = [Int]()
        for title in titles {
            let copy = archive.clone(prototype)
            archive.setString(copy, "displayName", "\(title.text) - SF Outline")
            archive.setString(copy, "clippedRange", "{\(origin),\(time(title.frames))}")
            let anchor = "(\(titleStart * scale + Int64(title.startFrame) * perFrame)/\(scale))"
            // Final Cut writes the pair as the title's own time first, then the time on the gap that carries it.
            archive.setString(copy, "anchorPair", "{(\(titleStart)/1),\(anchor)}")
            if let role = format.titleRole { archive.setString(copy, "roleUID", role) }

            guard let stack = archive.reference(copy, "effectStack"),
                  let effect = archive.reference(stack, "customEffect"),
                  let value = archive.members(archive.reference(effect, "effectValues")).first,
                  let scene = archive.field(value, "data")?.data,
                  let xml = String(data: scene, encoding: .utf8),
                  xml.contains(textToken), xml.contains(lengthToken) else {
                throw CaptionError("The caption template inside SF Outline Quotes is damaged. Reinstall it.")
            }
            let filled = xml
                .replacingOccurrences(of: textToken, with: xmlEscaped(title.text))
                .replacingOccurrences(of: lengthToken, with: String(title.text.utf16.count))
            archive.set(value, "data", archive.add(.data(Data(filled.utf8))))
            if let size = format.frameSize {
                archive.set(effect, "cachedVideoWidth", .real(size.width))
                archive.set(effect, "cachedVideoHeight", .real(size.height))
            }
            if let url = archive.reference(effect, "tempFileURL") {
                archive.setString(url, "NS.relative", templateFile.absoluteString)
            }
            copies.append(copy)
        }
        archive.setMembers(anchored, copies)
        archive.setMembers(sources, copies)

        // The gap is as long as the captioned clip, so every title lands inside it.
        archive.setString(gap, "clippedRange", "{\(origin),\(time(clipFrames))}")
        archive.setString(container, "clippedRange", "{(0/1),\(time(clipFrames))}")
        for index in [container, gap] { archive.setString(index, "persistentID", UUID().uuidString) }
        if let layout = archive.reference(container, "audioComponentsLayoutMap") {
            archive.setString(layout, "persistentID", UUID().uuidString)
        }
        var random = [UInt8](repeating: 0, count: 16)
        for index in random.indices { random[index] = UInt8.random(in: 0...255) }
        archive.setString(container, "angleID", Data(random).base64EncodedString().replacingOccurrences(of: "=", with: ""))
        if let created = archive.reference(container, "contentCreated") {
            archive.set(created, "NS.time", .real(Date().timeIntervalSinceReferenceDate))
        }

        // Describe the destination timeline so Final Cut does not conform the titles.
        let props = archive.entries(archive.reference(container, "videoProps"))
        if let bounds = props["PB"] { archive.objects[bounds] = .string(format.frameBounds) }
        if let space = props["CSE"], let value = format.colorSpace { archive.objects[space] = .int(value) }
        if let rate = archive.reference(container, "videoProps").flatMap({ archive.entries($0)["FRD"] }),
           var item = archive.objects[rate].dict, let keys = item["NS.keys"]?.list {
            // Rewrite the archived CMTime of one frame with fresh number objects.
            var values = [Plist]()
            for key in keys {
                switch archive.value(key)?.string {
                case "flags": values.append(archive.add(.int(1)))
                case "value": values.append(archive.add(.int(perFrame)))
                case "timescale": values.append(archive.add(.int(scale)))
                default: values.append(archive.add(.int(0)))
                }
            }
            item["NS.objects"] = .array(values)
            archive.objects[rate] = .dict(item)
        }
        if let roles = archive.top["sourceRoleSetData"]?.uid, let data = format.roleSet {
            archive.set(roles, "NS.data", .data(data))
        }

        return BinaryPlist.write(.dict([
            "ffpasteboardobject": .data(archive.data()),
            // One carrying gap is one anchored object, however many titles ride on it.
            "ffpasteboardcopiedtypes": .dict(["pb_anchoredObject": .dict(["count": .int(1)])]),
            "kffmodelobjectIDs": .array([]),
        ]))
    }

    static func xmlEscaped(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.append(character)
            }
        }
        return result
    }
}
