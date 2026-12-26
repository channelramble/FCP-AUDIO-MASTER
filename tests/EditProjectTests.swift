import AppKit
import AVFoundation

/// Checks for the way from a copied timeline to the finished project file: what is read from the copy and taken into the cut,
/// where the pieces begin and end, the tone over a word, the teaser, and the file itself. All on made-up footage. The last one
/// makes a few hundred random shoots with random decisions, writes their project files and reads them back.
///
/// With Final Cut Pro on the Mac every file is held against Final Cut's own description of its project files as well.
/// `FCPXML_DTD` in the environment can name another copy of it. Without one the rules in `ProjectFile` have to do.
@main struct EditProjectTests {
    static var failures = 0
    /// Everything that is written goes in here.
    static let room = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-toolkit-cut-tests-\(UUID().uuidString)", isDirectory: true)
    static let form: URL? = (ProcessInfo.processInfo.environment["FCPXML_DTD"].map { URL(fileURLWithPath: $0) } ?? EditLibrary.description(in: URL(fileURLWithPath: "/Applications/Final Cut Pro.app")))
        .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    static func main() throws {
        try FileManager.default.createDirectory(at: room, withIntermediateDirectories: true)
        try reading()
        taking()
        times()
        planning()
        bleeping()
        teasers()
        marking()
        asking()
        writing()
        many()
        try dressing()
        // More of them on demand, to look for something rare.
        random(Int(ProcessInfo.processInfo.environment["SHOOTS"] ?? "") ?? 400)
        try? FileManager.default.removeItem(at: room)
        print(failures == 0 ? "All checks of the cut passed." : "\(failures) checks of the cut failed.")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Made-up footage

    /// A file of the footage, a minute long and with 30 frames a second unless told otherwise.
    static func file(_ name: String, start: RationalTime = RationalTime(0, 1), seconds: Double = 60, frame: RationalTime? = RationalTime(100, 3000), _ change: (inout EditAsset) -> Void = { _ in }) -> EditAsset {
        var asset = EditAsset(identifier: name, name: name, start: start, length: RationalTime(Int64((seconds * 48_000).rounded()), 48_000))
        (asset.frame, asset.width, asset.height) = (frame, 1920, 1080)
        change(&asset)
        return asset
    }

    /// Files as they lie in a timeline one after another, whole or in parts.
    static func shoot(_ frame: RationalTime, _ files: [EditAsset], parts: [[EditStretch]] = []) -> EditShoot {
        var shoot = EditShoot(frame: frame, width: 1920, height: 1080)
        shoot.recordings = files.enumerated().map { index, asset in
            .init(name: asset.name, asset: asset, media: MediaReference(identifier: asset.identifier), parts: parts.indices.contains(index) ? parts[index] : [EditStretch(start: 0, end: asset.length.seconds)])
        }
        return shoot
    }

    /// Lines by when they were said, in seconds of the file. One in small letters has no words: a noise, or a laugh.
    static func said(_ lines: [(text: String, start: Double, end: Double)], in recording: Int = 0, from first: Int = 1, until end: Double = 60) -> [EditPhrase] {
        lines.enumerated().map { place, line in
            let words = line.text.first?.isUppercase == true ? [SpokenWord(text: line.text, start: line.start, end: line.end)] : []
            return EditPhrase(id: first + place, recording: recording, stretch: EditStretch(start: line.start, end: line.end), words: words, before: line.start - (place > 0 ? lines[place - 1].end : 0),
                              after: (place + 1 < lines.count ? lines[place + 1].start : end) - line.end, level: 0, peak: 0)
        }
    }

    static func keep(_ ids: Int..., hold: [Int: Double] = [:], opening: [Int] = []) -> EditDecision {
        var decision = EditDecision()
        (decision.keep, decision.hold, decision.opening) = (Set(ids), hold, opening)
        return decision
    }

    /// Pieces in few words: "0: 12-40", with "off" for one that is switched off, "teaser" and "tone".
    static func told(_ pieces: [EditPiece]) -> [String] {
        pieces.map { "\($0.recording): \($0.first)-\($0.end)" + ($0.isOn ? "" : " off") + ($0.isOpening ? " teaser" : "") + ($0.isBleeped ? " tone" : "") }
    }

    static func project(_ shoot: EditShoot, _ pieces: [EditPiece]) -> EditProject {
        EditProject(name: "Lamps", event: "Desk", library: room.appendingPathComponent("Home.fcpbundle", isDirectory: true), shoot: shoot, pieces: pieces, files: shoot.recordings.map { URL(fileURLWithPath: "/Volumes/Footage/\($0.asset.identifier).mov") })
    }

    /// The finished file of a project, read back. Any rule it breaks is a failure.
    static func file(of project: EditProject, line: Int = #line) -> ProjectFile {
        let text = project.document()
        guard let file = ProjectFile(text, of: project) else { fatalError("line \(line): the file cannot be read:\n\(text)") }
        expect(file.broken.isEmpty, "\(file.broken)", line: line)
        if let form { do { try EditLibrary.check(text, against: form) } catch { expect(false, error.localizedDescription, line: line) } }
        return file
    }

    // MARK: Reading a copy

    /// What a copy says about clips and files that nobody but the edits asks for.
    static func reading() throws {
        var copy = CopiedTimeline(frame: "1001/30000", size: "3840, 2160", format: "FFVideoFormat3840x2160p2997", color: 0x091209)
        let hdr = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!.copyICCData()! as Data
        let desk = copy.file("desk", start: "107999892/30000", length: "18000000/600000", ["displayName": .string("Desk"), "videoFormatName": .string("FFVideoFormat3840x2160p2997"), "timecodeDisplayDropFrame": .int(1), "audioChannelCount": .int(2)],
                             picture: ["pixelSpaceFrameBounds": .string("{{0, 0}, {3840, 2160}}"), "frameDuration": .string("1001/30000"), "colorSpaceData": .data(hdr)])
        let phone = copy.file("phone", start: "18000500/600", length: "2400/60", ["displayName": .string("Phone"), "auxVideoFlags": .int(33), "audioChannelCount": .int(1), "audioSampleRate": .real(44100)],
                              picture: ["pixelSpaceFrameBounds": .string("{{0, 0}, {2160, 2160}}"), "frameDuration": .string("20/1199")])
        // Of some files a copy says no more than the name of the format. Those a phone recorded upright are among them, and the name is
        // that of the level picture that is turned.
        let upright = copy.file("upright", start: "0/1", length: "10/1", ["displayName": .string("Upright"), "videoFormatName": .string("FFVideoFormat3840x2160p60"), "rotationDegrees": .real(-90)], picture: nil)
        // Moved and scaled, its sound in two parts, and with the settings every clip has: they say nothing.
        copy.clip("Desk", desk, from: 2, seconds: 4, roles: ("dialogue.Boom", "video.Desk"), channels: [[0], [1]], effects: [
            ("Transform", CopiedTimeline.settings("Transform", ["Position/X": 12.5, "Position/Y": -3, "Scale (All)/Scale X": 1.4, "Scale (All)/Scale Y": 1.4, "Rotation": nil])),
            ("Spatial Conform", CopiedTimeline.settings("Spatial Conform", [:])), ("Compositing", CopiedTimeline.settings("Compositing", ["Opacity": nil], usual: 1)), ("Color", nil),
        ])
        copy.transition(seconds: 1)
        // Nothing sounds in it, but it has a picture.
        copy.clip("Hands", phone, from: 5, seconds: 3, sound: false, roles: ("dialogue", "B-Roll"))
        // Final Cut fits it to the project by itself, which is no effect of the editor's.
        copy.clip("Upright", upright, from: 1, seconds: 2, effects: [("Rate Conform", CopiedTimeline.settings("Rate Conform", ["Frame Sampling": 2])), ("Stabilization", nil)])
        // Turned a little, which no field tells.
        copy.clip("Phone", phone, from: 10, seconds: 2, effects: [("Transform", CopiedTimeline.settings("Transform", ["Rotation": 0.2]))])
        copy.title("Lower third", seconds: 2)
        // An effect that is switched off does nothing.
        copy.clip("Phone", phone, from: 12, seconds: 2, added: [("Glow", CopiedTimeline.settings("Glow", ["Amount": 3], flags: 0x8010))])
        copy.clip("Phone", phone, from: 14, seconds: 2, added: [("Glow", CopiedTimeline.settings("Glow", ["Amount": 3]))])
        // Switched on and left as it is. Of a clip on which it never was, a copy holds no settings for it.
        copy.clip("Phone", phone, from: 16, seconds: 2, effects: [("Stabilization", CopiedTimeline.settings("Stabilization", ["Translation Smooth": nil]))])
        // Fitted into the frame in another way, as Final Cut 13.0 keeps it: on the clip, and on the picture in it there is nothing.
        copy.clip("Phone", phone, from: 18, seconds: 2, effects: [("Spatial Conform", CopiedTimeline.settings("Spatial Conform", ["Type": 1])), ("Spatial Conform", CopiedTimeline.settings("Spatial Conform", [:]))])
        // A picture without sound can have a speed change too.
        copy.clip("Hands", phone, from: 20, seconds: 2, sound: false, effects: [("Retiming", CopiedTimeline.settings("Retiming", ["Time Map": 2]))])
        // Other pictures without sound lie in the storyline as they are, with nothing around them.
        copy.bare("Lake", phone, from: 30, seconds: 2, role: "B-Roll")
        let data = copy.clipboard, timeline = try MixTimeline(clipboard: data), clips = timeline.clips
        expect(clips.count == 10 && timeline.transitions == 1 && timeline.titles.count == 1, "\(clips.count) clips, \(timeline.transitions) transitions, \(timeline.titles.count) titles")
        guard clips.count == 10 else { return }
        expect(clips[0].placement == MixPlacement(x: 12.5, y: -3, width: 1.4, height: 1.4) && clips[0].channels == [[1], [2]] && !clips[0].dressed, "moved, scaled and laid out: \(clips[0])")
        expect(abs(clips[0].sourceStart - 2) < 0.001 && clips[0].picture == nil, "where it begins: \(clips[0].sourceStart)")
        expect(!clips[1].hasAudio && clips[1].media == nil && clips[1].picture.map { $0.media.identifier == "phone" && abs($0.start - 5) < 0.001 && !$0.retimed } == true && clips[8].picture?.retimed == true, "silent pictures: \(clips[1]) \(clips[8])")
        expect(clips.filter(\.hasAudio).map { "\($0.role ?? "-") \($0.roles.sound ?? "-")" } == ["dialogue dialogue.Boom"] + Array(repeating: "dialogue dialogue", count: 6), "roles of the sound: \(clips.map(\.roles))")
        expect(clips.map { $0.roles.picture ?? "-" } == ["video.Desk", "B-Roll", "video", "video", "video", "video", "video", "video", "video", "B-Roll"], "roles of the picture: \(clips.map(\.roles))")
        expect(clips.map(\.dressed) == [false, false, false, true, false, true, true, false, false, false] && clips[3].placement == nil, "what no field tells: \(clips.map(\.dressed))")
        expect(clips.map(\.fit) == Array(repeating: nil, count: 7) + [.fill, nil, nil], "how they are fitted: \(clips.map(\.fit))")
        // Fit, chosen again, is what is usual. Two that say different things, a number nobody knows and one that changes over time are not
        // understood, and what is not understood is named.
        for (types, fit, isNamed) in [([[:]], nil, false), ([["Type": 0.0]], nil, false), ([["Type": 2]], .unscaled, false), ([["Type": 2], ["Type": 2]], .unscaled, false), ([["Type": 1], ["Type": 2]], .fill, true), ([["Type": 3]], nil, true), ([["Size": 1]], nil, true)] as [([[String: Double?]], MixFit?, Bool)] {
            var copy = CopiedTimeline(frame: "1/30", size: "1920, 1080", format: "FFVideoFormat1920x1080p30", color: 0x010101)
            let file = copy.file("file", start: "0/1", length: "10/1", ["displayName": .string("File")], picture: ["pixelSpaceFrameBounds": .string("{{0, 0}, {1080, 1920}}"), "frameDuration": .string("1/30")])
            copy.clip("File", file, from: 1, seconds: 2, effects: types.map { ("Spatial Conform", CopiedTimeline.settings("Spatial Conform", $0)) })
            let clip = try MixTimeline(clipboard: copy.clipboard).clips.first, setting = try EditShoot(clipboard: copy.clipboard).recordings.first?.settings.first?.setting
            expect(clip?.fit == fit && clip?.dressed == isNamed && setting?.fit == fit, "fitted as \(types): \(clip?.fit?.rawValue ?? "-"), \(clip?.dressed == true ? "" : "not ")named")
        }

        let shoot = try EditShoot(clipboard: data)
        expect(shoot.format == "FFVideoFormat3840x2160p2997" && shoot.width == 3840 && shoot.height == 2160 && shoot.color == 0x091209 && shoot.frame == RationalTime(1001, 30000), "the project: \(shoot.format ?? "-") \(shoot.width) \(shoot.height)")
        expect(shoot.recordings.map(\.name) == ["Desk", "Hands", "Upright", "Phone", "Lake"] && shoot.recordings.map(\.isMute) == [false, true, false, false, true], "\(shoot.recordings.map(\.name)) \(shoot.recordings.map(\.isMute))")
        guard shoot.recordings.count == 5 else { return }
        expect(shoot.recordings[0].settings[0].setting.role == "dialogue.Boom" && shoot.recordings[0].role == "dialogue" && shoot.recordings.map { $0.settings[0].setting.videoRole } == ["video.Desk", "B-Roll", "video", "video", "B-Roll"], "their roles: \(shoot.recordings.map(\.settings))")
        let first = shoot.recordings[0].asset, second = shoot.recordings[1].asset, third = shoot.recordings[2].asset
        expect(first.dropsFrames && first.color == 0x091209 && first.format == "FFVideoFormat3840x2160p2997" && first.frame == RationalTime(1001, 30000), "the desk: \(first)")
        expect(!second.dropsFrames && second.format == nil && second.frame == RationalTime(20, 1199) && second.width == 2160 && second.auxiliary == 33 && second.channels == 1 && second.rate == 44100, "the phone: \(second)")
        expect(third.format == "FFVideoFormat3840x2160p60" && third.frame == nil && third.color == nil && third.picture == RationalTime(100, 6000), "the one held upright: \(third)")
        expect(shoot.left.map { EditShoot.count($0.count, $0.what) } == ["1 clip with a speed change", "effects or picture settings on 3 clips", "1 title", "1 transition"], "what does not come along: \(shoot.left)")

        // A color profile stands for the numbers project files want. One without a name is left to the file.
        for (space, code) in [(CGColorSpace.itur_709, 0x010101), (CGColorSpace.sRGB, 0x010D01), (CGColorSpace.itur_2100_PQ, 0x091009), (CGColorSpace.displayP3, 0)] as [(CFString, Int64)] {
            let found = CGColorSpace(name: space)?.copyICCData().map { EditAsset.colorCode(profile: $0 as Data) }
            expect(found == code, "\(space) is \(found ?? -1)")
        }
        expect(EditAsset.colorCode(profile: Data("nothing".utf8)) == 0 && EditAsset.colorName(0) == nil, "no profile at all")
    }

    // MARK: What is taken from a timeline

    /// A clip of the main storyline that shows a file from `from` on, for so many seconds.
    static func clip(_ file: String, _ from: Double, _ seconds: Double, _ change: (inout MixClip) -> Void = { _ in }) -> MixClip {
        var clip = MixClip(id: UUID().uuidString, name: file, row: .main, start: 0, frames: Int((seconds * 30).rounded()))
        (clip.media, clip.sourceStart, clip.role) = (MediaReference(identifier: file), from, "dialogue")
        change(&clip)
        return clip
    }

    /// The same without its sound: taken off, or never there.
    static func bare(_ file: String, _ from: Double, _ seconds: Double, _ change: (inout MixClip) -> Void = { _ in }) -> MixClip {
        clip(file, from, seconds) { ($0.hasAudio, $0.media, $0.sourceStart, $0.picture) = (false, nil, 0, (MediaReference(identifier: file), from, false)); change(&$0) }
    }

    /// What an edit makes of those clips, one after another. What hangs on them says itself where it is.
    static func taken(_ clips: [MixClip], hung: [MixClip] = [], from files: [EditAsset] = [file("A"), file("B")], in frame: RationalTime = RationalTime(100, 3000)) -> EditShoot {
        var timeline = MixTimeline(frame: frame), shoot = EditShoot(frame: frame, width: 1920, height: 1080)
        for clip in clips {
            var clip = clip
            // They are made for 30 frames a second.
            (clip.start, clip.frames) = (timeline.totalFrames, Int((Double(clip.frames) / 30 / frame.seconds).rounded()))
            timeline.totalFrames += clip.frames
            timeline.clips.append(clip)
        }
        timeline.clips += hung
        shoot.take(timeline, assets: Dictionary(files.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first }))
        return shoot
    }

    static func taking() {
        /// "A 0-20 25-30", with "mute" behind it.
        func recordings(_ shoot: EditShoot) -> [String] {
            shoot.recordings.map { recording in
                let parts = recording.parts.map { String(format: "%g-%g", ($0.start * 1000).rounded() / 1000, ($0.end * 1000).rounded() / 1000) }
                return ([recording.asset.identifier] + parts + (recording.isMute ? ["mute"] : [])).joined(separator: " ")
            }
        }
        func left(_ shoot: EditShoot) -> [String] { shoot.left.map { EditShoot.count($0.count, $0.what) } }

        // A file that a silence remover cut up is one recording. One that comes back later is another.
        expect(recordings(taken([clip("A", 0, 10), clip("A", 10, 10), clip("A", 25, 5)])) == ["A 0-20 25-30"], "cut up")
        expect(recordings(taken([clip("A", 0, 10), clip("B", 0, 5), clip("A", 10, 10)])) == ["A 0-10", "B 0-5", "A 10-20"], "with another file between")
        expect(recordings(taken([clip("A", 0, 10), clip("A", 0, 10)])) == ["A 0-10", "A 0-10"], "twice the same")
        expect(recordings(taken([clip("A", 20, 10), clip("A", 0, 10)])) == ["A 20-30", "A 0-10"], "turned around")
        // A moment that two clips in a row both show is taken once. A real repeat stays one.
        expect(recordings(taken([clip("A", 0, 10), clip("A", 9.8, 10)])) == ["A 0-19.8"], "a moment twice")
        expect(recordings(taken([clip("A", 0, 10), clip("A", 5, 10)])) == ["A 0-10", "A 5-15"], "half of it twice")
        expect(recordings(taken([clip("A", 0, 50), clip("A", 48, 10)])) == ["A 0-50", "A 48-58"], "two seconds of a long one twice")
        expect(recordings(taken([clip("A", 0, 10), clip("A", 9.7, 0.2), clip("A", 10, 5)])) == ["A 0-15"], "nothing new in it")
        expect(recordings(taken([clip("A", 50, 20)])) == ["A 50-60"], "past the end of the file")

        // Final Cut fits footage of 24 frames to a project of 25. It runs 4 % faster there, so 50 seconds show 52.083 of it, and its
        // clock, which begins at timecode zero, says a place in the file that is minutes off.
        let film = file("A", start: RationalTime(3600, 1), seconds: 70, frame: RationalTime(100, 2400))
        func faster(_ from: Double, _ seconds: Double, _ change: (inout MixClip) -> Void = { _ in }) -> MixClip {
            clip("A", from, seconds) { ($0.sourceStart, $0.fitted) = ((3600 + from) * 0.96 - 3600, (1 / 0.96, 150)); change(&$0) }
        }
        for (clips, wanted, from) in [([faster(10, 50)], ["A 10-62.083"], [10.0]), ([faster(50, 50)], ["A 50-70"], [50.0]), ([faster(0, 48), faster(50, 9.6) { $0.volume = 4 }], ["A 0-60"], [0.0, 50.0])] {
            let shoot = taken(clips, from: [film], in: RationalTime(100, 2500))
            expect(recordings(shoot) == wanted && shoot.recordings[0].settings.map { ($0.from * 1000).rounded() / 1000 } == from, "24 frames in 25: \(recordings(shoot)), set from \(shoot.recordings[0].settings.map(\.from))")
        }
        // The same with the sound taken off and still there, in step with the picture.
        let apart = taken([bare("A", 20, 10) { $0.fitted = (1 / 0.96, 150) }], hung: [faster(20, 10) { ($0.row, $0.audioOnly, $0.volume) = (.connected, true, 3) }], from: [film])
        expect(recordings(apart) == ["A 20-30.417"] && apart.recordings[0].volume == 3 && apart.left.isEmpty, "24 frames in 25, detached: \(recordings(apart)) \(apart.left)")
        let later = taken([bare("A", 0, 60) { $0.fitted = (1 / 0.96, 150) }], hung: [faster(5 / 0.96, 0) { ($0.row, $0.audioOnly, $0.start, $0.frames) = (.connected, true, 125, 1375) }], from: [film], in: RationalTime(100, 2500))
        expect(recordings(later) == ["A 0-62.5"] && later.left.isEmpty, "the same with 5 seconds of the sound taken away: \(recordings(later)) \(later.left)")

        // How a clip is set belongs to its moments, and does not part a sentence that runs through a cut.
        let moved = MixPlacement(x: 10, y: 0, width: 1.5, height: 1.5)
        var shoot = taken([
            clip("A", 0, 10), clip("A", 10, 10) { ($0.volume, $0.placement) = (4, moved) },
            clip("A", 20, 10) { ($0.loudness, $0.loudnessAmount, $0.loudnessUniformity, $0.voiceIsolation, $0.isolationAmount) = (true, 30, 80, true, 60) }, clip("A", 40, 10),
        ])
        expect(recordings(shoot) == ["A 0-30 40-50"], "parts: \(recordings(shoot))")
        expect(shoot.recordings[0].settings.map(\.from) == [0, 10, 20, 40], "settings from \(shoot.recordings[0].settings.map(\.from))")
        func settings(_ first: Int, _ end: Int) -> [(first: Int, setting: EditSetting)] { shoot.settings(of: EditPiece(recording: 0, first: first, end: end, phrases: [])) }
        expect(settings(30, 240).map(\.first) == [30] && settings(30, 240)[0].setting == EditSetting(role: "dialogue"), "a piece inside the first clip")
        expect(settings(270, 330).map(\.first) == [270, 300] && settings(270, 330)[1].setting == EditSetting(role: "dialogue", volume: 4, placement: moved), "a piece over a cut")
        expect(settings(610, 630)[0].setting == EditSetting(role: "dialogue", loudness: 30, uniformity: 80, isolation: 60), "a piece inside the third")
        // A clip of which nothing but a hair is left between its neighbors holds for no frame at all.
        shoot = taken([clip("A", 0, 10), clip("A", 9.99, 0.04) { $0.volume = 1 }, clip("A", 10, 5) { $0.volume = 2 }])
        expect(settings(270, 330).map(\.first) == [270, 300] && settings(270, 330)[1].setting.volume == 2, "two on one frame: \(settings(270, 330))")
        // Enhancements that are there and switched off do nothing, and neither does a layout that is how every clip begins.
        shoot = taken([clip("A", 0, 10) { ($0.loudness, $0.loudnessAmount, $0.voiceIsolation, $0.isolationAmount, $0.channels) = (false, 30, false, 60, [[1, 2]]) }])
        expect(shoot.recordings[0].settings[0].setting == EditSetting(role: "dialogue") && shoot.left.isEmpty, "nothing is set")
        expect(taken([clip("A", 0, 10) { $0.channels = [[2]] }]).recordings[0].settings[0].setting.channels == [[2]], "one channel of two")

        // A muted clip is not to be heard, and says nothing about the others of its file. As low as the slider goes is muted too.
        shoot = taken([clip("A", 0, 10) { $0.volume = -96 }, clip("A", 10, 10), clip("A", 30, 5) { $0.volume = -95.6 }])
        expect(recordings(shoot) == ["A 0-10 mute", "A 10-20", "A 30-35 mute"] && shoot.recordings.map(\.volume) == [-96, 0, -96], "muted: \(recordings(shoot)) \(shoot.recordings.map(\.volume))")
        // A picture whose sound was taken off stays, without it. A file that has none needs no volume.
        shoot = taken([clip("A", 0, 10), bare("B", 3, 4), bare("C", 0, 5)], from: [file("A"), file("B"), file("C") { $0.hasAudio = false }])
        expect(recordings(shoot) == ["A 0-10", "B 3-7 mute", "C 0-5 mute"] && shoot.recordings.map(\.volume) == [0, -96, 0] && shoot.left.isEmpty, "silent pictures: \(recordings(shoot)) \(shoot.recordings.map(\.volume))")
        // The sound can also be there as a clip of its own, right under the picture it was detached from.
        func detached(_ start: Double, _ from: Double, _ seconds: Double) -> MixClip {
            var sound = clip("A", from, seconds) { $0.volume = 3 }
            (sound.row, sound.audioOnly, sound.start) = (.connected, true, Int((start * 30).rounded()))
            return sound
        }
        shoot = taken([bare("A", 20, 10)], hung: [detached(0, 20, 10)])
        expect(recordings(shoot) == ["A 20-30"] && shoot.recordings[0].volume == 3 && shoot.left.isEmpty, "detached: \(recordings(shoot)) \(left(shoot))")
        for (what, sound) in [("moved", detached(1, 20, 9)), ("slipped by a fifth of a second", detached(0, 20.2, 10)), ("cut away for the most part", detached(0, 20, 4)), ("of another moment", detached(0, 5, 10))] {
            shoot = taken([bare("A", 20, 10)], hung: [sound])
            expect(recordings(shoot) == ["A 20-30 mute"] && left(shoot) == ["1 connected clip"], "detached and \(what): \(recordings(shoot)) \(left(shoot))")
        }

        // What cannot be cut, or does not come along, is named.
        shoot = taken([
            clip("A", 0, 10) { $0.enabled = false }, clip("A", 0, 10) { $0.enabled = false }, clip("Group", 0, 5) { ($0.media, $0.nested) = (nil, true) }, clip("A", 10, 5) { $0.retimed = true },
            clip("Title", 0, 5) { $0.media = nil }, clip("Title", 0, 5) { $0.media = nil }, clip("Photo", 0, 5), clip("Nobody knows", 0, 5),
            clip("B", 0, 5) { ($0.keyframed, $0.volume) = (true, -20) }, clip("B", 10, 5) { ($0.dressed, $0.audition) = (true, true) },
        ], hung: [detached(0, 0, 3)], from: [file("A"), file("B"), file("Photo") { $0.isStill = true }])
        expect(recordings(shoot) == ["B 0-5 10-15"] && shoot.recordings[0].volume == 0 && shoot.seconds == 60, "what is left to cut of \(shoot.seconds) s: \(recordings(shoot)) at \(shoot.recordings[0].volume) dB")
        expect(left(shoot) == ["1 clip that could not be read", "2 clips that are switched off", "1 clip with a speed change", "1 compound, multicam or synchronized clip", "1 connected clip",
                               "effects or picture settings on 1 clip", "other takes of 1 audition", "1 still image", "2 titles or generators", "volume keyframes on 1 clip"], "named: \(left(shoot))")
        // The three kinds of clips that hold clips, as they lie in a copy, one in the main storyline and one connected to a clip.
        for kind in ClipFixture.Holding.allCases {
            var copy = ClipFixture()
            let film = copy.media("Original Media/talk.mov"), one = copy.clip("Inside", media: film, from: 0, seconds: 4), two = copy.clip("Inside too", media: film, from: 9, seconds: 4)
            let main = copy.holding(kind, "Main", [one], seconds: 5), hung = copy.holding(kind, "Hung", [two], seconds: 3, at: (0, 52))
            let shoot = try? EditShoot(clipboard: copy.timeline([main, copy.clip("Talk", media: film, from: 50, seconds: 8, hung: [hung])], seconds: 13)), named = shoot.map(left) ?? []
            expect(named.contains("1 compound, multicam or synchronized clip") && named.contains("1 connected clip") && shoot?.recordings.contains { $0.name.hasPrefix("Inside") } == false, "\(kind): \(named)")
            // One of a title is not a title, though nothing in it sounds.
            let title = copy.object("FFAnchoredGeneratorComponent", ["displayName": .string("Name"), "persistentID": .string("id-Name"), "clippedRange": ClipFixture.range(0, 6)]), logo = copy.holding(kind, "Logo", [title], seconds: 5)
            let quiet = (try? EditShoot(clipboard: copy.timeline([logo, copy.clip("Talk", media: film, from: 50, seconds: 8)], seconds: 13))).map(left) ?? []
            expect(quiet == ["1 compound, multicam or synchronized clip"], "\(kind), of a title: \(quiet)")
        }
        // A clip is called what the editor called it. What an earlier edit had switched off has its words for a name.
        expect(taken([clip("A", 0, 5) { $0.name = "Best take" }, clip("B", 0, 5) { $0.name = "CUT · So this is" }]).recordings.map(\.name) == ["Best take", "B"], "names")
    }

    // MARK: Frames

    /// Moments worked out by hand, from what was said down to the numbers in the file.
    ///
    /// The first: the file begins at 18000500/600 s, which is 899125.87 frames of 1001/30000 s, so its frames are counted from
    /// 899126. The line from 10 to 12 s lies between the frames 299.57 and 359.51 then, and with 0.06 s before it and 0.08 s after
    /// it the piece is 297-362. That begins 899423 frames after zero, at 900322423/30000 s, and shows the file from 9.914 s on.
    static func times() {
        let cases: [(project: RationalTime, start: RationalTime, frame: RationalTime, line: (Double, Double), piece: String, clip: String, length: String, rate: String?)] = [
            (RationalTime(1001, 30000), RationalTime(18_000_500, 600), RationalTime(20, 1199), (10, 12), "0: 297-362", "900322423/30000s", "13013/6000s", "59.94"),
            // Ten hours of timecode, and 25 frames in a project of 24.
            (RationalTime(100, 2400), RationalTime(36_000, 1), RationalTime(100, 2500), (4, 6), "0: 94-146", "432047/12s", "13/6s", "25"),
            // One hour in drop frame.
            (RationalTime(1001, 60000), RationalTime(107_892 * 1001, 30000), RationalTime(1001, 30000), (5, 7), "0: 296-425", "2703701/750s", "43043/20000s", "29.97"),
            // A clock that counts samples.
            (RationalTime(100, 2500), RationalTime(1_482_743, 48_000), RationalTime(100, 2500), (1, 2), "0: 23-53", "159/5s", "6/5s", nil),
            // 120 frames, which this version of Final Cut's files has no word for.
            (RationalTime(1001, 24000), RationalTime(0, 1), RationalTime(100, 12000), (20, 21), "0: 478-506", "239239/12000s", "7007/6000s", ""),
        ]
        for test in cases {
            let shoot = shoot(test.project, [file("A", start: test.start, frame: test.frame)])
            let pieces = EditPlanner.pieces(shoot, phrases: said([("Hello", test.line.0, test.line.1)]), decision: keep(1), rhythm: EditRhythm(pause: 0.85, glimpse: 0, ending: 0))
            expect(told(pieces) == [test.piece], "\(test.project) gives \(told(pieces))")
            let clip = file(of: project(shoot, pieces)).clips[0].element, conform = clip.elements(forName: "conform-rate").first
            expect(clip["start"] == test.clip && clip["duration"] == test.length, "\(test.project): it begins at \(clip["start"] ?? "-") and lasts \(clip["duration"] ?? "-")")
            // One of the project's own rate says nothing. Any other plays at its own speed, and names its rate when there is a word for it.
            expect((conform == nil) == (test.rate == nil) && conform.map { $0["scaleEnabled"] == "0" && ($0["srcFrameRate"] ?? "") == test.rate } ?? true, "\(test.project): \(conform?.xmlString ?? "no rate")")
            // The other way round: what the clip shows is what was meant, to the frame.
            let from = (ProjectFile.time(clip["start"])?.seconds ?? 0) - test.start.seconds, to = from + (ProjectFile.time(clip["duration"])?.seconds ?? 0), frame = test.project.seconds
            expect(from <= test.line.0 - 0.06 && from > test.line.0 - 0.06 - frame && to >= test.line.1 + 0.08 && to < test.line.1 + 0.08 + frame, "\(test.project): it shows \(from) to \(to)")
        }

        // The whole frames of a file. One that begins or ends inside a frame of the project does not fill that frame.
        for (frame, start, length, wanted) in [
            (RationalTime(1001, 30000), RationalTime(18_000_500, 600), RationalTime(60, 1), 0..<1798), (RationalTime(100, 2500), RationalTime(1_482_743, 48_000), RationalTime(480_000, 48_000), 1..<250),
            (RationalTime(100, 2500), RationalTime(0, 1), RationalTime(999, 1000), 0..<24), (RationalTime(100, 2500), RationalTime(1, 100), RationalTime(1, 100), 1..<1), (RationalTime(1001, 60000), RationalTime(1001, 1), RationalTime(1001, 1), 0..<60000),
        ] {
            let asset = file("A", start: start) { $0.length = length }, found = shoot(frame, [asset]).frames(of: asset)
            expect(found == wanted, "\(start) for \(length) in frames of \(frame) is \(found)")
        }
        let lamps = project(shoot(RationalTime(1001, 60000), [file("A")]), []), numbers = [0, 1, 60, 60000, 7].map(lamps.time)
        expect(numbers == ["0s", "1001/60000s", "1001/1000s", "1001s", "7007/60000s"], "times: \(numbers)")

        // A name stands for a size and a rate, for interlaced ones half of the number.
        let named = ["1080p2398", "720p24", "1080i5994", "3840x2160p5994", "3840x2160p120", "1920x1080p11988", "1080p240"].map { name in EditShoot.parse(format: "FFVideoFormat\(name)").map { "\($0.width) \($0.height) \($0.frame.value)/\($0.frame.timescale)" } ?? "-" }
        expect(named == ["1920 1080 1001/24000", "1280 720 100/2400", "1920 1080 2002/60000", "3840 2160 1001/60000", "3840 2160 100/12000", "1920 1080 1001/120000", "1920 1080 100/24000"], "names of formats: \(named)")
        expect(["FFVideoFormatRateUndefined", "FFVideoFormatDV720x480i5994_4x3", "FFVideoFormatOther", "", "p"].allSatisfy { EditShoot.parse(format: $0) == nil }, "names that say nothing")
        expect(EditShoot.name(width: 1920, height: 1080, frame: RationalTime(1001, 24000)) == "FFVideoFormat1080p2398" && EditShoot.name(width: 3840, height: 2160, frame: RationalTime(1, 60)) == "FFVideoFormat3840x2160p60"
            && EditShoot.name(width: 1080, height: 1920, frame: RationalTime(1, 60)) == nil && EditShoot.name(width: 1920, height: 1080, frame: RationalTime(20, 1199)) == nil, "formats that have a name")
    }

    // MARK: Where pieces begin and end

    /// At 25 frames a second, with 5 frames before a line and 10 after it, no piece under 10 frames, and 50 more after the last line.
    static func planning() {
        let slow = EditRhythm(pause: 1, held: 2, filled: 2, lead: 0.2, tail: 0.4, glimpse: 0, shortest: 0.4, ending: 2), frame = RationalTime(100, 2500), one = shoot(frame, [file("A")])
        func check(_ wanted: [String], _ phrases: [EditPhrase], _ decision: EditDecision, in shoot: EditShoot? = nil, by rhythm: EditRhythm? = nil, leaveCuts: Bool = false, _ what: String, line: Int = #line) {
            let shoot = shoot ?? one, rhythm = rhythm ?? slow, pieces = EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: rhythm, leaveCuts: leaveCuts)
            expect(told(pieces) == wanted, "\(what): \(told(pieces))", line: line)
            let wrong = broken(pieces, shoot, phrases, decision, rhythm, leaveCuts: leaveCuts)
            expect(wrong.isEmpty, "\(what): \(wrong)", line: line)
        }
        let three = said([("One", 10, 12), ("Two", 12.5, 14), ("Three", 17, 18)])
        check(["0: 245-360", "0: 420-510"], three, keep(1, 2, 3), "a short pause stays, a long one goes")
        let begins = EditPlanner.pieces(one, phrases: three, decision: keep(1, 2, 3), rhythm: slow).map(\.begins)
        expect(begins == [[250, 312], [425]], "where the lines begin: \(begins)")
        check(["0: 245-310", "0: 420-510"], three, keep(1, 3), "a line goes between two")
        check(["0: 245-310", "0: 310-353 off", "0: 420-510"], three, keep(1, 3), leaveCuts: true, "and stays there switched off")
        check([], three, keep(), "nothing stays")
        check(["0: 248-353 off", "0: 423-453 off"], three, keep(), leaveCuts: true, "all of it is switched off")
        check(["0: 248-425 off", "0: 425-603 off"], said([("One", 10, 17), ("Two", 17, 24)]), keep(), leaveCuts: true, "no more than twelve seconds in one")

        // The air around a line ends where one begins that goes. So does the picture after the last line, also when a laugh that
        // stays lies between the two.
        check(["0: 245-303", "0: 350-460"], said([("One", 10, 12), ("Two", 12.1, 14), ("Three", 14.04, 16)]), keep(1, 3), "close beside a line that goes")
        check(["0: 495-565"], said([("That is it", 20, 22), ("Was that good", 22.6, 25)]), keep(1), "after the last line")
        check(["0: 495-590"], said([("That is it", 20, 22), ("a laugh", 23.2, 23.4), ("Was that good", 23.6, 25)]), keep(1, 2), "after the last line and a laugh")
        // A pause in which something is to be seen may be up to two seconds long. Longer ones go, and nothing runs on into them.
        let near = said([("One", 10, 12), ("Two", 13.8, 15)])
        check(["0: 245-435"], near, keep(1, 2, hold: [1: 3]), "held")
        check(["0: 245-310", "0: 340-435"], near, keep(1, 2, hold: [2: 3]), "not held")
        check(["0: 245-310", "0: 348-435"], said([("One", 10, 12), ("Two", 14.12, 15)]), keep(1, 2, hold: [1: 8]), "too long to be held")
        check(["0: 245-310", "0: 340-435"], said([("One", 10, 12), ("But", 12.95, 13.05), ("Two", 13.8, 15)]), keep(1, 3, hold: [1: 8]), "held, with a line in it that goes")
        // So may one with a noise in it, when it is never quiet for longer than a pause may be.
        check(["0: 245-435"], said([("One", 10, 12), ("a click", 12.9, 13), ("Two", 13.8, 15)]), keep(1, 3), "a click in the middle")
        check(["0: 245-310", "0: 340-435"], said([("One", 10, 12), ("a click", 12.1, 12.2), ("Two", 13.8, 15)]), keep(1, 3), "a click at the beginning")
        check(["0: 45-85", "0: 245-435"], said([("One", 2, 3), ("Two", 10, 12), ("a click", 12.9, 13), ("Three", 13.8, 15)]), keep(1, 2, 4), "a click after a long silence")
        check(["0: 245-310", "0: 348-435"], said([("One", 10, 12), ("a click", 13, 13.2), ("Two", 14.12, 15)]), keep(1, 3), "too long, with a click")
        // A short line gets more of the silence around it, up to the next sound: the same on both sides, or more where there is some.
        var long = slow
        long.glimpse = 2
        let far = ("Later", 40.0, 41.0)
        check(["0: 230-280", "0: 995-1085"], said([("Yes", 10, 10.2), far]), keep(1, 2), by: long, "a glimpse")
        check(["0: 240-290", "0: 995-1085"], said([("a knock", 9.4, 9.6), ("Yes", 10, 10.2), far]), keep(2, 3), by: long, "a glimpse after a knock")
        check(["0: 210-260", "0: 995-1085"], said([("Yes", 10, 10.2), ("No", 10.4, 12), far]), keep(1, 3), by: long, "a glimpse before a line that goes")
        check(["0: 245-265", "0: 995-1085"], said([("a knock", 9, 9.8), ("Yes", 10, 10.2), ("a knock", 10.6, 12), far]), keep(2, 4), by: long, "a glimpse between two sounds")
        // A word between two lines that go, with no pause at all, is a piece of 10 frames all the same.
        check(["0: 300-310"], said([("One", 10, 12), ("Yes", 12, 12.04), ("Two", 12.04, 14)]), keep(2), "a short word")
        // Nothing beyond the ends of the file, or of what was selected.
        check(["0: 0-35", "0: 1470-1500"], said([("One", 0.04, 1), ("Two", 59, 60)]), keep(1, 2), "at the ends of the file")
        let half = shoot(frame, [file("A")], parts: [[EditStretch(start: 9.92, end: 12.2), EditStretch(start: 30, end: 40)]])
        check(["0: 248-305", "0: 750-835"], said([("One", 10, 12), ("Two", 30, 31)]), keep(1, 2), in: half, "at the ends of a part")

        // A single phrase that crosses a cut still belongs to both parts of the selection.
        let split = EditPlanner.pieces(half, phrases: said([("Long", 10, 31)]), decision: keep(), rhythm: slow, leaveCuts: true)
        expect(told(split) == ["0: 248-305 off", "0: 750-778 off"] && split.map(\.phrases) == [[1], [1]], "one phrase crosses parts: \(split)")
        // Overlapping or out-of-order recognition times must not lose a reject on either side of a kept piece.
        let spanning = EditPlanner.pieces(one, phrases: said([("Long", 1, 9), ("Keep", 4, 5)]), decision: keep(2), rhythm: slow, leaveCuts: true)
        expect(told(spanning) == ["0: 23-100 off", "0: 100-185", "0: 185-228 off"] && spanning.map(\.begins) == [[25], [100], [185]], "one reject in two gaps: \(spanning)")
        let early = EditPlanner.pieces(one, phrases: said([("Late", 12, 13), ("Early", 1, 2), ("Keep", 4, 5)]), decision: keep(3), rhythm: slow, leaveCuts: true)
        expect(told(early) == ["0: 23-53 off", "0: 100-185", "0: 298-328 off"] && early.map(\.phrases) == [[2], [3], [1]], "out of order: \(early)")

        // The same file twice, each time with its own lines, and in the order of the footage.
        let twice = shoot(frame, [file("A"), file("B"), file("A")], parts: [[EditStretch(start: 30, end: 40)], [EditStretch(start: 0, end: 60)], [EditStretch(start: 0, end: 20)]])
        check(["0: 770-835", "1: 120-160", "2: 245-360"], said([("One", 31, 33)]) + said([("Two", 5, 6)], in: 1, from: 2) + said([("Three", 10, 12)], in: 2, from: 3), keep(1, 2, 3), in: twice, "the same file twice")
        // A shot nobody speaks in goes. With the cuts left in it is there, whole and switched off. One without sound stays whole.
        let quiet = said([("a knock", 31, 31.2)]) + said([("Two", 5, 6)], in: 1, from: 2)
        check(["1: 120-210"], quiet, keep(2), in: twice, "nobody speaks")
        check(["0: 750-1000 off", "1: 120-210", "2: 0-500 off"], quiet, keep(2), in: twice, leaveCuts: true, "nobody speaks, left in")
        // With them a longer stretch without words is there too, when the rhythm asks for that: before, between and after the lines, and in
        // a part nobody speaks in.
        var shots = slow
        shots.shot = 4
        check(["0: 0-245 off", "0: 245-310", "0: 310-353 off", "0: 420-510", "0: 510-1500 off"], three, keep(1, 3), by: shots, leaveCuts: true, "stretches without words")
        check(["0: 0-248 off", "0: 248-353 off", "0: 423-453 off", "0: 453-1500 off"], three, keep(), by: shots, leaveCuts: true, "nothing stays, and the stretches without words")
        check(["0: 245-310", "0: 420-510"], three, keep(1, 3), by: shots, "stretches without words that are taken out")
        check(["0: 248-305", "0: 750-1000 off"], said([("One", 10, 12)]), keep(1), in: half, by: shots, leaveCuts: true, "a part without words")
        for (least, middle) in [(3.96, ["0: 160-259 off"]), (3.97, [])] {
            (shots.shot, shots.ending) = (least, 0)
            check(["0: 95-160"] + middle + ["0: 259-325", "0: 325-1500 off"], said([("One", 4, 6), ("Two", 10.56, 12.6)]), keep(1, 2), by: shots, leaveCuts: true, "99 frames where it takes \(least) s")
        }
        (shots.shot, shots.ending) = (4, slow.ending)
        check(["0: 750-1000 off", "1: 0-120 off", "1: 120-210", "1: 210-1500 off", "2: 0-500 off"], quiet, keep(2), in: twice, by: shots, leaveCuts: true, "nobody speaks in two of three")
        expect(EditRhythm.of(.vlog).shot == 4 && EditRhythm.of(.tech).shot == .infinity, "at the desk nobody looks for a shot in the silence")
        // A clip without a word that was cut up in the timeline: one of its parts was put back by hand. The others stay in it switched off.
        let bench = shoot(frame, [file("A"), file("B")], parts: [[EditStretch(start: 0, end: 60)], [EditStretch(start: 0, end: 10), EditStretch(start: 20, end: 24), EditStretch(start: 40, end: 60)]])
        func back(_ stretches: [EditStretch], byHand: Set<Int> = []) -> EditDecision {
            var decision = keep(1)
            (decision.shots, decision.byHand) = (stretches.map { .init(recording: 1, stretch: $0) }, byHand)
            return decision
        }
        let once = said([("One", 10, 12)]), knock = once + said([("a knock", 44, 45)], in: 1, from: 2)
        for (rhythm, before) in [(slow, ["0: 245-360"]), (shots, ["0: 0-245 off", "0: 245-360", "0: 360-1500 off"])] {
            check(before + ["1: 0-250 off", "1: 500-600 off", "1: 1000-1500 off"], once, keep(1), in: bench, by: rhythm, leaveCuts: true, "all three parts")
            check(before + ["1: 0-250 off", "1: 500-600", "1: 1000-1500 off"], once, back([EditStretch(start: 20, end: 24)]), in: bench, by: rhythm, leaveCuts: true, "the second of three is back")
            check(before + ["1: 0-250", "1: 500-600 off", "1: 1000-1500"], once, back([EditStretch(start: 0, end: 10), EditStretch(start: 40, end: 60)]), in: bench, by: rhythm, leaveCuts: true, "the first and the last")
            // A noise in it that somebody has taken out does not take its part apart.
            check(before + ["1: 0-250 off", "1: 500-600", "1: 1000-1500 off"], knock, back([EditStretch(start: 20, end: 24)], byHand: [2]), in: bench, by: rhythm, leaveCuts: true, "beside a noise that was taken out")
        }
        check(["0: 245-360", "1: 500-600"], once, back([EditStretch(start: 20, end: 24)]), in: bench, "without the cuts")
        var mute = half
        mute.recordings[0].isMute = true
        check(["0: 248-305", "0: 750-1000"], [], keep(), in: mute, "without sound")

        // The teaser is a copy of its lines and of nothing between them, and stands right before the first line of the video.
        func opening(_ ids: [Int]) -> [EditPiece] { EditPlanner.opening(one, phrases: three, decision: keep(3, opening: ids), rhythm: slow) }
        // A noise that somebody has taken out of the video is not in its teaser either, however long the pauses may be.
        let noisy = said([("One", 10, 12), ("a cough", 12.4, 12.9), ("Two", 13.3, 15)])
        for (byHand, wanted) in [([], ["0: 245-385"]), ([2], ["0: 245-310", "0: 327-385"])] as [(Set<Int>, [String])] {
            var decision = keep(1, 3, opening: [1, 3])
            decision.byHand = byHand
            var wide = slow
            (wide.pause, wide.ending) = (2, 0)
            let teaser = EditPlanner.opening(one, phrases: noisy, decision: decision, rhythm: wide), video = EditPlanner.pieces(one, phrases: noisy, decision: decision, rhythm: wide)
            expect(told(teaser) == wanted.map { $0 + " teaser" } && told(video) == wanted, "a noise in the teaser\(byHand.isEmpty ? "" : " that was taken out"): \(told(teaser)), in the video \(told(video))")
        }
        // A laugh between them that stays is heard in both, also when something else about its line was changed by hand.
        var laughs = keep(1, 2, 3, opening: [1, 3])
        laughs.byHand = [1, 2]
        var wide = slow
        (wide.pause, wide.ending) = (2, 0)
        let teaser = EditPlanner.opening(one, phrases: noisy, decision: laughs, rhythm: wide), video = EditPlanner.pieces(one, phrases: noisy, decision: laughs, rhythm: wide)
        expect(told(teaser) == ["0: 245-385 teaser"] && told(video) == ["0: 245-385"], "a laugh in the teaser: \(told(teaser)), in the video \(told(video))")
        expect(told(opening([1, 2])) == ["0: 245-360 teaser"] && told(opening([3, 1])) == ["0: 245-310 teaser", "0: 420-460 teaser"] && opening([]).isEmpty, "teasers: \(told(opening([1, 2]))) \(told(opening([3, 1])))")
        let joined = EditPlanner.joined(opening([1]), EditPlanner.pieces(one, phrases: three, decision: keep(3), rhythm: slow, leaveCuts: true))
        expect(told(joined) == ["0: 248-353 off", "0: 245-310 teaser", "0: 420-510"], "in its place: \(told(joined))")
    }

    // MARK: Words with a tone over them

    static func bleeping() {
        let shoot = shoot(RationalTime(100, 2500), [file("A", start: RationalTime(100, 1))])
        func check(_ wanted: [String], _ words: [(Double, Double)], in piece: Range<Int> = 0..<250, _ what: String, line: Int = #line) {
            var project = Self.project(shoot, [EditPiece(recording: 0, first: piece.lowerBound, end: piece.upperBound, phrases: [1])])
            project.bleep([0: words.map { EditStretch(start: $0.0, end: $0.1) }])
            expect(told(project.pieces) == wanted.map { "0: " + $0 }, "\(what): \(told(project.pieces))", line: line)
            expect(project.pieces.flatMap(\.phrases) == [1], "\(what): its line is counted \(project.pieces.flatMap(\.phrases).count) times", line: line)
        }
        check(["0-50", "50-60 tone", "60-125", "125-135 tone", "135-250"], [(5, 5.4), (2, 2.4)], "two words")
        check(["0-50", "50-85 tone", "85-250"], [(2, 2.4), (2.2, 2.9), (3, 3.4)], "words over and beside each other")
        check(["0-8 tone", "8-247", "247-250 tone"], [(-0.1, 0.3), (9.9, 10.3)], "at the edges")
        check(["0-13 tone", "13-237", "237-250 tone"], [(0.1, 0.5), (9.5, 9.9)], "no scraps at the edges")
        check(["50-100 tone"], [(1, 9)], in: 50..<100, "longer than the piece")
        check(["50-53 tone"], [(1, 2.2)], in: 50..<53, "a piece of three frames")
        // The tone lies a little wider than the word. When only that much is in the piece, the word itself is not.
        check(["0-250"], [(-0.4, 0.05), (9.95, 10.4), (20, 21)], "words beside the piece")

        // Each line goes with the part it begins in: the report names its place in the new project by that.
        var lines = Self.project(shoot, [EditPiece(recording: 0, first: 0, end: 250, phrases: [4, 5, 6, 7], begins: [3, 55, 60, 200])])
        lines.bleep([0: [EditStretch(start: 2, end: 2.4)]])
        expect(told(lines.pieces) == ["0: 0-50", "0: 50-60 tone", "0: 60-250"] && lines.pieces.map(\.phrases) == [[4], [5], [6, 7]] && lines.pieces.map(\.begins) == [[3], [55], [60, 200]], "lines: \(lines.pieces)")

        // Everything that hangs on a piece moves along: its sound, its name, its marks and captions.
        var project = Self.project(shoot, [EditPiece(recording: 0, first: 500, end: 600, phrases: [2], isOpening: true), EditPiece(recording: 0, first: 0, end: 250, phrases: [1]), EditPiece(recording: 0, first: 500, end: 600, isOn: false, phrases: [2])])
        project.sounds = [0: .init(volume: 2, loudness: 30), 1: .init(volume: -3, loudness: 40), 2: .init(volume: 5)]
        project.titles = [2: "CUT · Two"]
        project.marks = [.init(piece: 1, frame: 0, text: "first"), .init(piece: 1, frame: 55, text: "under the tone"), .init(piece: 2, frame: 599, text: "last")]
        project.captions = [EditCaption(piece: 0, first: 510, end: 540, text: "\"A\""), EditCaption(piece: 1, first: 40, end: 130, text: "\"B\""), EditCaption(piece: 1, first: 130, end: 160, text: "\"C\""), EditCaption(piece: 2, first: 560, end: 590, text: "\"D\"")]
        project.tone = .init(name: "Bleep", file: URL(fileURLWithPath: "/tmp/Bleep.wav"), seconds: 0.2, channels: 1, rate: 48000, start: 0)
        let word = EditStretch(start: 21, end: 21.5)
        project.bleep([0: [word], 1: [EditStretch(start: 2, end: 2.4), EditStretch(start: 5, end: 5.4)], 2: [word]])
        expect(told(project.pieces) == ["0: 500-525 teaser", "0: 525-538 teaser tone", "0: 538-600 teaser", "0: 0-50", "0: 50-60 tone", "0: 60-125", "0: 125-135 tone", "0: 135-250", "0: 500-525 off", "0: 525-538 off tone", "0: 538-600 off"], "\(told(project.pieces))")
        expect((0..<11).map { project.sounds[$0]?.volume } == [2, 2, 2, -3, -3, -3, -3, -3, 5, 5, 5] && project.titles == [8: "CUT · Two", 9: "CUT · Two", 10: "CUT · Two"], "sounds and names")
        expect(project.marks.map(\.piece) == [3, 4, 10] && project.captions.map(\.piece) == [0, 3, 6, 10], "marks \(project.marks.map(\.piece)), captions \(project.captions.map(\.piece))")
        // In the file: silence on the clip, and the tone over all of it. One that is too short for that is laid down again.
        let clips = file(of: project).clips
        guard clips.count == 11 else { return expect(false, "\(clips.count) clips") }
        for (index, clip) in clips.enumerated() {
            let tones = clip.element.elements(forName: "asset-clip"), isBleeped = [1, 4, 6, 9].contains(index)
            expect(tones.isEmpty != isBleeped && (clip.element.elements(forName: "adjust-volume").first?["amount"] == "-96dB") == isBleeped, "clip \(index): \(tones.count) tones")
            guard isBleeped else { continue }
            // The rest of its settings stays, for whoever wants the word back.
            expect(clip.element.elements(forName: "audio-channel-source").map { $0.all("*").map { $0["amount"] } } == (index == 9 ? [] : [[index == 1 ? "30" : "40"]]), "clip \(index): what else is set on a silent clip")
            expect(tones.count == (clip.frames + 4) / 5 && tones.allSatisfy { ($0["enabled"] == "0") == (index == 9) }, "\(tones.count) tones for \(clip.frames) frames")
            let long = tones.reduce(0) { $0 + ((ProjectFile.time($1["duration"])?.seconds ?? 0) * 25).rounded() }
            expect(Int(long) == clip.frames, "tones of \(long) frames for \(clip.frames)")
        }
        let last = clips[10].element
        expect(clips[3].element.elements(forName: "title").count == 1 && last.elements(forName: "title").first?["enabled"] == "0" && last.elements(forName: "marker").first?["value"] == "last", "captions and marks are where they were")
    }

    // MARK: The teaser

    static func teasers() {
        let shoot = shoot(RationalTime(100, 3000), [file("A"), file("B", seconds: 10)])
        func teaser(_ first: Int, _ end: Int, of recording: Int = 0) -> EditPiece { EditPiece(recording: recording, first: first, end: end, phrases: [], isOpening: true) }
        func piece(_ first: Int, _ end: Int, isOn: Bool = true) -> EditPiece { EditPiece(recording: 0, first: first, end: end, isOn: isOn, phrases: []) }
        // Half of a dissolve is made of what the files hold beyond the cut. Where there is not enough it is shorter, or none.
        for (pieces, wanted, found, what) in [
            ([teaser(300, 400), piece(600, 900)], 22, 22, "as long as wanted"), ([teaser(300, 400), piece(4, 900)], 22, 8, "little before the beginning"), ([teaser(300, 400), piece(2, 900)], 22, 0, "too little"), ([teaser(300, 400), piece(0, 900)], 22, 0, "nothing"),
            ([teaser(200, 295, of: 1), piece(60, 900)], 22, 10, "little after the teaser"), ([teaser(200, 300, of: 1), piece(60, 900)], 22, 0, "nothing after the teaser"), ([teaser(300, 310), piece(600, 900)], 22, 10, "a short teaser"),
            ([teaser(300, 400), piece(600, 608)], 22, 8, "a short beginning"), ([teaser(300, 304), piece(600, 900)], 22, 0, "a teaser of four frames"), ([teaser(300, 400), piece(600, 900)], 23, 22, "an odd number"), ([teaser(300, 400), piece(600, 900)], 5, 0, "too short to see"),
            ([piece(600, 900)], 22, 0, "no teaser"), ([teaser(300, 400)], 22, 0, "nothing but a teaser"), ([teaser(300, 400), piece(600, 900, isOn: false)], 22, 0, "nothing to dissolve into"),
        ] {
            var project = Self.project(shoot, pieces)
            expect(project.longestDissolve(wanted) == found, "\(what): \(project.longestDissolve(wanted))")
            // Asked for all the same, the file has no more than there can be.
            project.dissolve = wanted
            expect(file(of: project).all("//sequence/spine/transition").count == (found > 0 ? 1 : 0), "\(what), in the file")
        }

        // The editor's own card, over a teaser of two clips. It lasts as long as both and fades out with them.
        var lamps = project(shoot, [piece(30, 60, isOn: false), teaser(300, 400), teaser(450, 500), piece(600, 900)])
        lamps.dissolve = 22
        lamps.card = .init(name: "Coming up", file: URL(fileURLWithPath: "/tmp/coming up.png"), width: 1000, height: 300, position: "0 -20")
        var written = file(of: lamps), cover = written.all("//asset-clip/spine")
        expect(cover.count == 1 && written.clips[1].element.elements(forName: "spine").count == 1 && cover[0]["lane"] == "1", "one card, on the first clip of the teaser")
        if let video = cover.first?.elements(forName: "video").first, let fade = cover.first?.elements(forName: "transition").first {
            expect(video["duration"] == "5s" && video["start"] == "3600s" && video.elements(forName: "adjust-transform").first?["position"] == "0 -20", "the card: \(video.xmlString)")
            expect(fade["offset"] == "64/15s" && fade["duration"] == "11/15s" && fade.elements(forName: "filter-audio").isEmpty, "its dissolve: \(fade.xmlString)")
        } else { expect(false, "there is no card with a dissolve") }
        expect(written.all("//sequence/spine/transition").count == 1 && written.all("//asset-clip/filter-video").count == 2, "one dissolve, and both clips of the teaser in black and white")
        func effect(_ project: EditProject) -> [String] { file(of: project).all("//asset-clip/filter-video").first?.elements(forName: "param").map { "\($0["name"] ?? "-") \($0["value"] ?? "-")" } ?? [] }
        let usual = effect(lamps)
        lamps.shoot.color = 0x091209
        expect(usual == ["Control Range 0 (SDR)", "Saturation -100"] && effect(lamps) == ["Saturation -100"], "in the range of the project: \(usual), in HDR \(effect(lamps))")
        // Without a card it is a title at the top, in a storyline and so without a lane. Captions of the teaser lie under it.
        lamps.card = nil
        lamps.captions = [EditCaption(piece: 1, first: 310, end: 340, text: "\"One\"")]
        written = file(of: lamps)
        cover = written.all("//asset-clip/spine")
        let title = cover.first?.elements(forName: "title").first
        expect(cover.first?["lane"] == "2" && title?["lane"] == nil && title?["offset"] == "0s" && title?["duration"] == "5s" && title?.elements(forName: "text").first?.stringValue?.contains("COMING UP...") == true, "the title: \(title?.xmlString ?? "none")")
        expect(title?.elements(forName: "adjust-transform").count == 1 && (title?.children?.last as? XMLElement)?["scale"] == "1.33 1.33" && (title?.children?.last as? XMLElement)?["position"] == "0 95", "larger, and in the middle at the top")
        expect(written.all("//title").count == 2 && written.all("//title[@lane='1']").count == 1 && written.all("//effect[contains(@uid, 'Titles')]").count == 1, "and one caption")
        lamps.look = CaptionStyle(size: 200)
        let sizes = file(of: lamps).all("//text-style-def/text-style").map { $0["fontSize"] }
        expect(sizes == ["154.167", "308.333"], "a title of the same size beside large captions, or it would reach over the edge: \(sizes)")
        // In an upright frame the words are fitted between its sides (`CaptionStyle.share`), and a card keeps its distance from them.
        var tall = lamps
        (tall.shoot.width, tall.shoot.height, tall.look) = (1080, 1920, CaptionStyle())
        written = file(of: tall)
        let looks = written.all("//text-style-def/text-style").map { "\($0["fontSize"] ?? "?") \($0["strokeWidth"] ?? "?")" }
        let sides = written.all("//title/param").filter { ["Left Margin", "Right Margin", "Bottom Margin"].contains($0["name"] ?? "") }.map { $0["value"] ?? "?" }
        expect(looks == ["86.7188 -10.3125", "86.7188 -10.3125"] && sides == ["-544.219", "544.219", "-992", "-544.219", "544.219", "-992"], "upright: \(looks), between \(sides)")
        tall.card = EditProject.Card(name: "coming up", file: URL(fileURLWithPath: "/tmp/coming up.png"), width: 3840, height: 2160)
        tall.card?.position = "-42.8 40.9"
        expect(file(of: tall).all("//adjust-transform").map { $0["position"] } == ["-13.5422 40.9"], "a card in an upright frame: \(file(of: tall).all("//adjust-transform").map { $0["position"] ?? "?" })")
        // Neither card nor title: the teaser alone, and nothing in the file that points to a title.
        (lamps.captions, lamps.hasTitle) = ([], false)
        written = file(of: lamps)
        expect(written.all("//title").isEmpty && written.all("//asset-clip/spine").isEmpty && written.all("//effect").count == 3, "without the title")
        // A tone near its end can leave the last clip of the teaser shorter than the dissolve was to be.
        lamps.tone = .init(name: "Bleep", file: URL(fileURLWithPath: "/tmp/Bleep.wav"), seconds: 10, channels: 1, rate: 48000)
        lamps.bleep([2: [EditStretch(start: 15.5, end: 16.4)]])
        expect(told(lamps.pieces)[2...4] == ["0: 450-465 teaser", "0: 465-492 teaser tone", "0: 492-500 teaser"] && file(of: lamps).all("//sequence/spine/transition").first?["duration"] == "4/15s", "after a tone: \(told(lamps.pieces))")
    }

    // MARK: Captions to be read over

    /// The same words in the teaser and in their place are asked about once. A teaser that ends in the middle of the sentence has a caption
    /// with fewer words, and must not get the ones nobody says there.
    static func asking() {
        let shoot = shoot(RationalTime(100, 2500), [file("A")])
        var project = project(shoot, [EditPiece(recording: 0, first: 100, end: 150, phrases: [1], isOpening: true), EditPiece(recording: 0, first: 100, end: 250, phrases: [1, 2]), EditPiece(recording: 0, first: 300, end: 360, phrases: [3])])
        func caption(_ piece: Int, _ first: Int, _ text: String) -> EditCaption { EditCaption(piece: piece, first: first, end: first + 40, text: "\"\(text)\"") }
        func asked(_ captions: [EditCaption]) -> (texts: [String], places: [Int]) {
            project.captions = captions
            let (lines, places) = AIEdit.asked(project)
            return (lines.map(\.text), places)
        }
        var (texts, places) = asked([caption(0, 102, "I would not touch the f**k"), caption(1, 102, "I would not touch the fuck"), caption(2, 305, "Mine")])
        expect(texts == ["I would not touch the fuck", "Mine"] && places == [0, 0, 1], "asked about once, without the stars: \(texts) \(places)")
        (texts, places) = asked([caption(0, 102, "Can you pass me"), caption(1, 102, "Can you pass me\nthe cable over there?"), caption(1, 200, "Can you pass me")])
        expect(texts == ["Can you pass me\nthe cable over there?", "Can you pass me", "Can you pass me"] && places == [2, 0, 1], "one that ends sooner in the teaser: \(texts) \(places)")
    }

    // MARK: Marks where something went

    /// What is not in the timeline any more leaves a mark at the beginning of what comes after it: a line that was said only once, and
    /// shots in which nobody speaks. The report names the same ones, at the same places.
    static func marking() {
        typealias Clip = (name: String, seconds: Double, lines: [(text: String, start: Double, end: Double)])
        /// The marks of a cut in which every line stays but those of `once`: "65: Cut: …", with the frame of the new project.
        func check(_ wanted: [String], _ clips: [Clip], once: [[Int]: String] = [:], opening: [Int] = [], leaveCuts: Bool = false, _ what: String, line: Int = #line) {
            let shoot = shoot(RationalTime(100, 2500), clips.map { file($0.name, seconds: $0.seconds) })
            var phrases = [EditPhrase](), decision = EditDecision()
            for (index, clip) in clips.enumerated() { phrases += said(clip.lines, in: index, from: phrases.count + 1, until: clip.seconds) }
            decision.keep = Set(phrases.filter { !$0.isSilent }.map(\.id)).subtracting(once.keys.joined())
            (decision.opening, decision.once) = (opening, once.sorted { $0.key[0] < $1.key[0] }.map { .init(ids: $0.key, why: $0.value) })
            let rhythm = EditRhythm(pause: 1, lead: 0.2, tail: 0.4, glimpse: 0, shortest: 0.4, ending: 0)
            let pieces = EditPlanner.joined(EditPlanner.opening(shoot, phrases: phrases, decision: decision, rhythm: rhythm), EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: rhythm, leaveCuts: leaveCuts))
            var project = Self.project(shoot, pieces)
            AIEdit.label(&project, phrases: phrases, decision: decision)
            let marks = file(of: project, line: line).clips.flatMap { clip in
                clip.element.elements(forName: "marker").map { "\(clip.offset - clip.start + Int(((ProjectFile.time($0["start"])?.seconds ?? 0) * 25).rounded())): \($0["value"] ?? "-")" }
            }
            expect(marks == wanted, "\(what): \(marks)", line: line)
            // The report has the same shots in its list. Of a long row a mark names the first twenty.
            let report = EditReport(project: "Lamps", name: "Lamps", event: "Desk", style: .tech, mind: "Claude", shoot: shoot, phrases: phrases, decision: decision, pieces: pieces, leaveCuts: leaveCuts).text
            let listed = report.components(separatedBy: "\nSHOTS IN WHICH NOBODY SPEAKS").dropFirst().first?.components(separatedBy: "\n\n")[0].components(separatedBy: "\n").dropFirst().filter { $0.hasSuffix(" long") }.map { $0.trimmingCharacters(in: .whitespaces).components(separatedBy: "  ").last! } ?? []
            let named = marks.compactMap { $0.components(separatedBy: "in which nobody speaks – ").dropFirst().first }.flatMap { $0.components(separatedBy: "; ").filter { $0.hasSuffix(" long") } }
            expect(leaveCuts ? named.isEmpty : named == Array(listed.prefix(20)), "\(what): the report names \(listed), the marks \(named)", line: line)
            // So it has the lines, each where its mark is, with the second of the clip in which it begins.
            for cut in decision.once {
                let said = phrases.filter { cut.ids.contains($0.id) && !$0.isSilent }, words = said.map(\.text).joined(separator: " ")
                let mark = marks.first { $0.hasSuffix(cut.why.isEmpty ? "“\(words)”" : cut.why) }.flatMap { Int($0.prefix { $0 != ":" }) } ?? -1
                let entry = "\n  \(EditReport.clock(Double(mark) / 25))  “\(words)”\(cut.why.isEmpty ? "" : "\n        \(cut.why)") (\(clips[said[0].recording].name) \(EditReport.clock(said[0].stretch.start)))\n"
                expect(mark >= 0 && report.contains(entry), "\(what): the mark at \(mark), but not \(entry) in \(report)", line: line)
            }
        }
        // A line of two seconds makes a piece of 65 frames.
        let one = ("A", 10.0, [("One", 1.0, 3.0)]) as Clip, two = ("E", 10.0, [("Two", 5.0, 7.0)]) as Clip, bench = ("bench", 20.0, []) as Clip, hands = ("hands", 7.0, [("a knock", 3.0, 4.0)]) as Clip, scrap = ("scrap", 0.5, []) as Clip
        check([], [one, two], "nothing went")
        check(["65: Cut: a shot in which nobody speaks – bench, 0:20 long"], [one, bench, two], "one shot")
        check(["65: Cut: 2 shots in which nobody speaks – bench, 0:20 long; hands, 0:07 long"], [one, bench, scrap, hands, two], "two in a row, and a scrap nobody looks for")
        check(["0: Cut: a shot in which nobody speaks – bench, 0:20 long", "65: Cut: a shot in which nobody speaks – hands, 0:07 long"], [bench, one, hands, two], "at the beginning and in the middle")
        check(["65: Cut: a shot in which nobody speaks – bench, 0:20 long"], [bench, one, two], opening: [2], "at the beginning, after a teaser")
        check(["129: Cut: 2 shots in which nobody speaks – bench, 0:20 long; hands, 0:07 long"], [one, two, bench, hands], "at the end")
        // Lines that went at the same place have marks of their own, in the order in which it was shot, each on a frame of its own.
        let gone = ("A", 10.0, [("One", 1.0, 3.0), ("Gone", 6.0, 8.0)]) as Clip, late = ("E", 10.0, [("Late", 1.0, 2.0), ("Two", 5.0, 7.0)]) as Clip
        check(["65: Cut: “Gone” – said better later", "66: Cut: a shot in which nobody speaks – bench, 0:20 long", "67: Cut: “Late”"], [gone, bench, late], once: [[2]: "said better later", [3]: ""], "beside lines that went")
        check(["62: Cut: “Gone” – no", "63: Cut: a shot in which nobody speaks – bench, 0:20 long", "64: Cut: “Two” – no"], [gone, bench, two], once: [[2]: "no", [3]: "no"], "at the end, beside lines that went")
        // One that was cut up in the timeline, and a part of it was put back: each of the others is named where it was, with its own length.
        // Of parts that follow each other only the first place is named.
        func parted(_ back: [EditStretch], leaveCuts: Bool = false) -> (marks: [String], report: String) {
            var shoot = shoot(RationalTime(100, 2500), [file("A", seconds: 10), file("bench", seconds: 60)], parts: [[], [(0, 10), (12, 20), (30, 34), (40, 60)].map { EditStretch(start: $0, end: $1) }]), decision = EditDecision()
            shoot.recordings[0].parts = [EditStretch(start: 0, end: 10)]
            let phrases = said([("One", 1, 3)], until: 10), rhythm = EditRhythm(pause: 1, lead: 0.2, tail: 0.4, glimpse: 0, shortest: 0.4, ending: 0)
            (decision.keep, decision.shots) = ([1], back.map { .init(recording: 1, stretch: $0) })
            let pieces = EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: rhythm, leaveCuts: leaveCuts)
            var project = Self.project(shoot, pieces)
            AIEdit.label(&project, phrases: phrases, decision: decision)
            let text = EditReport(project: "Lamps", name: "Lamps", event: "Desk", style: .tech, mind: "Claude", shoot: shoot, phrases: phrases, decision: decision, pieces: pieces, leaveCuts: leaveCuts).text
            return (project.marks.map { "\($0.piece) \($0.frame): \($0.text)" }, text.components(separatedBy: "\nSHOTS IN WHICH").dropFirst().first?.components(separatedBy: "\n\n")[0].components(separatedBy: "\n").dropFirst().joined(separator: "\n") ?? "")
        }
        // The first clip makes a piece of 65 frames, 2.6 s.
        var (marks, report) = parted([])
        expect(marks == ["0 84: Cut: a shot in which nobody speaks – bench, 0:42 long"] && report == "  0:02  bench, 0:42 long", "all of it went: \(marks) \(report)")
        (marks, report) = parted([EditStretch(start: 30, end: 34)])
        expect(marks == ["1 750: Cut: a shot in which nobody speaks – bench 0:00, 0:18 long", "1 849: Cut: a shot in which nobody speaks – bench 0:40, 0:20 long"] && report == "  0:02  bench 0:00, 0:18 long\n  0:06  bench 0:40, 0:20 long", "the third of four is back: \(marks) \(report)")
        (marks, report) = parted([(0, 10), (12, 20), (30, 34), (40, 60)].map { EditStretch(start: $0, end: $1) })
        expect(marks.isEmpty && report.isEmpty, "all of it is back: \(marks) \(report)")
        (marks, report) = parted([EditStretch(start: 30, end: 34)], leaveCuts: true)
        expect(marks.isEmpty && report == "  0:02  bench 0:00, 0:18 long\n  0:24  bench 0:40, 0:20 long", "with the others there, switched off: \(marks) \(report)")
        // A whole afternoon without a word is one mark, and not one that takes all evening to read.
        let shots = (1...23).map { ("shot \($0)", 5.0, []) as Clip }
        check(["65: Cut: 23 shots in which nobody speaks – \((1...20).map { "shot \($0), 0:05 long; " }.joined())and 3 more"], [one] + shots + [two], "23 in a row")
        // A cut can begin with a noise, seconds before its first line. It is about the line.
        let cough = ("A", 30.0, [("One", 1.0, 3.0), ("a cough", 8.0, 9.0), ("Gone", 14.0, 16.0), ("Far", 16.4, 19.0), ("Two", 25.0, 27.0)]) as Clip
        check(["65: Cut: “Gone Far” – no"], [cough], once: [[2, 3, 4]: "no"], "after a noise")
        // A scrap can be over within the frame in which the line after it begins. It was before that line all the same.
        for start in [4.99, 5] { check(["65: Cut: “Uh” – no"], [("A", 10, [("One", 1, 3), ("Uh", start, 5.03), ("Two", 5.03, 7)])], once: [[2]: "no"], "a scrap from \(start) s, right before a line") }
        // Left in the timeline they are there themselves, and a line has its reason on it, right where it begins: the clip can hold
        // several.
        check(["252: a side story"], [("A", 10, [("One", 0.2, 9.8)]), ("E", 10, [("Late", 0.2, 9.8)]), bench], once: [[2]: "a side story"], leaveCuts: true, "with the cuts left in")
        check(["67: a side story", "127: no"], [cough], once: [[2, 3]: "a side story", [4]: "no"], leaveCuts: true, "two lines on one clip, after a noise")
    }

    // MARK: The file

    /// Names nobody would think of. Some have characters in them that are not allowed in such a file at all.
    static let names = ["Desk & lamp", "<Take 2>", "It's \"fine\"", "Küche – Überblick", "🎬 café 日本", "two\nlines", "carriage\rreturn", "tab\there", String(repeating: "very long ", count: 60), "100% #1", " leading and trailing ", "bell\u{7} null\u{FFFF}", "a]]>b", ""]
    /// How they come out: as they were, but for line breaks and tabs, which become spaces, and what cannot be written.
    static func clean(_ name: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            if ["\n", "\r", "\t"].contains(scalar) { out.append(" ") } else if scalar.value >= 32, scalar.value != 0xFFFF { out.append(scalar) }
        }
        return String(out)
    }

    static func writing() {
        for name in names {
            var shoot = shoot(RationalTime(100, 2500), [file(name)])
            shoot.recordings[0].settings = [(0, EditSetting(role: name))]
            var project = Self.project(shoot, [EditPiece(recording: 0, first: 0, end: 100, phrases: []), EditPiece(recording: 0, first: 200, end: 300, phrases: [])])
            (project.name, project.event, project.titles, project.marks) = (name, name, [1: name], [.init(piece: 0, frame: 10, text: name)])
            project.captions = [EditCaption(piece: 0, first: 10, end: 50, text: name)]
            let path = "/Volumes/Größe & Co/x\(name)/a'b \"c\" #1 50%.mov", wanted = clean(name)
            project.files = [URL(fileURLWithPath: path)]
            let written = file(of: project)
            for (what, found) in [("project", written.all("//project").first?["name"]), ("event", written.all("//event").first?["name"]), ("file", written.all("//asset").first?["name"]), ("clip", written.all("//spine/asset-clip").first?["name"]),
                                  ("named clip", written.all("//spine/asset-clip").last?["name"]), ("mark", written.all("//marker").first?["value"]), ("caption", written.all("//title/text/text-style").first?.stringValue)] {
                expect(found == wanted, "the \(what) “\(wanted.prefix(40))” is “\(found?.prefix(40) ?? "nothing")”")
            }
            // A clip always has a role.
            expect(written.all("//spine/asset-clip").first?["audioRole"] == (name.isEmpty ? "dialogue" : wanted), "the role “\(wanted.prefix(40))”")
            let source = written.all("//media-rep").first?["src"]
            expect(source.flatMap { URL(string: $0)?.path } == path, "the path \(path.prefix(80)) is \(source?.prefix(80) ?? "nothing")")
        }

        // How the clips were set. A piece over a cut between two that were set differently is cut there again, unless a balance has
        // made that difference go away.
        let moved = MixPlacement(x: 12.5, y: -3, width: 1.4, height: 1.4)
        var shoot = taken([clip("A", 0, 10) { ($0.volume, $0.role, $0.audioOnly) = (-3.004, "Müller", true) }, clip("A", 10, 10) { ($0.loudness, $0.loudnessAmount, $0.placement, $0.fit, $0.channels) = (true, 30, moved, .fill, [[1], [2]]); $0.roles = ("dialogue.Boom & co", "B-Roll") }, clip("A", 20, 10) { ($0.volume, $0.loudness, $0.loudnessAmount, $0.channels) = (-96, true, 30, [[2]]) }])
        var project = Self.project(shoot, [EditPiece(recording: 0, first: 240, end: 360, phrases: [1]), EditPiece(recording: 1, first: 600, end: 900, phrases: [])])
        project.captions = [EditCaption(piece: 0, first: 310, end: 340, text: "\"One\"")]
        /// "240+60 -3dB Müller": where in its file a clip begins, its frames, and everything that is set.
        func check(_ wanted: [String], _ what: String, line: Int = #line) {
            let found = file(of: project, line: line).clips.map { clip -> String in
                var words = ["\(clip.start)+\(clip.frames)"]
                if clip.element.elements(forName: "adjust-blend").first?["amount"] == "0" { words.append("unseen") }
                if let volume = clip.element.elements(forName: "adjust-volume").first { words.append(volume["amount"] ?? "-") }
                if let fit = clip.element.elements(forName: "adjust-conform").first { words.append(fit["type"] ?? "-") }
                if let place = clip.element.elements(forName: "adjust-transform").first { words.append("at \(place["position"] ?? "-") x \(place["scale"] ?? "-")") }
                for source in clip.element.elements(forName: "audio-channel-source") { words.append("[\(source["srcCh"] ?? "-"):" + source.all("*").map { " " + ($0["amount"] ?? "-") }.joined() + "]") }
                return (words + ["audioRole", "videoRole"].compactMap { clip.element[$0] }).joined(separator: " ")
            }
            expect(found == wanted, "\(what): \(found)", line: line)
        }
        check(["240+60 unseen -3dB Müller", "300+60 fill at 12.5 -3 x 1.4 1.4 [1: 30] [2: 30] dialogue.Boom & co B-Roll", "600+300 -96dB [2: 30] dialogue"], "as they were set")
        expect(file(of: project).clips[1].element.elements(forName: "title").count == 1, "the caption is on the part it begins in")
        project.sounds = [0: .init(volume: 6.1, loudness: 45, uniformity: 100)]
        // The volume is on the clip, where the inspector and the balance commands look for it, and on no channel.
        check(["240+60 unseen 6.1dB [1, 2: 45] Müller", "300+60 6.1dB fill at 12.5 -3 x 1.4 1.4 [1: 45] [2: 45] dialogue.Boom & co B-Roll", "600+300 -96dB [2: 30] dialogue"], "balanced")
        shoot = taken([clip("A", 0, 10) { $0.volume = -3 }, clip("A", 10, 10) { $0.volume = 5 }])
        project = Self.project(shoot, [EditPiece(recording: 0, first: 240, end: 360, phrases: []), EditPiece(recording: 0, first: 200, end: 302, phrases: [])])
        check(["240+60 -3dB dialogue", "300+60 5dB dialogue", "200+102 -3dB dialogue"], "no clip of two frames")
        project.sounds = [0: .init(volume: 0, loudness: 20), 1: .init(volume: -0.001)]
        check(["240+120 [1, 2: 20] dialogue", "200+102 dialogue"], "one clip again after a balance")
        // No cut goes through a tone because the sound was set differently from there on. What is set is that of its beginning.
        shoot = taken([clip("A", 0, 10) { ($0.loudness, $0.loudnessAmount, $0.voiceIsolation, $0.isolationAmount) = (true, 30, true, 40) }, clip("A", 10, 10) { ($0.volume, $0.channels) = (5, [[2]]) }])
        project = Self.project(shoot, [EditPiece(recording: 0, first: 240, end: 360, phrases: [], isBleeped: true)])
        project.tone = .init(name: "Bleep", file: URL(fileURLWithPath: "/tmp/Bleep.wav"), seconds: 9, channels: 1, rate: 48000, start: 0)
        check(["240+120 -96dB [1, 2: 30 40] dialogue"], "one clip under a tone")
        project.sounds = [0: .init(volume: 2, loudness: 45, isolation: 60)]
        check(["240+120 -96dB [1, 2: 45 60] dialogue"], "one clip under a tone, balanced")

        // Files of other kinds. A picture has to have a frame rate, or Final Cut refuses the whole project.
        shoot = Self.shoot(RationalTime(100, 2500), [
            file("Sound only", frame: nil) { $0.hasVideo = false }, file("No rate", frame: nil) { ($0.width, $0.height) = (1080, 1920) }, file("Own name") { $0.format = "FFVideoFormat1080p30" }, file("Interlaced", frame: RationalTime(1001, 60000)) { $0.format = "FFVideoFormat1080i5994" },
            file("Drop frame", frame: RationalTime(1001, 30000)) { ($0.dropsFrames, $0.color) = (true, 0x091209) }, file("Two pictures", frame: RationalTime(100, 2500)) { ($0.videoSources, $0.auxiliary, $0.color) = (2, 33, 0x010101) }, file("Silent") { ($0.hasAudio, $0.color) = (false, 0) },
        ])
        shoot.color = 0x091009
        project = Self.project(shoot, shoot.recordings.indices.map { EditPiece(recording: $0, first: 0, end: 100, phrases: []) })
        let written = file(of: project), clips = written.clips.map(\.element), formats = written.all("//asset").map { written.resource($0["format"]) }
        let rates = clips.map { $0.elements(forName: "conform-rate").first?["srcFrameRate"] }
        expect(rates == [nil, nil, "30", "29.97", "29.97", nil, "30"], "their rates: \(rates)")
        expect(formats.map { $0?["frameDuration"] } == [nil, "100/2500s", "100/3000s", "2002/60000s", "1001/30000s", "100/2500s", "100/3000s"] && formats[2]?["name"] == "FFVideoFormat1080p30", "their formats: \(formats.map { $0?.xmlString ?? "-" })")
        // Nothing is said of a color nobody knows. A clip of it counts as of the project's.
        func colors(_ formats: [XMLElement?]) -> [String] { formats.map { String(($0?["colorSpace"] ?? "-").prefix { $0 != " " }) } }
        let shown = clips.map { written.resource($0["format"] ?? written.all("//sequence").first?["format"]) }
        expect(colors(formats) == ["-", "-", "-", "-", "9-18-9", "1-1-1", "-"] && colors(shown) == ["9-16-9", "9-16-9", "9-16-9", "9-16-9", "9-18-9", "1-1-1", "9-16-9"], "their colors: \(colors(formats)), in the clips \(colors(shown))")
        expect(clips.map { $0["tcFormat"] } == [nil, "NDF", "NDF", "NDF", "DF", "NDF", "NDF"] && clips.map { $0["audioRole"] != nil } == [true, true, true, true, true, true, false], "their clocks and roles")
        let double = written.all("//asset[@name='Two pictures']").first
        expect(double?["auxVideoFlags"] == "33" && double?["videoSources"] == "2", "a second picture is handed back as it is")

        // Marks that all want the same place, and more of them than there is room for. Final Cut also leaves one out that stands where
        // an earlier one would be if the clip's own clock were the timeline's: 5 frames on, in the first clip.
        project = Self.project(Self.shoot(RationalTime(100, 2500), [file("A")]), [EditPiece(recording: 0, first: 5, end: 105, phrases: []), EditPiece(recording: 0, first: 200, end: 203, phrases: [])])
        project.marks = [("a", 0, 5), ("b", 0, 5), ("c", 0, 10), ("d", 0, 500), ("1", 1, 200), ("2", 1, 200), ("3", 1, 200), ("4", 1, 200)].map { .init(piece: $0.1, frame: $0.2, text: $0.0) }
        let marks = file(of: project).clips.map { clip in clip.element.elements(forName: "marker").map { "\($0["value"] ?? "-") \(Int(((ProjectFile.time($0["start"])?.seconds ?? 0) * 25).rounded()))" } }
        expect(marks == [["a 5", "b 6", "c 12", "d 104"], ["1 200", "2 201", "3 / 4 202"]], "marks: \(marks)")

        // How Final Cut takes the file in: into the library it names, the footage left where it is, and without a window for every warning.
        let options = file(of: project).all("/fcpxml/import-options/option").map { "\($0["key"] ?? "-"): \($0["value"] ?? "-")" }
        expect(options == ["library location: \(project.library.absoluteString)", "copy assets: 0", "suppress warnings: 1"], "how it is taken in: \(options)")
    }

    /// How often a font is looked up meanwhile.
    static func lookups(_ work: () -> Void) -> Int {
        typealias Lookup = @convention(c) (AnyObject, Selector, NSString, CGFloat) -> NSFont?
        guard let method = class_getClassMethod(NSFont.self, NSSelectorFromString("fontWithName:size:")) else { return -1 }
        let usual = method_getImplementation(method), selector = method_getName(method)
        var count = 0
        let counted: @convention(block) (AnyObject, NSString, CGFloat) -> NSFont? = { kind, name, size in count += 1; return unsafeBitCast(usual, to: Lookup.self)(kind, selector, name, size) }
        method_setImplementation(method, imp_implementationWithBlock(counted))
        defer { method_setImplementation(method, usual) }
        work()
        return count
    }

    /// Three hours of talk, with 8,000 captions. Only the main thread can look up fonts, and writing the file holds it up meanwhile.
    static func many() {
        func long(_ pieces: Int, captions: Int) -> EditProject {
            let shoot = shoot(RationalTime(100, 3000), [file("A", seconds: Double(pieces) * 4)])
            var project = Self.project(shoot, (0..<pieces).map { EditPiece(recording: 0, first: $0 * 120, end: $0 * 120 + 90, phrases: [], isOpening: $0 == 0) })
            project.captions = (0..<captions).map { number in EditCaption(piece: number * pieces / captions, first: number * pieces / captions * 120 + number % 3 * 30, end: number * pieces / captions * 120 + number % 3 * 30 + 25, text: "\"Line \(number)\"") }
            return project
        }
        let few = lookups { _ = long(10, captions: 1).document() }, some = lookups { _ = long(10, captions: 25).document() }
        expect(few > 0 && some == few, "the font is looked up \(few) times for one caption, \(some) times for 25")
        // Measured against looking for something through all of the text once: that is what must not be done for every piece, and nothing
        // like it for every caption either. It takes a fifth of that. The best of three, because the Mac can be busy with something else.
        let project = long(3_000, captions: 8_000), clock = ContinuousClock()
        var text = "", took = Duration.seconds(60)
        for _ in 0..<3 { took = min(took, clock.measure { text = project.document() }) }
        let search = clock.measure { expect(!text.contains("nowhere to be found"), "") }
        expect(text.components(separatedBy: "<title ").count > 8_000 && took < search, "8,000 captions take \(took), looking through their text once \(search)")
    }

    // MARK: What is laid over a cut

    /// A picture file in one color. With `clear` its left half can be seen through.
    static func picture(_ file: URL, clear: Bool, type: String = "public.png") throws {
        let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: clear ? 100 : 0, y: 0, width: 200, height: 100))
        guard let target = CGImageDestinationCreateWithURL(file as CFURL, type as CFString, 1, nil), let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Settings that are written down nowhere. Those of a suite would stay behind in the Preferences folder, even in a home that is
    /// only there for the check.
    final class Settings: UserDefaults {
        var own = [String: String]()
        override func string(forKey key: String) -> String? { own[key] }
    }

    static func dressing() throws {
        let files = FileManager.default, library = room.appendingPathComponent("Lamps.fcpbundle", isDirectory: true), elsewhere = room.appendingPathComponent("Pictures & sounds", isDirectory: true)
        let media = ["Day 1", "Day 2"].map { library.appendingPathComponent("\($0)/Original Media", isDirectory: true) }
        for folder in media + [elsewhere] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        for folder in media { try Data("db".utf8).write(to: folder.deletingLastPathComponent().appendingPathComponent("CurrentVersion.fcpevent")) }
        let defaults = Settings(suiteName: nil)!
        func check(_ wanted: String, _ what: String, line: Int = #line) {
            let found = EditDress.card(in: library, defaults: defaults).map { "\($0.name) \($0.width)x\($0.height) in \($0.file.deletingLastPathComponent().lastPathComponent) at \($0.position)" } ?? "none"
            expect(found == wanted, "\(what): \(found)", line: line)
        }

        // A library that has neither, and one with files whose names only look alike.
        check("none", "nothing there")
        for name in ["not coming up.png", "coming up next.png", "comingup2.png"] { try picture(media[0].appendingPathComponent(name), clear: true) }
        for name in ["coming up.mov", "coming up.pdf", "coming up"] { try Data("no picture".utf8).write(to: media[0].appendingPathComponent(name)) }
        check("none", "names that only look alike")
        // A photo of that name would hide the whole teaser. It is only meant when the editor names it.
        try picture(media[0].appendingPathComponent("Coming Up.jpg"), clear: false, type: "public.jpeg")
        check("none", "a photo")
        defaults.own["teaserCard"] = "coming up.JPG"
        check("Coming Up 200x100 in Original Media at 0 0", "a photo that is named in the settings")
        defaults.own["teaserCard"] = "gone"
        check("none", "one that is named and not there")
        defaults.own["teaserCard"] = nil
        // The real one, in the second event, as a link to a file somewhere else: the path is that file's.
        try picture(elsewhere.appendingPathComponent("card.png"), clear: true)
        try files.createSymbolicLink(at: media[1].appendingPathComponent("COMING UP.png"), withDestinationURL: elsewhere.appendingPathComponent("card.png"))
        check("card 200x100 in Pictures & sounds at 0 0", "the card")
        for (position, wanted) in [("10 -20.5", "10 -20.5"), ("left", "0 0"), ("10", "0 0")] {
            defaults.own["teaserCardPosition"] = position
            check("card 200x100 in Pictures & sounds at \(wanted)", "at “\(position)”")
        }
        try files.removeItem(at: elsewhere.appendingPathComponent("card.png"))
        check("none", "a link to nothing")

        // The tone that is made: ten seconds of 1,000 Hz, 6 dB under the loudest a file can hold.
        let own = room.appendingPathComponent("Support/FCP Toolkit", isDirectory: true)
        guard let tone = EditDress.tone(in: library, defaults: defaults, folder: own) else { return expect(false, "there is no tone") }
        expect(tone == .init(name: "Bleep", file: own.appendingPathComponent("Bleep.wav"), seconds: 10, channels: 1, rate: 48000, start: 0.25), "the tone: \(tone)")
        let sound = try AVAudioFile(forReading: tone.file), buffer = AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: AVAudioFrameCount(sound.length))!
        try sound.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))), waves = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        expect(samples.count == 480_000 && abs((samples.max() ?? 0) - 0.488) < 0.002 && waves == 9_999, "\(samples.count) samples up to \(samples.max() ?? 0), \(waves) waves")
        expect((try? Data(contentsOf: tone.file).count) == 960_044, "nothing before or behind the sound")
        expect(tone.volume == -11, "the made one is laid down at \(tone.volume) dB")
        // It is made once. One that cannot be played is made again.
        func number() -> Int? { (try? files.attributesOfItem(atPath: tone.file.path)[.systemFileNumber]) as? Int }
        let made = number()
        _ = EditDress.tone(in: library, defaults: defaults, folder: own)
        expect(made != nil && number() == made, "made once")
        for rest in [Data(), Data("RIFF".utf8), Data(EditDress.beep().prefix(2_000))] {
            try rest.write(to: tone.file)
            expect(EditDress.tone(in: library, defaults: defaults, folder: own) == tone, "a damaged one of \(rest.count) bytes is made again")
        }
        // A tone linked to a disconnected drive is neither damaged nor ours to replace.
        let away = own.appendingPathComponent("external.wav")
        try files.moveItem(at: tone.file, to: away)
        try files.createSymbolicLink(atPath: tone.file.path, withDestinationPath: "unplugged.wav")
        expect(EditDress.tone(in: library, defaults: defaults, folder: own) == nil &&
               (try? files.destinationOfSymbolicLink(atPath: tone.file.path)) == "unplugged.wav", "do not replace the editor's offline tone")
        try files.moveItem(at: away, to: own.appendingPathComponent("unplugged.wav"))
        expect(EditDress.tone(in: library, defaults: defaults, folder: own) == tone, "the linked tone is usable after reconnecting")
        try files.removeItem(at: tone.file)
        try files.moveItem(at: own.appendingPathComponent("unplugged.wav"), to: tone.file)
        // The editor's own, by name. One that is not there, or no sound, gives way to the made one.
        try EditDress.beep(seconds: 1, rate: 44100).write(to: media[0].appendingPathComponent("Censor Beep.wav"))
        try Data("no sound".utf8).write(to: media[0].appendingPathComponent("broken.wav"))
        for (name, wanted) in [("censor beep", "Censor Beep"), ("Censor Beep.wav", "Censor Beep"), ("censor", "Bleep"), ("broken", "Bleep"), ("coming up", "Bleep")] {
            defaults.own["bleepSound"] = name
            let found = EditDress.tone(in: library, defaults: defaults, folder: own)
            expect(found?.name == wanted && (wanted == "Bleep" || (found?.rate == 44100 && found?.seconds == 1)), "the sound “\(name)” is \(found?.name ?? "none")")
        }
        // Every tone is as loud in the video, whatever its file is like. One channel is played at half its strength on each side.
        defaults.own["bleepSound"] = "level"
        for (channels, loud, wanted) in [(1, 0.5, -11.0), (2, 0.5, -17), (1, 0.25, -5), (2, 0.05, 3), (2, 0.005, 12), (2, 0, -11)] {
            let file = media[0].appendingPathComponent("level.wav"), format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: AVAudioChannelCount(channels), interleaved: false)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000)!
            buffer.frameLength = 96_000
            for channel in 0..<channels { for frame in 0..<96_000 { buffer.floatChannelData![channel][frame] = Float(loud * sin(2 * .pi * 1000 * Double(frame) / 48000)) } }
            do {
                let sound = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
                try sound.write(from: buffer)
            }
            let found = EditDress.tone(in: library, defaults: defaults, folder: own)
            expect(found?.name == "level" && found?.volume == wanted, "a tone of \(channels) channels as loud as \(loud) is laid down at \(found?.volume ?? -99) dB, not \(wanted)")
        }
    }
}

// MARK: Reading a project file back

extension XMLElement {
    subscript(name: String) -> String? { attribute(forName: name)?.stringValue }
    func all(_ path: String) -> [XMLElement] { ((try? nodes(forXPath: path)) ?? []).compactMap { $0 as? XMLElement } }
}

/// A finished project file, read back with every time as an exact fraction, and held against the rules Final Cut goes by. Most of
/// them were learned by giving it files and looking at what came of them (13.0.1): it refuses some, and others arrive with clips
/// moved, dissolves gone or marks missing.
struct ProjectFile {
    private let document: XMLDocument
    let frame: RationalTime
    var broken = [String]()
    private(set) var clips = [Clip]()
    /// The frames of the teaser, which what lies over it has to have too.
    private let teaser: Int

    /// A clip of the storyline, in frames of the project: where it is, how long, and where on its own clock it begins.
    struct Clip {
        var element: XMLElement
        var offset: Int, frames: Int, start: Int
        var end: Int { offset + frames }
    }

    init?(_ text: String, of project: EditProject) {
        guard let document = try? XMLDocument(data: Data(text.utf8)), let root = document.rootElement(), let sequence = root.all("//sequence").first,
              let frame = Self.time(root.all("//format[@id='\(sequence["format"] ?? "")']").first?["frameDuration"]) else { return nil }
        (self.document, self.frame, teaser) = (document, frame, project.pieces.filter(\.isOpening).reduce(0) { $0 + $1.frames })
        check(sequence)
    }

    /// Asked of the file and not of one of its elements: they do not keep it.
    func all(_ path: String) -> [XMLElement] { document.rootElement()?.all(path) ?? [] }

    static func time(_ text: String?) -> RationalTime? {
        guard let text, text.hasSuffix("s") else { return nil }
        let parts = text.dropLast().split(separator: "/").map { Int64($0) }
        guard let value = parts.first ?? nil, parts.count <= 2, let scale = parts.count == 2 ? parts[1] : 1, scale > 0, scale < Int64(1) << 31 else { return nil }
        return RationalTime(value, scale)
    }

    /// A time as whole frames of the project. Nil when it lies between two.
    func frames(_ time: RationalTime?) -> Int? {
        guard let time else { return nil }
        let (whole, rest) = (time.value * frame.timescale).quotientAndRemainder(dividingBy: time.timescale * frame.value)
        return rest == 0 ? Int(whole) : nil
    }

    func resource(_ id: String?) -> XMLElement? { id.flatMap { all("/fcpxml/resources/*[@id='\($0)']").first } }

    /// Children in the order Final Cut's description gives, as far as this app writes them.
    private static let order: [String: [String]] = [
        "asset-clip": ["conform-rate", "adjust-conform", "adjust-transform", "adjust-blend", "adjust-volume", "spine asset-clip title", "marker", "audio-channel-source", "filter-video"],
        // A volume would be allowed in here, but it is not the clip's.
        "audio-channel-source": ["adjust-loudness", "adjust-voiceIsolation"],
        "title": ["param", "text", "text-style-def", "adjust-transform"],
        "transition": ["filter-video", "filter-audio"],
        "resources": ["format asset effect"],
        "fcpxml": ["import-options", "resources", "event"],
    ]

    private mutating func check(_ sequence: XMLElement) {
        // Identifiers: each once, and none missing.
        var ids = Set<String>()
        let elements = all("//*")
        for element in elements { if let id = element["id"], !ids.insert(id).inserted { broken.append("an identifier twice: \(id)") } }
        for element in elements {
            for name in ["ref", "format"] { if let id = element[name], !ids.contains(id) { broken.append("\(element.name ?? "") points to \(id), which is nowhere") } }
            guard let order = Self.order[element.name ?? ""] else { continue }
            let places = element.all("*").map { child in order.firstIndex { $0.split(separator: " ").contains(Substring(child.name ?? "")) } }
            if places.contains(nil) { broken.append("\(element.name ?? "") holds something it must not") }
            if places.compactMap({ $0 }) != places.compactMap({ $0 }).sorted() { broken.append("the parts of \(element.name ?? "") are in the wrong order") }
        }
        for asset in elements where asset.name == "asset" && asset["hasVideo"] == "1" {
            let format = resource(asset["format"])
            if format?["frameDuration"] == nil, format?["name"] == nil { broken.append("a picture without a frame rate: \(asset["name"] ?? "")") }
        }
        // Everything on a frame.
        for element in elements where element.name != "asset" && element.name != "format" {
            for name in ["offset", "start", "duration"] where element[name] != nil && frames(Self.time(element[name])) == nil { broken.append("\(name) of a \(element.name ?? "") is between two frames: \(element[name]!)") }
        }
        guard let spine = sequence.elements(forName: "spine").first else { broken.append("no storyline"); return }
        var at = 0, transitions = [(offset: Int, frames: Int, after: Int)]()
        for child in spine.all("*") {
            let offset = frames(Self.time(child["offset"])) ?? -1, long = frames(Self.time(child["duration"])) ?? 0
            if child.name == "transition" { transitions.append((offset, long, clips.count)); continue }
            if offset != at { broken.append("a clip at \(offset), the one before it ends at \(at)") }
            if long < 1 { broken.append("a clip of no length") }
            clips.append(Clip(element: child, offset: offset, frames: long, start: frames(Self.time(child["start"])) ?? -1))
            at += long
        }
        if frames(Self.time(sequence["duration"])) != at { broken.append("the sequence says \(sequence["duration"] ?? "-"), its clips are \(at) frames") }
        for index in clips.indices { check(clips[index], roomAfter: roomAfter(index)) }
        // A dissolve lies in the middle of a cut, over what both files hold beyond it, and touches no other cut.
        for transition in transitions {
            let half = transition.frames / 2
            guard transition.after > 0, transition.after < clips.count, transition.frames == half * 2, transition.offset + half == clips[transition.after].offset else { broken.append("a dissolve that is not in the middle of a cut"); continue }
            if transition.frames < 3 { broken.append("a dissolve of \(transition.frames) frames, which Final Cut drops") }
            let before = clips[transition.after - 1], next = clips[transition.after]
            if before.frames < half || next.frames < half { broken.append("a dissolve longer than its clips: \(transition.frames), \(before.frames), \(next.frames)") }
            if let room = room(before), Double(before.start + before.frames + half) * frame.seconds > room.upperBound + 1e-6 { broken.append("a dissolve that needs more of the first file than there is") }
            if let room = room(next), Double(next.start - half) * frame.seconds < room.lowerBound - 1e-6 { broken.append("a dissolve that needs more of the second file than there is") }
        }
    }

    /// How far the same recording goes on after a clip without a break: a caption can run on over the parts of a piece.
    private func roomAfter(_ index: Int) -> Int {
        var end = index
        while end + 1 < clips.count, clips[end + 1].element["ref"] == clips[end].element["ref"], clips[end + 1].start == clips[end].start + clips[end].frames, clips[end + 1].element["enabled"] == clips[end].element["enabled"] { end += 1 }
        return clips[end].end - clips[index].end
    }

    /// From where to where the file of a clip goes, in seconds of its own clock.
    private func room(_ clip: Clip) -> ClosedRange<Double>? {
        guard let asset = resource(clip.element["ref"]), let start = Self.time(asset["start"]), let length = Self.time(asset["duration"]) else { return nil }
        return start.seconds...(start.seconds + length.seconds)
    }

    /// What of its file a clip shows, in seconds from the file's start.
    func shows(_ clip: Clip) -> EditStretch {
        let start = room(clip)?.lowerBound ?? 0
        return EditStretch(start: Double(clip.start) * frame.seconds - start, end: Double(clip.start + clip.frames) * frame.seconds - start)
    }

    private mutating func check(_ clip: Clip, roomAfter: Int) {
        let element = clip.element
        guard let asset = resource(element["ref"]), let room = room(clip) else { broken.append("a clip of nothing"); return }
        let shows = shows(clip)
        if shows.start < -1e-6 { broken.append(String(format: "a clip begins %.4f s before its file", -shows.start)) }
        if shows.end > room.upperBound - room.lowerBound + 1e-6 { broken.append(String(format: "a clip ends %.4f s after its file", shows.end - (room.upperBound - room.lowerBound))) }
        // A recording of another kind than the project has to say so, and that it plays at its own speed.
        if asset["hasVideo"] == "1", let format = resource(asset["format"]), let sequence = element.parent?.parent as? XMLElement {
            if let own = Self.time(format["frameDuration"]), abs(own.seconds - frame.seconds) > 1e-7, element.elements(forName: "conform-rate").first?["scaleEnabled"] != "0" { broken.append("a recording of another rate that would play faster or slower") }
            // A color that is not known goes by the project's.
            let own = resource(sequence["format"]), shown = resource(element["format"] ?? sequence["format"])
            if ["name", "frameDuration", "width", "height"].contains(where: { shown?[$0] != format[$0] }) || shown?["colorSpace"] != format["colorSpace"] ?? own?["colorSpace"] { broken.append("a clip that hides its recording's format") }
        }
        var marks = [Int]()
        for child in element.all("*") {
            if child.name == "marker" {
                let at = frames(Self.time(child["start"])) ?? -1
                if at < clip.start || at >= clip.start + clip.frames { broken.append("a mark outside its clip") }
                // Final Cut looks for an earlier mark at the time of a new one, and mixes up the clip's clock and the timeline's.
                if marks.contains(where: { at == $0 || at == $0 + clip.offset - clip.start }) { broken.append("a mark on top of another") }
                marks.append(at)
            }
            guard child["lane"] != nil else { continue }
            let at = frames(Self.time(child["offset"])) ?? -1, long = child.name == "spine" ? 0 : frames(Self.time(child["duration"])) ?? 0
            if at < clip.start || at + long > clip.start + clip.frames + (child.name == "title" ? roomAfter : 0) { broken.append("a \(child.name ?? "") that reaches over its clip") }
            if child.name == "asset-clip", let tone = resource(child["ref"]), let start = Self.time(child["start"]), let whole = Self.time(tone["duration"]),
               start.seconds + Double(long) * frame.seconds > whole.seconds + 1e-6 { broken.append("a tone that reaches past its file") }
            if child.name == "spine" { check(cover: child) }
        }
    }

    /// What lies over the teaser: as long as it, with a dissolve at its end.
    private mutating func check(cover: XMLElement) {
        var at = 0
        for child in cover.all("*") {
            let offset = frames(Self.time(child["offset"])) ?? -1, long = frames(Self.time(child["duration"])) ?? 0
            if child.name == "transition" {
                if offset + long != at || offset < 0 { broken.append("the card's dissolve does not end with it") }
                if long < 3 { broken.append("the card's dissolve has \(long) frames, which Final Cut drops") }
            } else {
                if offset != at { broken.append("the card does not begin with the teaser") }
                at += long
            }
        }
        if at != teaser { broken.append("the card is \(at) frames long, the teaser \(teaser)") }
    }
}

// MARK: Random shoots

/// Numbers by chance that are the same every time, so that a shoot that went wrong can be made again.
struct Dice {
    private var state: UInt64
    init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// From 0 up to but without `end`.
    mutating func below(_ end: Int) -> Int { Int(next() % UInt64(max(1, end))) }
    mutating func between(_ low: Double, _ high: Double) -> Double { low + (high - low) * Double(next() % 1_000_003) / 1_000_003 }
    mutating func chance(_ share: Double) -> Bool { between(0, 1) < share }
    mutating func one<Value>(of values: [Value]) -> Value { values[below(values.count)] }
}

extension EditProjectTests {
    /// The frame rates a project can have, and more of them that recordings have.
    static let projects = [RationalTime(1001, 24000), RationalTime(100, 2400), RationalTime(100, 2500), RationalTime(1001, 30000), RationalTime(100, 3000), RationalTime(100, 5000), RationalTime(1001, 60000), RationalTime(100, 6000)]
    static let recorded: [RationalTime?] = projects + [RationalTime(10, 600), RationalTime(20, 1199), RationalTime(1001, 48000), RationalTime(100, 4800), RationalTime(100, 9000), RationalTime(100, 10000), RationalTime(1001, 120_000), RationalTime(100, 12000), RationalTime(100, 24000), RationalTime(1001, 15000), nil]

    /// A clip of a timeline that can be cut: what of which file it shows, and how it is set.
    struct Source {
        var file: String
        var shows: EditStretch
        var setting: EditSetting
    }

    /// A timeline as somebody could have it before the first edit: a few recordings, whole or cut up, set here and there, and
    /// between them clips that cannot be cut. `left` is how many of those there are.
    static func timeline(_ dice: inout Dice) -> (timeline: MixTimeline, assets: [String: EditAsset], sources: [Source], left: Int) {
        var timeline = MixTimeline(frame: dice.one(of: projects)), assets = [String: EditAsset](), sources = [Source](), left = 0
        func add(_ clip: MixClip) { timeline.clips.append(clip); if clip.row == .main { timeline.totalFrames += clip.frames } }
        for number in 0..<(1 + dice.below(5)) {
            let identifier = number > 0 && dice.chance(0.15) ? "FILE1" : "FILE\(number + 1)"
            if assets[identifier] == nil {
                let start = [RationalTime(0, 1), RationalTime(3600, 1), RationalTime(108_108, 30), RationalTime(18_000_500, 600), RationalTime(Int64(dice.below(4_000_000_000)), 90_000), RationalTime(Int64(dice.below(2_000_000)), 48_000)]
                var asset = file(identifier, start: dice.one(of: start), seconds: dice.between(0.25, 45), frame: dice.one(of: recorded)) { $0.name = dice.one(of: names) }
                (asset.width, asset.height) = dice.one(of: [(1920, 1080), (3840, 2160), (1080, 1920), (640, 360)])
                asset.color = dice.one(of: [0x010101, 0x060106, nil, 0x091209, 0])
                if let rate = asset.frame, dice.chance(0.6) { asset.format = EditShoot.name(width: asset.width, height: asset.height, frame: rate) }
                if dice.chance(0.05) { (asset.format, asset.frame, asset.width, asset.height) = ("FFVideoFormat1080i5994", RationalTime(1001, 30000), 1920, 1080) }
                asset.channels = dice.one(of: [1, 2, 2, 4])
                asset.dropsFrames = dice.chance(0.2)
                if dice.chance(0.2) { asset.auxiliary = 33 }
                if dice.chance(0.1) { asset.hasVideo = false } else if dice.chance(0.05) { asset.hasAudio = false }
                assets[identifier] = asset
            }
            // Now and then Final Cut has fitted the footage to the project's frame rate. Then a clip shows a little more or less of it
            // than it is long, and has a clock of its own.
            let asset = assets[identifier]!, pace = dice.chance(0.3) ? dice.one(of: [1 / 1.001, 1.001, 24.0 / 25, 25.0 / 24]) : 1
            let whole = Int((asset.length.seconds / timeline.frameSeconds / pace).rounded(.down))
            var at = dice.chance(0.5) ? 0 : dice.below(max(1, whole / 3)), setting = EditSetting(role: "dialogue")
            let isSilent = dice.chance(0.1) || !asset.hasAudio
            for _ in 0..<(dice.chance(0.4) ? 1 : 1 + dice.below(6)) where at < whole {
                let long = dice.chance(0.3) ? whole - at : min(whole - at, 1 + dice.below(max(1, whole / 2)))
                var clip = MixClip(id: "\(timeline.clips.count)", name: asset.name, row: .main, start: timeline.totalFrames, frames: long)
                clip.media = MediaReference(identifier: identifier, relativePath: "Original Media/\(identifier).mov")
                let from = Double(at) * timeline.frameSeconds * pace, first = asset.start.seconds
                (clip.sourceStart, clip.fitted) = ((first + from) / pace - first, (pace, first * (pace - 1)))
                at += long + (dice.chance(0.5) ? 0 : dice.below(60))

                // One that cannot be cut, whatever file it shows.
                if dice.chance(0.1) {
                    switch dice.below(4) {
                    case 0: clip.enabled = false
                    case 1: clip.retimed = true
                    case 2: (clip.media, clip.nested) = (nil, true)
                    default: clip.media = nil
                    }
                    left += 1
                    add(clip)
                    continue
                }
                // Now and then somebody has set a clip, and the next ones like it.
                if dice.chance(0.3) { setting.volume = dice.one(of: [0, 0, -6, 4.5, EditSetting.silence]) }
                if dice.chance(0.2) { (setting.loudness, setting.uniformity) = dice.one(of: [(nil, 50), (30, 50), (45, 100)]) }
                if dice.chance(0.2) { setting.isolation = dice.one(of: [nil, 60]) }
                if dice.chance(0.2) { setting.placement = dice.one(of: [nil, MixPlacement(x: 12.5, y: -3, width: 1.4, height: 1.4), MixPlacement(x: 0, y: 0, width: 1.1, height: 1.1)]) }
                if dice.chance(0.1) { setting.fit = dice.one(of: [nil, .fill, .unscaled]) }
                if dice.chance(0.1) { setting.isUnseen = asset.hasVideo && dice.chance(0.5) }
                if dice.chance(0.2), asset.channels > 1 { setting.channels = dice.one(of: [nil, [[2]], (1...asset.channels).map { [$0] }]) }
                if dice.chance(0.2) { (setting.role, setting.videoRole) = dice.one(of: [("dialogue", nil), ("dialogue.Müller & Co", "video"), ("Interview", "B-Roll")]) }
                func sound(_ clip: inout MixClip) {
                    clip.roles.sound = setting.role
                    (clip.volume, clip.channels) = (setting.volume, setting.channels ?? (dice.chance(0.5) ? nil : [Array(1...asset.channels)]))
                    (clip.loudness, clip.loudnessAmount, clip.loudnessUniformity) = (setting.loudness != nil, setting.loudness ?? (dice.chance(0.3) ? 20 : nil), setting.uniformity)
                    (clip.voiceIsolation, clip.isolationAmount) = (setting.isolation != nil, setting.isolation)
                }
                (clip.placement, clip.fit, clip.roles.picture) = (setting.placement, setting.fit, setting.videoRole)
                let to = min(asset.length.seconds, from + Double(long) * timeline.frameSeconds * pace)
                var source = Source(file: identifier, shows: EditStretch(start: from, end: to), setting: setting)
                if isSilent || dice.chance(0.1) {
                    // Only a picture. Its sound can be there as a clip of its own.
                    let reference = clip.media!, start = clip.sourceStart
                    (clip.hasAudio, clip.media, clip.sourceStart, clip.picture) = (false, nil, 0, (reference, from, false))
                    source.setting.isUnseen = false
                    if asset.hasAudio, dice.chance(0.5) {
                        var own = MixClip(id: "sound \(clip.id)", name: asset.name, row: .connected, start: clip.start, frames: long)
                        (own.media, own.sourceStart, own.audioOnly, own.fitted) = (reference, start, true, clip.fitted)
                        sound(&own)
                        add(own)
                    } else { source.setting = EditSetting(videoRole: setting.videoRole, volume: asset.hasAudio ? EditSetting.silence : 0, placement: setting.placement, fit: setting.fit) }
                } else {
                    sound(&clip)
                    clip.audioOnly = setting.isUnseen || !asset.hasVideo
                }
                add(clip)
                sources.append(source)
            }
        }
        return (timeline, assets, sources, left)
    }

    /// What was said in it: phrases with pauses between them, some of them wordless.
    static func phrases(_ shoot: EditShoot, _ dice: inout Dice) -> [EditPhrase] {
        var out = [EditPhrase](), isWordless = false
        for (index, recording) in shoot.recordings.enumerated() where !recording.isMute {
            // Shots in which nobody speaks come in a row.
            if dice.chance(0.6) { isWordless = dice.chance(0.4) }
            var own = [EditStretch]()
            let end = recording.asset.length.seconds
            var at = dice.between(0, 1.5)
            while at < end {
                // Where there is no pause at all, as in a loud street, one phrase begins where the other ends.
                let long = dice.chance(0.15) ? dice.between(0.04, 0.2) : dice.between(0.2, 6)
                for part in recording.parts {
                    let piece = EditStretch(start: max(at, part.start), end: min(at + long, part.end))
                    if piece.length >= 0.04 { own.append(piece) }
                }
                at += long + (dice.chance(0.2) ? 0 : dice.chance(0.5) ? dice.between(0.3, 1) : dice.between(0.3, 4))
            }
            out += said(own.map { (isWordless || dice.chance(0.2) ? "noise" : "Word", $0.start, $0.end) }, in: index, from: out.count + 1, until: end)
        }
        return out
    }

    static func decision(_ phrases: [EditPhrase], _ dice: inout Dice) -> EditDecision {
        var decision = EditDecision()
        let share = dice.between(0.05, 0.95), spoken = phrases.filter { !$0.isSilent }.map(\.id)
        for phrase in phrases where dice.chance(phrase.isSilent ? share / 4 : share) {
            decision.keep.insert(phrase.id)
            if dice.chance(0.1) { decision.hold[phrase.id] = dice.between(0, 8) }
        }
        if dice.chance(0.6), !spoken.isEmpty { decision.opening = (0..<(1 + dice.below(3))).map { _ in dice.one(of: spoken) } }
        for id in spoken where !decision.keep.contains(id) && dice.chance(0.3) {
            // Now and then with the noises before it.
            let noises = dice.chance(0.3) ? phrases.filter { $0.id < id && $0.id > spoken.last { $0 < id } ?? 0 && !decision.keep.contains($0.id) }.map(\.id) : []
            decision.once.append(.init(ids: noises + [id], why: dice.one(of: ["", "he laughs & leaves", "\"no\""]) + (dice.chance(0.8) ? " \(id)" : "")))
        }
        return decision
    }

    // MARK: What can be wrong

    /// What is wrong with what was taken from a timeline: every moment of a clip that can be cut has to be in a recording, set as it
    /// was, and nothing else.
    static func broken(_ shoot: EditShoot, _ sources: [Source], left: Int) -> [String] {
        var out = [String]()
        for (index, source) in sources.enumerated() {
            let own = shoot.recordings.filter { $0.asset.identifier == source.file }, middle = (source.shows.start + source.shows.end) / 2
            if own.flatMap(\.parts).reduce(0, { $0 + $1.shared(with: source.shows) }) < source.shows.length - 0.001 { out.append("a moment of a clip is lost") }
            // Where two clips show the same moment, one of them is as good as the other.
            if sources.enumerated().contains(where: { $0.offset != index && $0.element.file == source.file && $0.element.shows.start - 0.001 < middle && middle < $0.element.shows.end + 0.001 }) { continue }
            let set = own.first { $0.parts.contains { $0.start <= middle && middle <= $0.end } }?.settings.last { $0.from <= middle }?.setting
            if set != source.setting { out.append("a clip is set differently: \(set.map { "\($0)" } ?? "not at all"), not \(source.setting)") }
        }
        for recording in shoot.recordings {
            for part in recording.parts {
                let seen = sources.filter { $0.file == recording.asset.identifier }.map { $0.shows.shared(with: part) }.filter { $0 > 0 }
                // Clips with less than half a frame between them are one.
                if seen.reduce(0, +) < part.length - 0.001 - Double(seen.count - 1) * shoot.frame.seconds / 2 { out.append("something that was not in the timeline") }
            }
            if recording.isMute != recording.settings.allSatisfy({ $0.setting.volume == EditSetting.silence || !recording.asset.hasAudio }) { out.append("a recording that is mute and is not") }
        }
        let named = shoot.left.filter { $0.what != "connected clip" }.reduce(0) { $0 + $1.count }
        if named != left { out.append("\(named) clips are named that cannot be cut, not \(left)") }
        return out
    }

    /// How much of a phrase a project can show, in seconds. The first and the last frame can reach over the ends of the file.
    static func visible(_ phrase: EditPhrase, _ shoot: EditShoot) -> Double {
        let asset = shoot.recordings[phrase.recording].asset, start = asset.start.seconds, step = shoot.frame.seconds
        let first = (start / step - 1e-6).rounded(.up) * step, end = ((start + asset.length.seconds) / step + 1e-6).rounded(.down) * step
        return phrase.stretch.shared(with: EditStretch(start: first - start, end: end - start))
    }

    /// What is wrong with the pieces of a shoot.
    static func broken(_ pieces: [EditPiece], _ shoot: EditShoot, _ phrases: [EditPhrase], _ decision: EditDecision, _ rhythm: EditRhythm, leaveCuts: Bool) -> [String] {
        var out = [String]()
        let step = shoot.frame.seconds, plain = pieces.filter { !$0.isOpening }
        /// What of its file a piece shows, in seconds. Its frames lie on the timecode's own, and the file begins between two of them.
        func seconds(_ piece: EditPiece) -> EditStretch {
            let start = shoot.recordings[piece.recording].asset.start.seconds, origin = (start / step).rounded()
            return EditStretch(start: (origin + Double(piece.first)) * step - start, end: (origin + Double(piece.end)) * step - start)
        }
        /// How much of a stretch some pieces show.
        func shown(_ stretch: EditStretch, _ recording: Int, _ pieces: [EditPiece]) -> Double {
            pieces.filter { $0.recording == recording }.reduce(0) { $0 + seconds($1).shared(with: stretch) }
        }
        /// Whether a piece over this phrase is as short as one can be. It may take a little of what goes beside it.
        func isShort(_ phrase: EditPhrase) -> Bool {
            pieces.contains { $0.recording == phrase.recording && $0.isOn && Double($0.frames) * step <= rhythm.shortest + step && seconds($0).shared(with: phrase.stretch) > 0 }
        }
        for (piece, next) in zip(plain, plain.dropFirst()) where (next.recording, next.first) < (piece.recording, piece.end) { out.append("pieces out of order or over each other: \(piece) \(next)") }
        for piece in pieces {
            let recording = shoot.recordings[piece.recording]
            guard !recording.isMute else { continue }
            let shows = seconds(piece), slack = step * 0.51
            guard let part = recording.parts.first(where: { shows.start > $0.start - slack && shows.end < $0.end + slack }) else { out.append("a piece outside what was selected: \(piece), \(recording.parts)"); continue }
            // A short one has to be shut in: by the ends of its part, or by the pieces beside it.
            func isShutIn(_ frame: Int, _ second: Double, _ end: Double) -> Bool {
                abs(second - end) < step || pieces.contains { $0 != piece && $0.recording == piece.recording && $0.isOpening == piece.isOpening && ($0.first == frame || $0.end == frame) }
            }
            // Nothing is shown but the lines, the air around them and the pauses that may stay. A short one may have its silence on one side.
            let lines = phrases.filter { piece.phrases.contains($0.id) }
            if let opens = lines.map(\.stretch.start).min(), let closes = lines.map(\.stretch.end).max() {
                let room = max(0, rhythm.glimpse - (closes - opens)) + step * 2, ending = !piece.isOpening && lines.contains { $0.id == phrases.last { decision.keep.contains($0.id) && !$0.isSilent }?.id } ? rhythm.ending : 0
                if piece.isOn, opens - shows.start > max(rhythm.lead, room) + step || shows.end - closes > max(rhythm.tail + ending, room) + step { out.append("a piece that begins \(opens - shows.start) s before its lines and ends \(shows.end - closes) s after them") }
                for (line, next) in zip(lines, lines.dropFirst()) where piece.isOn && next.stretch.start - line.stretch.end > max(rhythm.pause, rhythm.held, rhythm.filled, ending + rhythm.tail + rhythm.lead) + step { out.append("a pause of \(next.stretch.start - line.stretch.end) s that stays") }
            }
            if Double(piece.frames) * step < rhythm.shortest - step, !(isShutIn(piece.first, shows.start, part.start) && isShutIn(piece.end, shows.end, part.end)) { out.append("a piece of \(piece.frames) frames: \(piece)") }
        }
        for (index, recording) in shoot.recordings.enumerated() where recording.isMute {
            let there = plain.filter { $0.recording == index }.reduce(0) { $0 + Double($1.frames) * step }
            if abs(recording.seconds - there) > step * 2 * Double(recording.parts.count) { out.append("a recording without sound that is not whole") }
        }
        for phrase in phrases {
            let long = visible(phrase, shoot), on = shown(phrase.stretch, phrase.recording, plain.filter(\.isOn)), opens = shown(phrase.stretch, phrase.recording, pieces.filter(\.isOpening))
            if decision.keep.contains(phrase.id) {
                if on < long - step - 1e-6 { out.append(String(format: "a phrase that stays is cut: %.3f of %.3f s", on, long)) }
            } else if !phrase.isSilent {
                // Pieces are whole frames, so one of its own can still be there on either side, under the lines beside it.
                if on > step * 2 + 1e-6, !isShort(phrase) { out.append(String(format: "a phrase that goes is heard for %.3f of %.3f s", on, long)) }
                if leaveCuts, shown(phrase.stretch, phrase.recording, plain) < long - step * 2 - 1e-6 { out.append("a phrase that goes is not there switched off: \(phrase.stretch)") }
            }
            if decision.opening.contains(phrase.id), pieces.contains(where: \.isOpening), opens < long - step - 1e-6 { out.append("a line of the teaser is cut") }
            if !decision.opening.contains(phrase.id), !phrase.isSilent, opens > step * 2 + 1e-6, !isShort(phrase) { out.append("a line is in the teaser that was not chosen") }
        }
        return out
    }

    /// How the sound of a clip is set, in words: as it was meant, and as the file says it.
    private static func told(_ setting: EditSetting, channels: Int) -> String {
        if setting.volume == EditSetting.silence { return "silent" }
        let loud = setting.loudness.map { String(format: "Loudness %g %g, ", $0, setting.uniformity) } ?? "", alone = setting.isolation.map { String(format: "isolation %g, ", $0) } ?? ""
        return "\(loud)\(alone)\(String(format: "%g dB", setting.volume + 0)), channels \(setting.channels ?? [Array(1...channels)])"
    }
    private static func told(_ clip: XMLElement, channels: Int) -> String {
        let parts = clip.elements(forName: "audio-channel-source"), volume = (clip.elements(forName: "adjust-volume").first?["amount"] ?? "0dB").replacingOccurrences(of: "dB", with: " dB")
        if volume == "-96 dB" { return "silent" }
        let loud = parts.first?.elements(forName: "adjust-loudness").first.map { "Loudness \($0["amount"] ?? "-") \($0["uniformity"] ?? "-"), " } ?? "", alone = parts.first?.elements(forName: "adjust-voiceIsolation").first.map { "isolation \($0["amount"] ?? "-"), " } ?? ""
        let laid = parts.map { ($0["srcCh"] ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
        return "\(loud)\(alone)\(volume), channels \(laid.isEmpty ? [Array(1...channels)] : laid)"
    }

    /// What is wrong with a finished file, going by the footage: what was said, what was to be done with it, and how the clips were
    /// set. `before` are the pieces before words were taken out of them, `hidden` those words.
    static func broken(_ file: ProjectFile, _ project: EditProject, _ sources: [Source], _ phrases: [EditPhrase], _ decision: EditDecision, before: [EditPiece], hidden: [Int: [EditStretch]]) -> [String] {
        var out = [String]()
        let shoot = project.shoot, step = shoot.frame.seconds
        func identifier(_ clip: ProjectFile.Clip) -> String { file.resource(clip.element["ref"])?["uid"] ?? "" }
        /// The clips of each piece. A piece has more than one where the clips it was made of were set differently.
        func clips(_ pieces: [EditPiece]) -> [[ProjectFile.Clip]] {
            var at = 0
            return pieces.map { piece in
                defer { at += piece.frames }
                return file.clips.filter { $0.offset >= at && $0.end <= at + piece.frames }
            }
        }
        for (index, (piece, own)) in zip(project.pieces, clips(project.pieces)).enumerated() {
            let recording = shoot.recordings[piece.recording], from = shoot.origin(of: recording.asset) + piece.first
            guard own.reduce(0, { $0 + $1.frames }) == piece.frames, own.first?.start == from, zip(own, own.dropFirst()).allSatisfy({ $0.start + $0.frames == $1.start }) else { out.append("a piece that is not in the file as it is: \(piece)"); continue }
            for clip in own {
                if identifier(clip) != recording.asset.identifier { out.append("a clip of another file") }
                if (clip.element["enabled"] == "0") == piece.isOn { out.append("a clip that is on and should be off, or the other way round") }
                if recording.asset.hasVideo, file.resource(file.resource(clip.element["ref"])?["format"])?["colorSpace"] != EditAsset.colorName(recording.asset.color) { out.append("a picture that is said to have another color") }
                // How it is set: like the clip of the timeline that shows its middle, or as the balance wants it.
                let shows = file.shows(clip), middle = (shows.start + shows.end) / 2, meant = sources.filter { $0.file == recording.asset.identifier && $0.shows.start - step < middle && middle < $0.shows.end + step }.map(\.setting)
                guard clip.frames > 12, !meant.isEmpty else { continue }
                let place = clip.element.elements(forName: "adjust-transform").first.map { "\($0["position"] ?? "-") \($0["scale"] ?? "-")" } ?? ""
                if recording.asset.hasVideo, !meant.contains(where: { $0.placement.map { String(format: "%g %g %g %g", $0.x, $0.y, $0.width, $0.height) } ?? "" == place }) { out.append("a clip that is moved or scaled differently: \(place)") }
                if recording.asset.hasVideo, !meant.contains(where: { $0.fit?.rawValue == clip.element.elements(forName: "adjust-conform").first?["type"] }) { out.append("a clip that is fitted differently") }
                if recording.asset.hasVideo, !meant.contains(where: { ($0.videoRole ?? "video") == clip.element["videoRole"] ?? "video" }) { out.append("a clip whose picture has another role: \(clip.element["videoRole"] ?? "video")") }
                if !meant.contains(where: { $0.isUnseen == (clip.element.elements(forName: "adjust-blend").first?["amount"] == "0") }) { out.append("a picture that was taken off and is back, or the other way round") }
                guard recording.asset.hasAudio else { continue }
                let wanted = meant.map { setting -> String in
                    var setting = setting
                    if let sound = project.sounds[index] { (setting.volume, setting.loudness, setting.uniformity) = (sound.volume ?? setting.volume, sound.loudness.map(Double.init) ?? setting.loudness, sound.loudness == nil ? setting.uniformity : 100) }
                    if piece.isBleeped { setting.volume = EditSetting.silence }
                    return told(setting, channels: recording.asset.channels) + " " + (setting.role ?? "dialogue")
                }
                let found = told(clip.element, channels: recording.asset.channels) + " " + (clip.element["audioRole"] ?? "-")
                if !wanted.contains(found) { out.append("a clip that is set to \(found), not \(wanted)") }
            }
        }
        // Each line is there as often as before a word was taken out, with the piece it begins in.
        if project.pieces.flatMap(\.phrases) != before.flatMap(\.phrases) { out.append("lines that are lost, or counted twice") }
        for piece in project.pieces where piece.begins.count != piece.phrases.count || piece.begins.contains(where: { $0 < piece.first - 1 || $0 >= piece.end }) { out.append("a line that begins in another piece: \(piece)") }
        // Every phrase that stays, by what the clips show of its file.
        let opens = Set(zip(project.pieces, clips(project.pieces)).flatMap { $0.isOpening ? $1.map(\.offset) : [] }), on = file.clips.filter { $0.element["enabled"] != "0" && !opens.contains($0.offset) }
        for phrase in phrases where decision.keep.contains(phrase.id) {
            let name = shoot.recordings[phrase.recording].asset.identifier, shown = on.filter { identifier($0) == name }.reduce(0) { $0 + file.shows($1).shared(with: phrase.stretch) }
            if shown < visible(phrase, shoot) - step - 1e-6 { out.append(String(format: "of a phrase that stays %.3f of %.3f s are in the file", shown, phrase.stretch.length)) }
        }
        // Words that are not to be heard: silence, and a tone over all of it. One that only reaches in from outside may be cut off.
        for (index, own) in clips(before).enumerated() {
            guard let first = own.first, let last = own.last else { continue }
            let piece = EditStretch(start: file.shows(first).start, end: file.shows(last).end), silent = own.filter { $0.element.elements(forName: "adjust-volume").first?["amount"] == "-96dB" }
            for word in hidden[index] ?? [] {
                let inside = word.shared(with: piece), gone = silent.reduce(0) { $0 + file.shows($1).shared(with: word) }
                if inside > 0.08 + step * 2, gone < inside - 1e-6 { out.append(String(format: "%.3f of %.3f s of a word are heard", inside - gone, inside)) }
            }
        }
        for (piece, own) in zip(project.pieces, clips(project.pieces)) where piece.isBleeped {
            for clip in own where clip.element.elements(forName: "asset-clip").reduce(0, { $0 + (file.frames(ProjectFile.time($1["duration"])) ?? 0) }) != clip.frames { out.append("a silent clip whose tone is shorter or longer") }
        }
        // Captions and marks are where they were put, on clips of their piece.
        func hung(_ name: String) -> [(clip: ProjectFile.Clip, element: XMLElement)] { file.clips.flatMap { clip in clip.element.elements(forName: name).map { (clip, $0) } } }
        let titles = hung("title").map { "\(identifier($0.clip)) \($0.element["offset"] ?? "-") \($0.element["duration"] ?? "-") \($0.element["enabled"] ?? "1") \($0.element.all("text/text-style").first?.stringValue ?? "")" }.sorted()
        let wanted = project.captions.map { caption -> String in
            let piece = project.pieces[caption.piece], asset = shoot.recordings[piece.recording].asset
            return "\(asset.identifier) \(project.time(shoot.origin(of: asset) + caption.first)) \(project.time(caption.end - caption.first)) \(piece.isOn ? "1" : "0") \(clean(caption.text))"
        }.sorted()
        if titles != wanted { out.append("captions that are not as they were put: \(titles.count) of \(wanted.count), \(Set(titles).symmetricDifference(wanted).prefix(2))") }
        let marks = clips(project.pieces).map { own in own.flatMap { $0.element.elements(forName: "marker").compactMap { $0["value"] } } }
        for mark in project.marks where !marks[mark.piece].contains(where: { $0.contains(clean(mark.text)) }) { out.append("a mark that is missing: \(mark.text)") }
        return out
    }

    // MARK: All of it by chance

    /// Makes shoots and decisions, writes the files and names every rule that was broken, with the first shoot in which it was.
    static func random(_ count: Int) {
        var found = [String: (count: Int, first: String)]()
        func shoot(_ seed: Int) {
            func note(_ all: [String]) {
                // The same rule under one heading, whatever the numbers in it.
                for text in all { found[String(text.prefix { $0 != ":" }.map { $0.isNumber ? "#" : $0 }), default: (0, "shoot \(seed): \(text)")].count += 1 }
            }
            var dice = Dice(seed), shoot = EditShoot(frame: RationalTime(1, 25), width: 1920, height: 1080)
            let (timeline, assets, sources, left) = timeline(&dice)
            (shoot.frame, shoot.color) = (timeline.frame, dice.one(of: [0x010101, 0x091209, nil]))
            shoot.take(timeline, assets: assets)
            note(broken(shoot, sources, left: left))

            let phrases = phrases(shoot, &dice), decision = decision(phrases, &dice), rhythm = EditRhythm.of(dice.one(of: EditStyle.allCases)), leaveCuts = dice.chance(0.5)
            let opening = EditPlanner.opening(shoot, phrases: phrases, decision: decision, rhythm: rhythm)
            let pieces = EditPlanner.joined(opening, EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: rhythm, leaveCuts: leaveCuts))
            let other = EditPlanner.joined(opening, EditPlanner.pieces(shoot, phrases: phrases, decision: decision, rhythm: rhythm, leaveCuts: !leaveCuts))
            if pieces.filter(\.isOn) != other.filter(\.isOn) { note(["keeping disabled clips changed the picks or their timing"]) }
            guard !pieces.isEmpty else { return }
            note(broken(pieces, shoot, phrases, decision, rhythm, leaveCuts: leaveCuts))
            // An edit of which nothing would be left makes no project.
            guard pieces.contains(where: { $0.isOn && !$0.isOpening }) else { return }

            let files = shoot.recordings.map { URL(fileURLWithPath: "/tmp/Größe & Co/100% #1/\($0.asset.identifier).mov") }
            var project = EditProject(name: dice.one(of: names), event: dice.one(of: names), library: URL(fileURLWithPath: "/tmp/My Library.fcpbundle", isDirectory: true), shoot: shoot, pieces: pieces, files: files)
            project.dissolve = opening.isEmpty ? 0 : project.longestDissolve(Int((dice.between(0.2, 2) * shoot.fps).rounded()))
            if dice.chance(0.5) { project.card = .init(name: dice.one(of: names), file: URL(fileURLWithPath: "/tmp/coming up.png"), width: 1000, height: 300) }
            project.hasTitle = dice.chance(0.8)
            AIEdit.label(&project, phrases: phrases, decision: decision)
            // Every shot the report names and the timeline does not have is on a mark, those in a row on the same one. Those after the last
            // piece are at its end, which can be its only frame.
            func next(_ shot: EditReport.Shot) -> Int { pieces.firstIndex { !$0.isOpening && ($0.recording, $0.first) > (shot.recording, shot.first) } ?? pieces.count }
            let shots = EditReport.wordless(shoot, phrases, pieces).named.filter { shot in !pieces.contains(where: shot.isIn) }, marked = project.marks.filter { $0.text.hasPrefix("Cut: ") && $0.text.contains(" in which nobody speaks – ") }
            if marked.count != Set(shots.map(next)).count || !shots.allSatisfy({ shot in marked.contains { (next(shot) == pieces.count ? $0.piece == pieces.count - 1 : $0.piece == next(shot) && $0.frame == pieces[$0.piece].first) && $0.text.contains(EditReport.named(shot, shoot)) } }) { note(["shots in which nobody speaks, and their marks: \(shots.count), \(marked.map(\.text))"]) }
            // So is every line, where the report has it. One that is there switched off has its words on the clip, and only its reason on a mark.
            let report = EditReport(project: "", name: "", event: "", style: .tech, mind: "", shoot: shoot, phrases: phrases, decision: decision, pieces: pieces, leaveCuts: leaveCuts)
            for cut in decision.once {
                let line = phrases[cut.ids.last! - 1], isThere = pieces.contains { !$0.isOn && $0.phrases.contains(line.id) }, text = isThere ? cut.why : "Cut: “Word”" + (cut.why.isEmpty ? "" : " – \(cut.why)")
                guard !text.isEmpty else { continue }
                // At the end of the video it stands on one of the last frames.
                let places = project.marks.filter { $0.text == text }.map { mark in Double(pieces[..<mark.piece].reduce(max(0, mark.frame - pieces[mark.piece].first)) { $0 + $1.frames }) / shoot.fps.rounded() }
                if !places.contains(where: { [EditReport.clock($0), EditReport.clock($0 + 0.5)].contains(report.place(of: line)) }) { note(["a line that went is marked at another place than in the report: \(places), \(report.place(of: line))"]) }
            }
            let isBalanced = dice.chance(0.5)
            for (index, piece) in pieces.enumerated() {
                if isBalanced, !shoot.recordings[piece.recording].isMute, dice.chance(0.9) { project.sounds[index] = .init(volume: dice.chance(0.5) ? 0 : dice.between(-12, 12).rounded(), loudness: dice.chance(0.7) ? dice.below(100) : nil) }
                if project.hasTitle, dice.chance(0.3) {
                    let first = piece.first + dice.below(piece.frames), end = min(piece.end, first + 1 + dice.below(90))
                    project.captions.append(EditCaption(piece: index, first: first, end: end, text: "\"\(dice.one(of: names))\""))
                }
            }
            var words = [Int: [EditStretch]]()
            for (index, piece) in pieces.enumerated() where dice.chance(0.25) && shoot.recordings[piece.recording].asset.hasAudio {
                words[index] = (0..<(1 + dice.below(3))).map { _ in
                    let start = Double(piece.first) * shoot.frame.seconds + dice.between(-0.4, Double(piece.frames) * shoot.frame.seconds)
                    return EditStretch(start: start, end: start + dice.between(0.36, 1.5))
                }
            }
            let seconds = dice.one(of: [0.2, 0.31, 1, 10])
            project.tone = .init(name: "Bleep", file: URL(fileURLWithPath: "/tmp/Bleep.wav"), seconds: seconds, channels: 1, rate: 48000, start: seconds >= 1 ? 0.25 : 0)
            project.bleep(words)
            let text = project.document()
            guard let file = ProjectFile(text, of: project) else { note(["the file cannot be read"]); return }
            note(file.broken + broken(file, project, sources, phrases, decision, before: pieces, hidden: words))
            if let form { do { try EditLibrary.check(text, against: form) } catch { note(["Final Cut's description does not allow it: \(error.localizedDescription)"]) } }
            // To look at one by hand.
            if let folder = ProcessInfo.processInfo.environment["KEEP"] { try? text.write(toFile: "\(folder)/shoot-\(seed).fcpxml", atomically: true, encoding: .utf8) }
        }
        // The system's XML reader keeps a megabyte for each file until the pool is emptied.
        for seed in 0..<count { autoreleasepool { shoot(seed) } }
        for (_, what) in found.sorted(by: { $0.value.count > $1.value.count }) { expect(false, "\(what.count) times, first in \(what.first.prefix(500))") }
    }
}

/// Builds what Final Cut puts on the clipboard for a timeline, with only the fields the edits read. The shapes follow real copies
/// (Final Cut Pro 13.0).
struct CopiedTimeline {
    private var objects: [Plist] = [.string("$null")], assets = [Plist](), items = [Plist]()
    private var ranges = [String: Plist](), properties = Plist.null, roles = Set<String>()

    init(frame: String, size: String, format: String, color: Int64) {
        let parts = frame.split(separator: "/").map { Int64($0)! }, rate = table([("value", .int(parts[0])), ("timescale", .int(parts[1]))])
        properties = table([("FRD", rate), ("PB", .string("{{0, 0}, {\(size)}}")), ("FFVideoFormat.name", .string(format)), ("CSE", .int(color))])
    }

    private mutating func add(_ value: Plist) -> Plist { objects.append(value); return .uid(objects.count - 1) }
    private mutating func list(_ items: [Plist]) -> Plist { add(.dict(["NS.objects": .array(items)])) }
    private mutating func table(_ entries: [(String, Plist)]) -> Plist {
        let values = entries.map { $0.1.uid == nil ? add($0.1) : $0.1 }
        return add(.dict(["NS.keys": .array(entries.map { .string($0.0) }), "NS.objects": .array(values)]))
    }
    private mutating func object(_ kind: String, _ fields: [String: Plist]) -> Plist {
        let descriptor = add(.dict(["$classname": .string(kind), "$classes": .array([.string(kind), .string("NSObject")])]))
        return add(.dict(fields.merging(["$class": descriptor]) { own, _ in own }))
    }

    /// Puts a file into the event. Its first timecode and its length are fractions of a second, as in a copy. Of some files a copy
    /// does not describe the `picture`.
    mutating func file(_ identifier: String, start: String, length: String, _ fields: [String: Plist], picture: [String: Plist]?) -> String {
        let kept = object("FFAssetRep", ["projectRelativePath": .string("Original Media/\(identifier).mov"), "fileSize": .int(1000)]), range = Plist.string("{(\(start)),(\(length))}")
        var own: [String: Plist] = ["mediaIdentifier": .string(identifier), "mediaRange": range, "hasVideo": .bool(true), "hasAudio": .bool(true), "originalMediaRep": kept]
        if let picture {
            let source = object("FFVideoSource", picture)
            own["videoSourceDict"] = table([("v1", source)])
        }
        assets.append(object("FFAsset", fields.merging(own) { given, _ in given }))
        ranges[identifier] = range
        return identifier
    }

    /// The settings of an effect. One that is nil is there and untouched, at its `usual` value.
    static func settings(_ name: String, _ values: [String: Double?], usual: Double = 0, flags: Int = 0x1010) -> String {
        func parameter(_ way: ArraySlice<String>, _ value: Double?) -> String {
            guard let first = way.first else { return "<curve type=\"1\" default=\"\(usual)\" value=\"\(value ?? usual)\" round=\"0\"/>" }
            return "<parameter name=\"\(first)\" id=\"1\"><flags>16</flags>\(parameter(way.dropFirst(), value))</parameter>"
        }
        let inside = values.sorted { $0.key < $1.key }.map { parameter($0.key.components(separatedBy: "/")[...], $0.value) }.joined()
        return "<ozml version=\"5.15\"><parameter name=\"\(name)\" id=\"1\"><flags>\(flags)</flags>\(inside)<parameter name=\"Link Dimensions\" id=\"105\"><curve type=\"0\" default=\"0\" value=\"1\"/></parameter></parameter></ozml>"
    }

    private mutating func effects(_ all: [(name: String, settings: String?)]) -> Plist {
        var made = [Plist]()
        for effect in all {
            var fields: [String: Plist] = ["displayName": .string(effect.name)]
            if let settings = effect.settings { fields["channelData"] = add(.data(Data(settings.utf8))) }
            made.append(object("FFEffect", fields))
        }
        return list(made)
    }

    /// An ordinary clip, its sound hanging on its picture. `effects` are those every clip has, `added` those somebody put on,
    /// `channels` the parts of its sound.
    mutating func clip(_ name: String, _ file: String, from: Double, seconds: Double, sound: Bool = true, roles own: (sound: String, picture: String) = ("dialogue", "video"), channels: [[Int64]] = [], effects usual: [(name: String, settings: String?)] = [], added: [(name: String, settings: String?)] = []) {
        let media = object("FFMediaRef", ["mediaIdentifier": .string(file), "library": .string("library-1")])
        roles.formUnion([own.sound, own.picture])
        var picture: [String: Plist] = ["displayName": .string(name), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": media, "clippedRange": ranges[file]!, "roleUID": .string(own.picture)]
        if sound {
            let start = parseTimeRange(ranges[file]!.string)!.start.text
            let voice = object("FFAnchoredMediaComponent", ["displayName": .string(name), "hasVideo": .bool(false), "hasAudio": .bool(true), "media": media, "clippedRange": ranges[file]!, "roleUID": .string(own.sound), "anchorPair": .string("{(\(start)),(\(start))}")])
            picture["anchoredItems"] = list([voice])
        }
        let component = object("FFAnchoredMediaComponent", picture), stack = object("FFEffectStack", ["intrinsicEffects": effects(usual), "effects": effects(added)])
        var fields: [String: Plist] = ["displayName": .string(name), "persistentID": .string("clip-\(items.count)"), "unclippedStart": .string("0/1"), "containedItems": list([component]), "videoEffects": stack]
        fields["clippedRange"] = .string("{(\(Int64((from * 6000).rounded()))/6000),(\(Int64((seconds * 6000).rounded()))/6000)}")
        if !channels.isEmpty {
            var parts = [Plist]()
            for part in channels {
                let numbers = part.map { add(.int($0)) }
                parts.append(object("FFAudioLayoutItem", ["channelMap": list(numbers)]))
            }
            let layout = object("FFAudioLayout", ["layoutItems": list(parts)])
            fields["audioComponentsLayoutMap"] = object("FFAudioLayoutMap", ["primaryLayout": layout])
        }
        items.append(object("FFAnchoredCollection", fields))
    }

    /// A picture without sound, as the bare piece of its file.
    mutating func bare(_ name: String, _ file: String, from: Double, seconds: Double, role: String) {
        roles.insert(role)
        let media = object("FFMediaRef", ["mediaIdentifier": .string(file)]), first = parseTimeRange(ranges[file]!.string)!.start.seconds + from
        items.append(object("FFAnchoredMediaComponent", ["displayName": .string(name), "persistentID": .string("clip-\(items.count)"), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": media, "roleUID": .string(role),
                                                         "clippedRange": .string("{(\(Int64((first * 6000).rounded()))/6000),(\(Int64((seconds * 6000).rounded()))/6000)}")]))
    }

    mutating func transition(seconds: Int) { items.append(object("FFAnchoredTransition", ["clippedRange": .string("{(0/1),(\(seconds)/1)}")])) }

    /// A title over the clip that came last.
    mutating func title(_ name: String, seconds: Int) {
        guard let last = items.last?.uid, var clip = objects[last].dict else { return }
        let title = object("FFAnchoredGeneratorComponent", ["displayName": .string(name), "persistentID": .string("title"), "clippedRange": .string("{(0/1),(\(seconds)/1)}"), "anchorPair": .string("{(0/1),(10/1)}")])
        clip["anchoredItems"] = list([title])
        objects[last] = .dict(clip)
    }

    /// The roles in use, which are an archive of their own in the copy. The subroles Final Cut makes by itself have no name.
    private static func roleSet(_ names: Set<String>) -> Data {
        var set = CopiedTimeline(frame: "1/25", size: "0, 0", format: "", color: 0), all = [Plist]()
        for (main, names) in Dictionary(grouping: names, by: { String($0.prefix { $0 != "." }) }) {
            var own = [set.object("FFRole", ["uuid": .string(main)])]
            for name in names where name != main { own.append(set.object("FFRole", ["uuid": .string(name), "name": .string(String(name.dropFirst(main.count + 1)))])) }
            let inside = set.list(own)
            all.append(set.object("FFRole", ["uuid": .string("the main role \(main)"), "name": .string(main), "subRoles": inside]))
        }
        let main = set.list(all)
        return archived(["mainRoles": main], set.objects)
    }

    private static func archived(_ top: [String: Plist], _ objects: [Plist]) -> Data {
        BinaryPlist.write(.dict(["$version": .int(100000), "$archiver": .string("NSKeyedArchiver"), "$top": .dict(top), "$objects": .array(objects)]))
    }

    var clipboard: Data {
        var copy = self
        let container = copy.object("FFAnchoredCollection", ["displayName": .string("__timelineContainerClip"), "videoProps": properties, "clippedRange": .string("{(0/1),(60/1)}"), "containedItems": copy.list(items)])
        let selected = copy.list([container]), root = copy.table([("objects", selected)]), media = copy.list(assets)
        let named = copy.object("NSMutableData", ["NS.data": .data(Self.roleSet(roles))])
        return BinaryPlist.write(.dict(["ffpasteboardobject": .data(Self.archived(["root": root, "media": media, "sourceRoleSetData": named], copy.objects))]))
    }
}
