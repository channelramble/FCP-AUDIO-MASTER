import Foundation

/// Writes the finished cut as a Final Cut project file, which Final Cut imports as a new project beside the original.
///
/// A new project and not a change to the open one, for three reasons. The original stays as it was, whatever happens. It can be
/// done while the editor works on something else, without the window or the clipboard. And hundreds of cuts arrive in
/// one step. The author's silence remover hands its work back in the same way.
struct EditProject {
    /// A mark in the timeline, at a frame of the recording's file.
    struct Mark: Equatable {
        var piece: Int
        var frame: Int
        var text: String
    }
    /// The sound settings of a piece.
    struct Sound: Equatable {
        var volume: Double?
        var loudness: Int?
        var uniformity = 100
        var isolation: Double?
    }

    /// A picture of the editor's own that lies over the teaser, such as "Coming up".
    struct Card: Equatable {
        var name: String
        var file: URL
        var width: Int
        var height: Int
        /// Where its middle is, in percent of the frame's height, as Final Cut counts it.
        var position = "0 0"
    }
    /// The tone over a word that is not to be heard.
    struct Tone: Equatable {
        var name: String
        var file: URL
        var seconds: Double
        var channels: Int
        var rate: Int
        /// Where in the file it sounds steadily.
        var start = 0.25
        /// The volume it is laid down with, in decibels.
        var volume = -11.0
    }

    var name: String
    var event: String
    var library: URL
    var shoot: EditShoot
    var pieces: [EditPiece]
    /// Where each recording's file is, as Final Cut has it: the file in the library, or what the link there points to. Given
    /// any other path, Final Cut would connect the clip in the library to that one.
    var files: [URL]
    var marks = [Mark]()
    var sounds = [Int: Sound]()
    var titles = [Int: String]()
    /// Frames of the dissolve between the teaser and the beginning. 0 for a plain cut.
    var dissolve = 0
    /// The editor's own card over the teaser. Nil for the title "COMING UP...".
    var card: Card?
    var tone: Tone?
    var captions = [EditCaption]()
    /// How captions look, and the title over the teaser with them.
    var look = CaptionStyle()
    /// Whether the title they are made with is on this Mac. Without it Final Cut would show an error in its place.
    var hasTitle = true

    // MARK: Time

    /// A number of project frames as Final Cut writes a time: "1210/60s", in lowest terms.
    func time(_ frames: Int) -> String { Self.time(Int64(frames) * shoot.frame.value, shoot.frame.timescale) }

    static func time(_ value: Int64, _ scale: Int64) -> String {
        if value == 0 { return "0s" }
        var a = abs(value), b = scale
        while b != 0 { (a, b) = (b, a % b) }
        let top = value / a, bottom = scale / a
        return bottom == 1 ? "\(top)s" : "\(top)/\(bottom)s"
    }

    /// An hour, as near as whole frames come to it: 3603.6 s at 29.97. The clock of a title or a still picture stands there when
    /// it begins, as in Final Cut's own files. 3600 s themselves lie between two frames at the rates of old television.
    private var hour: String { time(Int(shoot.fps.rounded()) * 3600) }

    /// The first timecode of a recording's file as a number of project frames. A clip has to begin on a frame of the project.
    func origin(_ recording: Int) -> Int { shoot.origin(of: shoot.recordings[recording].asset) }

    var frames: Int { pieces.reduce(0) { $0 + $1.frames } }

    /// How long the dissolve from the teaser into the beginning can be. It takes half its length from what the files hold
    /// beyond the cut on either side, and must not eat up a short clip. 0 when hardly anything is left.
    func longestDissolve(_ wanted: Int) -> Int {
        guard let place = pieces.lastIndex(where: \.isOpening), place + 1 < pieces.count, pieces[place + 1].isOn else { return 0 }
        let last = pieces[place], next = pieces[place + 1]
        let after = shoot.frames(of: shoot.recordings[last.recording].asset).upperBound - last.end, before = next.first - shoot.frames(of: shoot.recordings[next.recording].asset).lowerBound
        let half = min(wanted / 2, last.frames / 2, next.frames / 2, after, before)
        return Double(half) * 2 / shoot.fps < 0.2 ? 0 : half * 2
    }

    static func escaped(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\n", "\r", "\t": out += " "
            // Not allowed in XML at all, and with one of them nothing of the file could be read.
            case "\u{FFFE}", "\u{FFFF}": break
            default: if scalar.value >= 32 { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    /// A volume in hundredths. Added to nothing, so that a hair less than 0 is not written as "-0dB".
    private static func decibels(_ value: Double) -> String { String(format: "%gdB", (value * 100).rounded() / 100 + 0) }

    // MARK: Parting pieces

    /// A scrap of fewer frames than this is no clip of its own.
    private static let scrap = 4

    /// Cuts the words out of the sound of a piece: the piece is parted around each, and that part will be silent with the tone
    /// over it. `words` are stretches of the recording's file by piece.
    mutating func bleep(_ words: [Int: [EditStretch]]) {
        guard !words.isEmpty else { return }
        let tones = pieces.enumerated().map { tones(over: words[$0.offset] ?? [], in: $0.element) }
        part { index, piece in
            var out = [EditPiece](), at = piece.first
            for tone in tones[index] {
                var part = piece
                if tone.lowerBound > at { (part.first, part.end) = (at, tone.lowerBound); out.append(part) }
                (part.first, part.end, part.isBleeped) = (tone.lowerBound, tone.upperBound, true)
                out.append(part)
                at = tone.upperBound
            }
            if at < piece.end { var part = piece; part.first = at; out.append(part) }
            return out
        }
    }

    /// Puts several pieces in the place of one, each beginning where the one before it ends. Everything that hangs on it moves along.
    private mutating func part(_ parts: (Int, EditPiece) -> [EditPiece]) {
        var out = [EditPiece](), begins = [Int]()
        for (index, piece) in pieces.enumerated() {
            begins.append(out.count)
            let parts = parts(index, piece)
            // Each of its lines goes with the part it begins in. With all of them it would be counted again and again.
            let lines = piece.phrases.enumerated().map { place, id in
                let begin = piece.begins.indices.contains(place) ? piece.begins[place] : piece.first
                return (id: id, begin: begin, part: parts.lastIndex { $0.first <= begin } ?? 0)
            }
            out += parts.enumerated().map { place, part in
                let own = lines.filter { $0.part == place }
                var part = part
                (part.phrases, part.begins) = (own.map(\.id), piece.begins.isEmpty ? [] : own.map(\.begin))
                return part
            }
        }
        guard out != pieces else { return }
        begins.append(out.count)
        /// The part of a piece a frame is in now.
        func now(_ piece: Int, _ frame: Int) -> Int { (begins[piece]..<begins[piece + 1]).last { out[$0].first <= frame } ?? begins[piece] }
        marks = marks.map { Mark(piece: now($0.piece, $0.frame), frame: $0.frame, text: $0.text) }
        func spread<Value>(_ values: [Int: Value]) -> [Int: Value] {
            values.reduce(into: [:]) { all, item in for index in begins[item.key]..<begins[item.key + 1] { all[index] = item.value } }
        }
        (sounds, titles) = (spread(sounds), spread(titles))
        captions = captions.map { caption in
            var caption = caption
            caption.piece = now(caption.piece, caption.first)
            return caption
        }
        pieces = out
    }

    /// The frames of a piece that words are to be taken out of, one after another and never over each other.
    private func tones(over words: [EditStretch], in piece: EditPiece) -> [Range<Int>] {
        var out = [Range<Int>]()
        for word in words.sorted(by: { $0.start < $1.start }) {
            let start = shoot.place(of: word.start, in: piece.recording), stop = shoot.place(of: word.end, in: piece.recording)
            var first = max(piece.first, Int(start.rounded(.down))), end = min(piece.end, Int(stop.rounded(.up)))
            // A tone lies a little wider than its word. When only that little is in the piece, the word itself was cut off.
            let isOutside = start < Double(piece.first) || stop > Double(piece.end)
            guard end > first, !isOutside || end - first == piece.frames || Double(end - first) > 0.08 * shoot.fps else { continue }
            if piece.end - end < Self.scrap { end = piece.end }
            if let last = out.last, first - last.upperBound < Self.scrap { out[out.count - 1] = last.lowerBound..<max(last.upperBound, end); continue }
            if first - piece.first < Self.scrap { first = piece.first }
            out.append(first..<end)
        }
        return out
    }

    /// How a piece is set, from which of its frames on: as its clips were in the timeline, but for the volume and the Loudness
    /// when it was balanced, and the silence under a tone.
    private func settings(of number: Int) -> [(first: Int, setting: EditSetting)] {
        let all = shoot.settings(of: pieces[number])
        return all.map { first, setting in
            var setting = setting
            if let sound = sounds[number] {
                if let volume = sound.volume { setting.volume = volume }
                if let amount = sound.loudness { (setting.loudness, setting.uniformity) = (Double(amount), Double(sound.uniformity)) }
                if let amount = sound.isolation { setting.isolation = amount }
            }
            // The rest of its sound stays, for whoever wants a covered word back: with the volume up again it sounds like the words
            // around it. It is the same from end to end, so that no cut goes through a tone.
            if pieces[number].isBleeped {
                if sounds[number]?.loudness == nil { (setting.loudness, setting.uniformity) = (all[0].setting.loudness, all[0].setting.uniformity) }
                if sounds[number]?.isolation == nil { setting.isolation = all[0].setting.isolation }
                (setting.channels, setting.volume) = (all[0].setting.channels, EditSetting.silence)
            }
            return (first, setting)
        }
    }

    // MARK: Document

    func document() -> String {
        // Two clips that went on in each other can be set differently, and one piece can cover both. It is cut there again.
        var project = self
        project.part { number, piece in
            let settings = settings(of: number)
            var out = [piece], last = settings[0].setting
            for (frame, setting) in settings.dropFirst() where setting != last && frame - out[out.count - 1].first >= Self.scrap && piece.end - frame >= Self.scrap {
                out[out.count - 1].end = frame
                out.append(piece)
                (out[out.count - 1].first, last) = (frame, setting)
            }
            return out
        }
        return project.written()
    }

    private func written() -> String {
        var formats = [String]()
        /// The identifier of a format, written down the first time it is asked for.
        func format(name: String?, width: Int, height: Int, frame: RationalTime?, color: Int64?) -> String {
            // One with a name is written the same way wherever it comes from.
            let known = name.flatMap { EditShoot.parse(format: $0) }, (width, height) = known.map { ($0.width, $0.height) } ?? (width, height)
            var line = ""
            if let name { line += " name=\"\(Self.escaped(name))\"" }
            if let frame = known?.frame ?? frame, frame.value > 0 { line += " frameDuration=\"\(frame.value)/\(frame.timescale)s\"" }
            if width > 0, height > 0 { line += " width=\"\(width)\" height=\"\(height)\"" }
            if let color = EditAsset.colorName(color) { line += " colorSpace=\"\(color)\"" }
            if let place = formats.firstIndex(of: line) { return "r\(place + 1)" }
            formats.append(line)
            return "r\(formats.count)"
        }
        let own = format(name: shoot.format ?? EditShoot.name(width: shoot.width, height: shoot.height, frame: shoot.frame), width: shoot.width, height: shoot.height, frame: shoot.frame, color: shoot.color)
        var used = [String: (id: String, format: String?)](), assets = ""
        for index in Set(pieces.map(\.recording)).sorted() {
            let asset = shoot.recordings[index].asset
            guard used[asset.identifier] == nil else { continue }
            let id = "a\(used.count + 1)", identifier = Self.escaped(asset.identifier)
            used[asset.identifier] = (id, nil)
            var line = "<asset id=\"\(id)\" name=\"\(Self.escaped(asset.name))\" uid=\"\(identifier)\" start=\"\(Self.time(asset.start.value, asset.start.timescale))\" duration=\"\(asset.length.value)/\(asset.length.timescale)s\""
            if asset.hasVideo {
                // For a picture without a frame rate the whole project would be refused.
                func picture(_ color: Int64?) -> String { format(name: asset.format, width: asset.width, height: asset.height, frame: asset.frame ?? shoot.frame, color: color) }
                line += " hasVideo=\"1\" format=\"\(picture(asset.color))\""
                // When a copy does not tell the color, or it has no name, a clip counts as of the project's. Said to be Rec. 709, HDR would
                // lose its highlights on the way through it.
                let shown = picture(EditAsset.colorName(asset.color) == nil ? shoot.color : asset.color)
                if shown != own { used[asset.identifier] = (id, shown) }
            }
            if asset.hasAudio { line += " hasAudio=\"1\"" }
            if asset.hasVideo { line += " videoSources=\"\(asset.videoSources)\"" }
            if asset.hasAudio { line += " audioSources=\"\(asset.audioSources)\" audioChannels=\"\(asset.channels)\" audioRate=\"\(asset.rate)\"" }
            if let auxiliary = asset.auxiliary { line += " auxVideoFlags=\"\(auxiliary)\"" }
            assets += "        \(line)>\n            <media-rep kind=\"original-media\" sig=\"\(identifier)\" src=\"\(Self.escaped(files[index].absoluteString))\"/>\n        </asset>\n"
        }

        // Asked again here: a word with a tone over it may have made the last clip of the teaser a short one.
        let dissolve = longestDissolve(self.dissolve), words = EditCaptions.Look(look, share: share), hung = Dictionary(grouping: captions.indices) { captions[$0].piece }
        var spine = "", offset = 0, teaser = ""
        for (number, piece) in pieces.enumerated() {
            let titles = (hung[number] ?? []).map { index in
                EditCaptions.title(captions[index], id: index + 1, look: words, offset: time(origin(piece.recording) + captions[index].first), start: hour, duration: time(captions[index].end - captions[index].first), isOn: piece.isOn)
            }.joined()
            let fade = dissolve > 0 && number > 0 && pieces[number - 1].isOpening && !piece.isOpening ? transition(at: offset, dissolve) : ""
            let text = clip(piece, number: number, at: offset, asset: used[shoot.recordings[piece.recording].asset.identifier]!, dissolve, captions: titles)
            spine += fade + text
            // The effects are all on the teaser and at its end, and are looked for there. With 8,000 captions the storyline has thirty
            // million letters, and looking through all of them for each of the three took 1.4 seconds.
            teaser += piece.isOpening ? text : fade
            offset += piece.frames
        }
        if let card, pieces.contains(where: \.isOpening) {
            let picture = format(name: "FFVideoFormatRateUndefined", width: card.width, height: card.height, frame: nil, color: 0x010D01)
            assets += "        <asset id=\"card\" name=\"\(Self.escaped(card.name))\" start=\"0s\" duration=\"0s\" hasVideo=\"1\" format=\"\(picture)\" videoSources=\"1\">\n            <media-rep kind=\"original-media\" src=\"\(Self.escaped(card.file.absoluteString))\"/>\n        </asset>\n"
        }
        if let tone, pieces.contains(where: \.isBleeped) {
            assets += "        <asset id=\"tone\" name=\"\(Self.escaped(tone.name))\" start=\"0s\" duration=\"\(Self.time(Int64((tone.seconds * Double(tone.rate)).rounded(.down)), Int64(tone.rate)))\" hasAudio=\"1\" audioSources=\"1\" audioChannels=\"\(tone.channels)\" audioRate=\"\(tone.rate)\">\n            <media-rep kind=\"original-media\" src=\"\(Self.escaped(tone.file.absoluteString))\"/>\n        </asset>\n"
        }
        var resources = formats.enumerated().map { "        <format id=\"r\($0.offset + 1)\"\($0.element)/>\n" }.joined() + assets
        if teaser.contains("ref=\"e1\"") { resources += "        <effect id=\"e1\" name=\"Cross Dissolve\" uid=\"FxPlug:4731E73A-8DAC-4113-9A30-AE85B1761265\"/>\n" }
        if teaser.contains("ref=\"e2\"") { resources += "        <effect id=\"e2\" name=\"Audio Crossfade\" uid=\"FFAudioTransition\"/>\n" }
        if !captions.isEmpty || (card == nil && hasTitle && pieces.contains(where: \.isOpening)) { resources += EditCaptions.effect }
        if teaser.contains("ref=\"e3\"") { resources += "        <effect id=\"e3\" name=\"Color Adjustments\" uid=\"FxPlug:7E2022A5-202B-4EEB-A311-AC2B585D01B0\"/>\n" }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>

        <fcpxml version="1.11">
            <import-options>
                <option key="library location" value="\(Self.escaped(library.absoluteString))"/>
                <option key="copy assets" value="0"/>
                <option key="suppress warnings" value="1"/>
            </import-options>
            <resources>
        \(resources)    </resources>
            <event name="\(Self.escaped(event))">
                <project name="\(Self.escaped(name))">
                    <sequence format="\(own)" duration="\(time(offset))" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                        <spine>
        \(spine)                </spine>
                    </sequence>
                </project>
            </event>
        </fcpxml>

        """
    }

    private func transition(at offset: Int, _ dissolve: Int) -> String {
        "                    <transition name=\"Cross Dissolve\" offset=\"\(time(offset - dissolve / 2))\" duration=\"\(time(dissolve))\">\n                        <filter-video ref=\"e1\" name=\"Cross Dissolve\"/>\n                        <filter-audio ref=\"e2\" name=\"Audio Crossfade\"/>\n                    </transition>\n"
    }

    /// The tone that hangs on a silent piece.
    private func tone(_ tone: Tone, under piece: EditPiece, at start: Int) -> String {
        // One that is shorter than the word is laid down again and again, in equal lengths.
        let from = Int((tone.start * shoot.fps).rounded(.up)), whole = max(1, Int(tone.seconds * shoot.fps) - from), count = (piece.frames + whole - 1) / whole
        return (0..<count).map { number in
            let first = piece.frames * number / count, end = piece.frames * (number + 1) / count
            return "                        <asset-clip ref=\"tone\" lane=\"-1\" offset=\"\(time(start + first))\" name=\"\(Self.escaped(tone.name))\" start=\"\(time(from))\" duration=\"\(time(end - first))\"\(piece.isOn ? "" : " enabled=\"0\"") audioRole=\"effects\">\n                            <adjust-volume amount=\"\(Self.decibels(tone.volume))\"/>\n                        </asset-clip>\n"
        }.joined()
    }

    /// How much of the width of a frame of 16:9 the project's frame has.
    private var share: Double { CaptionStyle.share(width: Double(shoot.width), height: Double(shoot.height)) }

    /// The place of a card, made for a frame of 16:9, in a narrower one: as far from the edge in proportion. Places count in percent of the
    /// frame's height, so in an upright one the card would lie beside the picture.
    private func placed(_ position: String) -> String {
        let numbers = position.split(separator: " ").compactMap { Double($0) }
        return share < 1 && numbers.count == 2 ? String(format: "%g %g", numbers[0] * share, numbers[1]) : position
    }

    /// "Coming up" over the whole teaser, fading out with it. In a storyline of its own, where the fade is a dissolve at the
    /// end, as the author makes it. Above the captions, when the teaser has any.
    private func cover(at start: Int, _ dissolve: Int) -> String {
        let length = pieces.filter(\.isOpening).reduce(0) { $0 + $1.frames }
        guard length > 0, card != nil || hasTitle else { return "" }
        let lane = captions.contains { pieces[$0.piece].isOpening } ? 2 : 1
        var out = "                        <spine lane=\"\(lane)\" offset=\"\(time(start))\">\n"
        if let card {
            out += "                            <video ref=\"card\" offset=\"0s\" name=\"\(Self.escaped(card.name))\" start=\"\(hour)\" duration=\"\(time(length))\">\n                                <adjust-transform position=\"\(placed(card.position))\"/>\n                            </video>\n"
        } else {
            // The words of the title stand at the foot of the picture by themselves. Here they are at the top, as far from the edge, and in
            // the middle as in the author's last vlog: at the left the first letter was cut off. They are a third larger than a caption
            // of the usual size, whatever size the captions have. At the largest one half of every letter was above the picture.
            out += EditCaptions.title(EditCaption(piece: 0, first: 0, end: length, text: "COMING UP..."), id: 0, look: .init(CaptionStyle(font: look.font), share: share), lane: nil, place: ("0 95", "1.33 1.33"),
                                      offset: "0s", start: hour, duration: time(length), isOn: true)
        }
        if dissolve > 0, dissolve < length {
            out += "                            <transition name=\"Cross Dissolve\" offset=\"\(time(length - dissolve))\" duration=\"\(time(dissolve))\">\n                                <filter-video ref=\"e1\" name=\"Cross Dissolve\"/>\n                            </transition>\n"
        }
        return out + "                        </spine>\n"
    }

    /// The marks of a piece, each at a moment of its own. Those of lines that went one after another all want to be at the start of
    /// the next piece, where they would lie on top of each other and only one could be read.
    private func marks(of number: Int, at offset: Int) -> [(frame: Int, text: String)] {
        let piece = pieces[number]
        // Final Cut leaves out a mark when an earlier one of the clip stands where it would be if the clip's own clock were the
        // timeline's.
        let ahead = offset - origin(piece.recording) - piece.first
        var out = [(frame: Int, text: String)]()
        for mark in marks where mark.piece == number {
            let wanted = max(piece.first, min(mark.frame, piece.end - 1))
            func isFree(_ frame: Int) -> Bool { !out.contains { $0.frame == frame || abs($0.frame - frame) == abs(ahead) } }
            if let free = (wanted..<piece.end).first(where: isFree) ?? (piece.first..<wanted).last(where: isFree) { out.append((free, mark.text)) }
            else if let last = out.indices.last { out[last].text += " / " + mark.text }
        }
        return out.sorted { $0.frame < $1.frame }
    }

    private func clip(_ piece: EditPiece, number: Int, at offset: Int, asset: (id: String, format: String?), _ dissolve: Int, captions: String) -> String {
        let recording = shoot.recordings[piece.recording], source = recording.asset
        // One that holds for a few frames only is no clip of its own. What holds longest counts.
        let settings = settings(of: number), ends = settings.dropFirst().map(\.first) + [piece.end]
        let setting = zip(settings, ends).max { $0.1 - $0.0.first < $1.1 - $1.0.first }!.0.setting
        let start = origin(piece.recording) + piece.first
        var line = "<asset-clip ref=\"\(asset.id)\" offset=\"\(time(offset))\" name=\"\(Self.escaped(titles[number] ?? recording.name))\" start=\"\(time(start))\" duration=\"\(time(piece.frames))\""
        if !piece.isOn { line += " enabled=\"0\"" }
        // Without this a clip counts as one of the project's own format.
        if let format = asset.format { line += " format=\"\(format)\"" }
        if source.hasVideo { line += " tcFormat=\"\(source.dropsFrames ? "DF" : "NDF")\"" }
        if source.hasAudio { line += " audioRole=\"\(Self.escaped(setting.role.flatMap { $0.isEmpty ? nil : $0 } ?? "dialogue"))\"" }
        if source.hasVideo, let role = setting.videoRole, !role.isEmpty, role != "video" { line += " videoRole=\"\(Self.escaped(role))\"" }
        var inside = "", hung = ""
        // One of another rate plays at its own speed. Left alone Final Cut would fit a similar one to the project frame by frame: 25 in
        // 24 would take 4 % longer, and end before its last word. Of the rates it knows this version of its files can name ten.
        if source.hasVideo, let rate = source.picture.map({ 1 / $0.seconds }), abs(rate - shoot.fps) > 0.001 {
            let named = [23.98, 24, 25, 29.97, 30, 47.95, 48, 50, 59.94, 60].first { abs($0 - rate) < 0.02 }
            inside += "                        <conform-rate scaleEnabled=\"0\"\(named.map { " srcFrameRate=\"\(String(format: "%g", $0))\"" } ?? "")/>\n"
        }
        if source.hasVideo, let fit = setting.fit { inside += "                        <adjust-conform type=\"\(fit.rawValue)\"/>\n" }
        if source.hasVideo, let placement = setting.placement {
            inside += "                        <adjust-transform position=\"\(String(format: "%g %g", placement.x, placement.y))\" scale=\"\(String(format: "%g %g", placement.width, placement.height))\"/>\n"
        }
        // A picture that was taken off must not come back. Final Cut passes over `srcEnable`, which is there to say so.
        if setting.isUnseen { inside += "                        <adjust-blend amount=\"0\"/>\n" }
        let volume = Self.decibels(setting.volume)
        var tuned = ""
        if let amount = setting.loudness { tuned += "                            <adjust-loudness amount=\"\(String(format: "%g", amount))\" uniformity=\"\(String(format: "%g", setting.uniformity))\"/>\n" }
        if let amount = setting.isolation { tuned += "                            <adjust-voiceIsolation amount=\"\(String(format: "%g", amount))\"/>\n" }
        // The volume stands on the clip, whatever else is set. In the channels it is another one: the clip's own stays at 0 in the
        // inspector, and a balance would put its own on top.
        if source.hasAudio, volume != "0dB" { inside += "                        <adjust-volume amount=\"\(volume)\"/>\n" }
        if piece.isBleeped, let tone { hung += self.tone(tone, under: piece, at: start) }
        if piece.isOpening, number == pieces.firstIndex(where: \.isOpening) { hung += cover(at: start, dissolve) }
        inside += hung + captions
        for mark in marks(of: number, at: offset) {
            inside += "                        <marker start=\"\(time(origin(piece.recording) + mark.frame))\" duration=\"\(time(1))\" value=\"\(Self.escaped(mark.text))\"/>\n"
        }
        if source.hasAudio, !tuned.isEmpty || setting.channels != nil {
            for channels in setting.channels ?? [Array(1...max(1, min(source.channels, 8)))] {
                inside += "                        <audio-channel-source srcCh=\"\(channels.map(String.init).joined(separator: ", "))\">\n\(tuned)                        </audio-channel-source>\n"
            }
        }
        // The author's teasers are all in black and white, by the saturation in Color Adjustments. When a file does not say in which range
        // the effect works, Final Cut takes that of HLG, in a project without HDR as well.
        if piece.isOpening, source.hasVideo {
            let range = [0x091209, 0x091009].contains(shoot.color) ? "" : "                            <param name=\"Control Range\" key=\"19\" value=\"0 (SDR)\"/>\n"
            inside += "                        <filter-video ref=\"e3\" name=\"Color Adjustments\">\n\(range)                            <param name=\"Saturation\" key=\"16\" value=\"-100\"/>\n                        </filter-video>\n"
        }
        return inside.isEmpty ? "                    \(line)/>\n" : "                    \(line)>\n\(inside)                    </asset-clip>\n"
    }
}
