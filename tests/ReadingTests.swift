import AVFoundation

/// Checks for reading a timeline and measuring sound files, with files made here. They need no Final Cut Pro, show no
/// window and play nothing. The command that builds and runs them is in AGENTS.md, under "Checks".
@main struct ReadingTests {
    static var failures = 0
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-audio-master-reading-tests-\(UUID().uuidString)")

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message)") }
    }

    static func main() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await channels()
        try await tracks()
        try await unreadable()
        try pictures()
        try auditions()
        try nested()
        try speed()
        try await alike()
        try? FileManager.default.removeItem(at: folder)
        print(failures == 0 ? "All reading checks passed." : "\(failures) reading checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Sound files

    static let rate = 48_000
    /// Something like talking: phrases of 0.7 s with pauses of room noise between them.
    static func talk(_ level: Double = 0.1, seconds: Int = 8, pitch: Double = 440) -> [Double] {
        (0..<(rate * seconds)).map { frame in
            let time = Double(frame) / Double(rate)
            return time.truncatingRemainder(dividingBy: 1) < 0.7 ? level * sin(2 * .pi * pitch * time) : level * 0.003 * sin(2 * .pi * 500 * time)
        }
    }
    static func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    /// A 16-bit WAV file, one array of samples per channel. `speakers` is the mask that names a loudspeaker for each
    /// channel. Without one the header is the plain kind, which most field recorders write.
    static func wav(_ name: String, _ sound: [[Double]], speakers: UInt32? = nil) throws -> URL {
        var samples = [Int16]()
        for frame in 0..<sound[0].count { for channel in sound { samples.append(Int16(max(-1, min(1, channel[frame])) * 32767)) } }
        let body = samples.withUnsafeBytes { Data($0) }, count = sound.count
        var format = little(UInt16(speakers == nil ? 1 : 0xFFFE)) + little(UInt16(count)) + little(UInt32(rate)) + little(UInt32(rate * count * 2)) + little(UInt16(count * 2)) + little(UInt16(16))
        if let speakers {
            format += little(UInt16(22)) + little(UInt16(16)) + little(speakers)
            format += Data([1, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71])
        }
        let url = folder.appendingPathComponent(name)
        try (Data("RIFF".utf8) + little(UInt32(20 + format.count + body.count)) + Data("WAVEfmt ".utf8) + little(UInt32(format.count)) + format + Data("data".utf8) + little(UInt32(body.count)) + body).write(to: url)
        return url
    }

    /// A movie file with the first track of each sound file as a track of its own, its samples unchanged.
    static func movie(_ name: String, _ files: [URL]) async throws -> URL {
        let movie = AVMutableComposition()
        for file in files {
            let asset = AVURLAsset(url: file), source = try await asset.loadTracks(withMediaType: .audio)[0], length = try await asset.load(.duration)
            try movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)
        }
        let url = folder.appendingPathComponent(name)
        try await AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)!.export(to: url, as: .mov)
        return url
    }

    static func near(_ a: Double?, _ b: Double?, _ within: Double = 0.15) -> Bool { a != nil && b != nil && abs(a! - b!) <= within }
    static func text(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "nothing" }
    static func peak(_ samples: Data) -> Double {
        let highest = samples.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
        return LevelMeter.decibels(Double(highest) / 32768)
    }

    // MARK: One track with more than two channels

    /// A recorder with a microphone on each channel of one track. Until 3.4.2 the system was asked to mix such a file into
    /// one channel. It keeps the first channel only, unless the file names a loudspeaker for each, and then it drops the
    /// one for the lowest bass. A voice on any other channel was silence to the balance, the echo command and the captions.
    static func channels() async throws {
        let voice = talk(), quiet = [Double](repeating: 0, count: voice.count)
        // What the voice reads with both sides of a two-channel file to compare with: the meter's figure for one side.
        let oneSide = await LevelMeter.levels(of: try wav("one side.wav", [voice, quiet]), from: 1, duration: 6)
        let alone = try wav("alone.wav", [voice])
        let aloneSamples = try await Transcriber.extract(alone, from: 1, to: 7)
        let aloneBands = await EchoMeter.levels(of: alone, from: 1, duration: 6) ?? []
        for (kind, speakers) in [("no layout", nil), ("a layout of 0", 0), ("front, centre and bass", 0xF), ("four corners", 0x33)] as [(String, UInt32?)] {
            for place in 0..<4 {
                let file = try wav("four \(kind) \(place).wav", (0..<4).map { $0 == place ? voice : quiet }, speakers: speakers)
                for url in [file, try await movie("four \(kind) \(place).mov", [file])] {
                    let what = "\(url.pathExtension), \(kind), voice on channel \(place + 1) of 4"
                    let levels = await LevelMeter.levels(of: url, from: 1, duration: 6)
                    expect(near(levels?.loud, oneSide?.loud) && near(levels?.peak, oneSide?.peak) && near(levels?.floor, oneSide?.floor), "\(what): the meter reads \(text(levels?.loud)), not \(text(oneSide?.loud))")
                    let bands = await EchoMeter.levels(of: url, from: 1, duration: 6) ?? []
                    expect(bands.count == aloneBands.count && near(bands.max(), aloneBands.max(), 0.3), "\(what): the echo meter reads \(text(bands.max())), not \(text(aloneBands.max()))")
                    let samples = (try? await Transcriber.extract(url, from: 1, to: 7)) ?? Data()
                    expect(abs(samples.count - aloneSamples.count) <= 64 && near(peak(samples), peak(aloneSamples), 0.3), "\(what): the captions hear \(text(peak(samples))), not \(text(peak(aloneSamples)))")
                }
            }
        }
        // Two people on two of the channels are both heard, and channels that are out of phase do not cancel.
        let guest = talk(0.05, pitch: 700)
        let two = try wav("two people.wav", [voice, guest, quiet, quiet]), pair = try wav("the same two.wav", [voice, guest])
        let both = await LevelMeter.levels(of: two, from: 1, duration: 6), same = await LevelMeter.levels(of: pair, from: 1, duration: 6)
        expect(near(both?.loud, same?.loud) && near(both?.peak, same?.peak), "both people in a four-channel file are measured: \(text(both?.loud)), not \(text(same?.loud))")
        let turned = try wav("turned over.wav", [quiet, voice, voice.map { -$0 }, quiet])
        let straight = try await Transcriber.extract(turned, from: 1, to: 7)
        expect(near(peak(straight), peak(aloneSamples), 0.3), "the captions hear a voice whose second channel is turned over: \(text(peak(straight)))")
        // Files with one and two channels are read as they always were: the one-channel rule, and a side for each channel.
        let mono = await LevelMeter.levels(of: alone, from: 1, duration: 6)
        expect(mono?.oneChannel == true && near(mono?.loud, (oneSide?.loud ?? 0) - 3.01) && near(mono?.peak, (oneSide?.peak ?? 0) - 6.02), "one channel counts as Final Cut plays it: \(text(mono?.loud)), \(text(mono?.peak))")
        expect(oneSide?.side == .left && oneSide?.oneChannel == false, "a two-channel file with one silent side says so")
    }

    // MARK: Files with several tracks

    /// One microphone in a camera that writes a track for each input. Until 3.4.2 the voice was turned down by the number of
    /// tracks, silent ones too, and read 3 to 9 dB too quiet.
    static func tracks() async throws {
        let voice = talk(), silence = [Double](repeating: 0, count: voice.count)
        // The faint hiss of an input with nothing plugged in.
        var seed: UInt64 = 7
        let hiss = voice.map { _ -> Double in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(Int64(bitPattern: seed) >> 40) / 8_388_608 * 0.0003 }
        let one = try wav("microphone.wav", [voice]), none = try wav("nothing.wav", [silence]), input = try wav("input.wav", [hiss])
        let wide = try wav("stereo.wav", [voice, voice]), wideNone = try wav("stereo nothing.wav", [silence, silence])
        let single = await LevelMeter.levels(of: one, from: 1, duration: 6), stereo = await LevelMeter.levels(of: wide, from: 1, duration: 6)
        for (name, files) in [("second silent", [one, none]), ("first silent", [none, one]), ("three silent", [none, none, one, none]), ("three with hiss", [one, input, input, input])] {
            let levels = await LevelMeter.levels(of: try await movie("\(name).mov", files), from: 1, duration: 6)
            expect(levels?.oneChannel == true && levels?.loud == single?.loud && levels?.peak == single?.peak && levels?.floor == single?.floor, "\(name): reads \(text(levels?.loud)), not \(text(single?.loud)), one channel \(levels?.oneChannel == true)")
        }
        let beside = await LevelMeter.levels(of: try await movie("stereo beside.mov", [wide, wideNone]), from: 1, duration: 6)
        expect(beside?.loud == stereo?.loud && beside?.peak == stereo?.peak && beside?.oneChannel == false, "a stereo track beside a silent one: \(text(beside?.loud)), not \(text(stereo?.loud))")
        // Two microphones that both carry sound are mixed as before: each turned down by the number of tracks.
        let both = await LevelMeter.levels(of: try await movie("both.mov", [one, one]), from: 1, duration: 6)
        expect(near(both?.loud, (single?.loud ?? 0) + 3.01) && both?.oneChannel == false, "the same voice on two tracks reads as in the file: \(text(both?.loud))")
        let three = await LevelMeter.levels(of: try await movie("both and silence.mov", [one, one, none]), from: 1, duration: 6)
        expect(near(three?.loud, (single?.loud ?? 0) + 3.01 + 20 * log10(2.0 / 3)), "two with sound and one without: the mix of all three, as before: \(text(three?.loud))")
        // Nothing on any track is silence, not an error.
        let empty = await LevelMeter.levels(of: try await movie("nothing at all.mov", [none, none]), from: 1, duration: 6)
        expect(empty?.loud == -120, "two silent tracks are silence: \(text(empty?.loud))")
    }

    // MARK: Files that cannot be read

    @MainActor static func unreadable() async throws {
        let good = try wav("good.wav", [talk()]), closed = try wav("closed.wav", [talk()]), odd = folder.appendingPathComponent("camera.mxf")
        try Data(repeating: 0x5A, count: 300_000).write(to: odd)
        func clip(_ name: String, _ url: URL?, from start: Double = 1) throws -> MixClip {
            var clip = MixClip(id: name, name: name, row: .main, start: 0, frames: 150)
            clip.media = MediaReference(relativePath: name, fileSize: 1, bookmark: try url?.bookmarkData())
            clip.sourceStart = start
            return clip
        }
        let readable = try clip("Good", good), shut = try clip("Shut", closed), strange = try clip("Strange", odd), gone = try clip("Gone", nil)
        let past = try clip("Past the end", good, from: 60), silent = try clip("Silent", try wav("silent.wav", [[Double](repeating: 0, count: rate * 8)]))
        // The bookmark is made first: a file that may not be read cannot be given one.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: closed.path) }
        func timeline(_ clips: [MixClip]) -> MixTimeline { var timeline = MixTimeline(frame: RationalTime(1, 25)); timeline.clips = clips; return timeline }
        let balance = AudioBalance()

        // None of the clips could be read: the run stops and says what to look at. It used to end with "Audio already
        // balanced. Nothing changed."
        for clips in [[shut, strange], [gone], [shut, gone]] {
            do {
                _ = try await balance.measure(timeline(clips), editor: 0)
                expect(false, "a project none of whose sound can be read is taken for silent: \(clips.map(\.name))")
            } catch {
                let message = error.localizedDescription
                expect(message.contains("drive") && message.contains("Files & Folders"), "the message says what to check: \(message)")
            }
        }
        // A file that is there and holds no sound, or none at that place, is no error.
        for clips in [[silent], [past], [silent, past, shut]] {
            do { _ = try await balance.measure(timeline(clips), editor: 0) } catch { expect(false, "\(clips.map(\.name)) should not stop the run: \(error.localizedDescription)") }
        }

        // With some clips readable the run goes on. The others are named in the report, each for what is wrong with it, and
        // are not counted as clips without speech.
        let project = timeline([readable, shut, strange, gone, past, silent])
        let measured = try await balance.measure(project, editor: 0)
        expect(Set(measured.levels.keys) == ["Good", "Silent"], "what could be read is measured: \(measured.levels.keys.sorted())")
        expect(measured.offline == ["Gone"] && measured.unreadable == ["Shut", "Strange"], "the others are told apart: not found \(measured.offline), not readable \(measured.unreadable)")
        for scope in [BalanceScope.voices, .music] {
            let report = MixReport.text(project: "Test", timeline: project, decisions: plan(project, measured.levels), gains: [:], offline: measured.offline, unreadable: measured.unreadable, notes: [], targets: MixTargets(), scope: scope)
            expect(report.contains("Could not read the sound of: Shut, Strange."), "the \(scope.rawValue) report names the clips that could not be read")
            if scope == .voices { expect(report.contains("Left alone: 2 clips with no speech"), "and counts only the silent ones as silent") }
        }
        let nothing = MixReport.text(project: "Test", timeline: project, decisions: plan(project, [:]), gains: [:], offline: [], unreadable: ["Shut"], notes: [], targets: MixTargets())
        expect(nothing.contains("Could not read the sound of: Shut."), "a report without any dialogue names them too")
        expect(!MixReport.text(project: "Test", timeline: project, decisions: plan(project, measured.levels), gains: [:], offline: [], notes: [], targets: MixTargets()).contains("Could not read"), "and nothing is said when everything could be read")
    }

    // MARK: Timelines

    /// A speed change as Final Cut stores it: an effect with a map of moments, each the clip's own time and the moment of
    /// the media that plays then, in seconds.
    static func speedChange(_ copy: inout ClipFixture, _ moments: [(own: Double, plays: Double)]) -> Plist {
        let points = moments.map { "<keypoint interpolation=\"18\" flags=\"128\"><time>\(Int64(($0.own * 600).rounded())) 600 1 0</time><value>\($0.plays)</value><inputTangentTime>0</inputTangentTime><inputTangentValue>-1</inputTangentValue><outputTangentTime>0</outputTangentTime><outputTangentValue>-1</outputTangentValue></keypoint>" }
        let xml = "<ozml version=\"5.15\"><parameter name=\"Retiming\" id=\"817009658\" factoryID=\"3\"><flags>4198416</flags><parameter name=\"Time Map\" id=\"1002\" factoryID=\"6\"><flags>4194320</flags>"
            + "<curve type=\"1\" default=\"0\" value=\"0\" round=\"0\"><numberOfKeypoints>\(moments.count)</numberOfKeypoints>\(points.joined())</curve></parameter>"
            + "<parameter name=\"Speed\" id=\"1007\" factoryID=\"6\"><flags>16</flags><curve type=\"0\" default=\"100\" value=\"100\" round=\"0\"><min>0</min></curve></parameter></parameter></ozml>"
        let data = copy.add(.data(Data(xml.utf8)))
        let effect = copy.object("FFRetimingVideoEffect", ["displayName": .string("Retiming"), "channelData": data])
        return copy.object("FFEffectStack", ["intrinsicEffects": copy.list([effect])])
    }

    /// The levels of an ordinary clip of talk, given to every clip named.
    static func talking(_ clips: [MixClip]) -> [String: ClipLevels] {
        let voice = ClipLevels(peak: -15, trimmedPeak: -17, loud: -26, floor: -47, count: 100, spread: 0, voice: nil)
        return Dictionary(clips.map { ($0.id, voice) }, uniquingKeysWith: { first, _ in first })
    }

    static func plan(_ timeline: MixTimeline, _ levels: [String: ClipLevels]) -> [MixDecision] {
        let targets = MixTargets(defaults: UserDefaults(suiteName: "fcp-audio-master-tests-\(UUID().uuidString)")!)
        let decisions = MixPlanner.decideAll(timeline.clips, levels: levels, frameSeconds: timeline.frameSeconds, targets: targets)
        return MixPlanner.limit(LoudnessPlanner.plan(decisions, frameSeconds: timeline.frameSeconds, wanted: BalanceLevels()), to: .voices)
    }

    /// Final Cut keeps a clip with a picture and no sound, a still image for one, as a bare media component that says it has
    /// no sound. Until 3.4.2 the reader did not look: with a speed change such a clip was planned as dialogue.
    static func pictures() throws {
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov"), photo = copy.media("Original Media/photo.png")
        let change = speedChange(&copy, [(0, 0), (20, 40)])
        func bare(_ name: String, sound: Bool, _ extra: [String: Plist] = [:]) -> Plist {
            copy.object("FFAnchoredMediaComponent", ["displayName": .string(name), "persistentID": .string("id-" + name), "hasVideo": .bool(true), "hasAudio": .bool(sound), "media": sound ? camera : photo,
                                                     "clippedRange": ClipFixture.range(2, 4)].merging(extra) { _, new in new })
        }
        let talk = copy.clip("Talk", media: camera, from: 12, seconds: 6)
        let still = bare("Photo", sound: false), slow = bare("Slow photo", sound: false, ["effectStack": change]), film = bare("Film", sound: true)
        let timeline = try MixTimeline(clipboard: copy.timeline([talk, still, slow, film], seconds: 18))
        expect(timeline.clips.map(\.name) == ["Talk", "Photo", "Slow photo", "Film"], "every clip is still read: \(timeline.clips.map(\.name))")
        expect(timeline.clips.map(\.hasAudio) == [true, false, false, true], "only the clips with sound have sound: \(timeline.clips.map(\.hasAudio))")
        expect(timeline.clips.allSatisfy { $0.media != nil } && timeline.clips[2].retimed, "a picture keeps its file and its speed change")
        let planned = plan(timeline, talking([timeline.clips[0], timeline.clips[3]]))
        expect(planned.map { $0.loudness != nil } == [true, false, false, true], "Loudness goes to the clips with sound: \(planned.map { $0.loudness != nil })")
    }

    /// An audition stands for the clip it is showing, also when it hangs on another clip: a few tracks of music being tried
    /// out. Until 3.4.2 only one in the main storyline was read. No real copy of one was at hand, so the shape is the one
    /// the reader already goes by in the main storyline.
    static func auditions() throws {
        // Read with a clock and a range of the audition's own, and with neither: then the clip's count.
        for own in [true, false] {
            var copy = ClipFixture()
            let camera = copy.media("Original Media/talk.mov"), song = copy.media("Original Media/song.mp3"), other = copy.media("Original Media/other.mp3")
            let shown = copy.clip("Song", media: song, from: 20, seconds: 9, video: false), hidden = copy.clip("Other song", media: other, from: 0, seconds: 9, video: false)
            // It starts two seconds into the clip it hangs from, which itself starts twelve seconds into its media.
            var fields: [String: Plist] = ["activeVariant": shown, "variants": copy.list([shown, hidden]), "anchoredLane": .int(-1), "anchorPair": .string(own ? "{(0/1),(14/1)}" : "{(20/1),(14/1)}")]
            if own { fields["clippedRange"] = ClipFixture.range(0, 9) }
            let audition = copy.object("FFAnchoredStack", fields)
            let first = copy.clip("Talk", media: camera, from: 12, seconds: 10, hung: [audition]), second = copy.clip("More talk", media: camera, from: 30, seconds: 5)
            let timeline = try MixTimeline(clipboard: copy.timeline([first, second], seconds: 15))
            expect(timeline.clips.map(\.name) == ["Talk", "Song", "More talk"], "the clip an audition shows is read, the others are not: \(timeline.clips.map(\.name))")
            if let clip = timeline.clips.first(where: { $0.name == "Song" }) {
                expect(clip.audition && clip.row == .connected && clip.start == 50 && clip.frames == 225 && clip.sourceStart == 20, "it stands where the audition does: \(clip.start), \(clip.frames) frames, from \(clip.sourceStart)")
                expect(MixPlanner.decide(clip, levels: ClipLevels(peak: -1, trimmedPeak: -2, loud: -10, floor: -14, count: 180, spread: 0), seconds: 9, targets: MixTargets()).kind == .music, "and its music is set like any other")
            }
            let report = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, talking(timeline.clips)), gains: [:], offline: [], notes: [], targets: MixTargets())
            expect(report.contains("1 audition not finalized: 00:00:02:00"), "the report counts it with the auditions not finalized")
        }
    }

    /// A compound, multicam or synchronized clip has no sound file of its own. Until 3.4.2 it was counted with the clips
    /// without speech and never named. No real copy of one was at hand: these are the two ways it can show, a clip that
    /// holds clips, and sound that comes from something that is no media file.
    static func nested() throws {
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov"), photo = copy.media("Original Media/photo.png")
        let talk = copy.clip("Talk", media: camera, from: 12, seconds: 6), inner = copy.clip("Inside", media: camera, from: 40, seconds: 6)
        let compound = copy.object("FFAnchoredCollection", ["displayName": .string("Compound"), "persistentID": .string("id-Compound"), "clippedRange": ClipFixture.range(0, 6), "unclippedStart": .string("0/1"), "containedItems": copy.list([inner])])
        let sequence = copy.object("FFMediaRef", ["mediaIdentifier": .string("sequence-1"), "library": .string("library-1")])
        let multicam = copy.clip("Multicam", media: sequence, from: 0, seconds: 6)
        // None of these holds clips: a still, a picture without sound in an ordinary clip, a title and a sound file.
        let still = copy.object("FFAnchoredMediaComponent", ["displayName": .string("Still"), "persistentID": .string("id-Still"), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": photo, "clippedRange": ClipFixture.range(0, 6)])
        let picture = copy.object("FFAnchoredMediaComponent", ["displayName": .string("Mute - v1"), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": photo, "clippedRange": ClipFixture.range(0, 600)])
        let mute = copy.object("FFAnchoredCollection", ["displayName": .string("Mute"), "persistentID": .string("id-Mute"), "clippedRange": ClipFixture.range(0, 6), "unclippedStart": .string("0/1"), "containedItems": copy.list([picture])])
        let title = copy.object("FFAnchoredGeneratorComponent", ["displayName": .string("Title"), "persistentID": .string("id-Title"), "clippedRange": ClipFixture.range(0, 6)])
        let sound = copy.clip("Sound", media: camera, from: 3, seconds: 6, video: false)
        let plain = copy.timeline([talk, compound, multicam, still, mute, title, sound], seconds: 42)
        // The same with the sequence among the files that come with the copy, holding a clip with a file of its own.
        guard var outer = try BinaryPlist.read(plain).dict, var archive = try outer["ffpasteboardobject"]?.data.map({ try KeyedArchive(data: $0) }), let event = archive.top["media"]?.uid else { return expect(false, "the copy can be opened") }
        let kind = archive.add(.dict(["$classname": .string("FFAnchoredSequence"), "$classes": .array([.string("FFAnchoredSequence"), .string("NSObject")])]))
        let file = archive.add(.dict(["NS.keys": .array([.string("bookmark")]), "NS.objects": .array([archive.add(.data(Data([1, 2, 3])))])]))
        let entry = archive.add(.dict(["$class": kind, "mediaIdentifier": .string("sequence-1"), "primaryObject": file]))
        archive.setMembers(event, archive.members(event) + [entry.uid!])
        outer["ffpasteboardobject"] = .data(archive.data())
        for clipboard in [plain, BinaryPlist.write(.dict(outer))] {
            let timeline = try MixTimeline(clipboard: clipboard)
            expect(timeline.clips.map(\.name) == ["Talk", "Compound", "Multicam", "Still", "Mute", "Title", "Sound"], "every clip is read: \(timeline.clips.map(\.name))")
            expect(timeline.clips.filter(\.nested).map(\.name) == ["Compound", "Multicam"], "only the clips that hold clips are called that: \(timeline.clips.filter(\.nested).map(\.name))")
            expect(timeline.clips.filter(\.nested).allSatisfy { !$0.hasAudio && $0.media == nil }, "and they are not measured")
            let heard = timeline.clips.filter { $0.name == "Talk" }
            for scope in [BalanceScope.voices, .music] {
                let report = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, talking(heard)), gains: [:], offline: [], notes: [], targets: MixTargets(), scope: scope)
                expect(report.contains("2 clips hold other clips") && report.contains("00:00:06:00  Compound") && report.contains("00:00:12:00  Multicam"), "the \(scope.rawValue) report names them and says where they are")
                if scope == .voices { expect(report.contains("Left alone: 4 clips with no speech"), "and does not count them as silent") }
            }
            let nothing = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, [:]), gains: [:], offline: [], notes: [], targets: MixTargets())
            expect(nothing.contains("2 clips hold other clips"), "a project with no other dialogue names them too")
        }
    }

    /// A speed change that was taken back leaves its effect on the clip, with a map that gives every moment as itself (one
    /// clip of a real project carries one). Such a clip plays at its own speed and is set by its own sound. Any other map
    /// is a speed change, and so is one that does not cover the clip.
    static func speed() throws {
        let maps: [(name: String, moments: [(own: Double, plays: Double)], retimed: Bool)] = [
            ("As it was", [(10, 10), (20, 20)], false), ("In three parts", [(10, 10), (14, 14), (20, 20)], false),
            ("Twice as fast", [(10, 10), (20, 30)], true), ("A little slow", [(10, 10), (20, 19.9)], true), ("Backwards", [(10, 20), (20, 10)], true),
            ("Held in the middle", [(10, 10), (13, 13), (15, 13), (20, 18)], true), ("Shifted", [(10, 12), (20, 22)], true),
            ("Too short a map", [(10, 10), (15, 15)], true), ("One moment", [(12, 12)], true), ("No map", [], true),
        ]
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov")
        let clips = maps.map { map in copy.clip(map.name, media: camera, from: 12, seconds: 6, extra: ["effectStack": speedChange(&copy, map.moments)]) }
        let timeline = try MixTimeline(clipboard: copy.timeline(clips, seconds: Double(maps.count) * 6))
        for map in maps {
            let clip = timeline.clips.first { $0.name == map.name }
            expect(clip?.retimed == map.retimed, "\(map.name): \(clip?.retimed == true ? "a" : "no") speed change")
        }

        // Where in its file such a clip plays. Final Cut stretches the clip's whole clock, the recording's first timecode with
        // it, so the clip's own start names some other place: until 3.4.2 talk with a speed change was measured past the end of
        // its file, or in its first seconds, and left out. The first two are real clips, with their numbers.
        let places: [(name: String, first: Double, own: Double, seconds: Double, moments: [(own: Double, plays: Double)], place: ClosedRange<Double>?)] = [
            ("Half speed", 68670.0333, 137354.0667, 2.3333, [(137340.0667, 68670.0333), (137381.9667, 68690.9833)], 7.0...8.1667),
            ("Very slow", 65014.0333, 433573.1117, 0.9, [(433426.89, 65014.0333), (433575.445, 65036.3167)], 21.933...22.068),
            ("Fast", 3600, 1810, 5, [(1800, 3600), (2100, 4200)], 20...30), ("Fast, no timecode", 0, 10, 5, [(0, 0), (300, 600)], 20...30),
            ("Played backwards", 3600, 3610, 10, [(3600, 3700), (3700, 3600)], 80...90), ("Slow, then fast", 0, 8, 5, [(0, 0), (10, 10), (15, 20)], 8...16),
            ("There and back", 0, 5, 7, [(0, 0), (10, 10), (20, 0)], 5...10), ("After the fast part", 0, 14, 2, [(0, 0), (5, 10), (30, 35)], 19...21),
            ("Off the map", 0, 12, 6, [(10, 10), (15, 20)], nil), ("One point", 0, 12, 6, [(12, 13)], nil),
        ]
        for place in places {
            var copy = ClipFixture()
            let media = copy.media("Original Media/talk.mov", origin: place.first)
            let clip = copy.clip(place.name, media: media, from: place.own, seconds: place.seconds, extra: ["effectStack": speedChange(&copy, place.moments)])
            let read = try MixTimeline(clipboard: copy.timeline([clip], seconds: place.seconds)).clips.first
            let found = read?.stretch(0.04), told = found.map { String(format: "%.3f s, %.3f s long", $0.start, $0.seconds) } ?? "nowhere"
            if let wanted = place.place {
                expect(read?.retimed == true && found.map { abs($0.start - wanted.lowerBound) < 0.02 && abs($0.start + $0.seconds - wanted.upperBound) < 0.02 } == true, "\(place.name) plays from \(wanted.lowerBound) to \(wanted.upperBound) of its file, not \(told)")
            } else { expect(read?.retimed == true && found == nil, "\(place.name): the place cannot be told, and is not made up: \(told)") }
        }
        // Sped up further on, and cut before that: the clip plays as it was recorded, from where its clock says.
        var cut = ClipFixture()
        let whole = cut.media("Original Media/talk.mov", origin: 100)
        let piece = cut.clip("Before the fast part", media: whole, from: 102, seconds: 6, extra: ["effectStack": speedChange(&cut, [(100, 100), (110, 110), (115, 120)])])
        let before = try MixTimeline(clipboard: cut.timeline([piece], seconds: 6)).clips.first
        expect(before?.retimed == false && before?.stretch(0.04)?.start == 2, "a speed change after the clip's end is not its own: \(String(describing: before?.stretch(0.04)))")
    }

    // MARK: What is measured of a file

    /// Every clip of a recording is measured with the same tracks. A microphone that is silent in one part of it made that
    /// part a one-channel recording, 3 dB louder and set to another volume than the clip before the cut.
    @MainActor static func alike() async throws {
        let voice = talk(), half = voice.enumerated().map { $0.offset < rate * 4 ? $0.element : 0 }, never = [Double](repeating: 0, count: voice.count)
        let one = try wav("first microphone.wav", [voice]), stops = try wav("second microphone.wav", [half]), none = try wav("no microphone.wav", [never])
        func clip(_ name: String, _ url: URL, from start: Double, frames: Int = 75) throws -> MixClip {
            var clip = MixClip(id: name, name: name, row: .main, start: 0, frames: frames)
            clip.media = MediaReference(relativePath: url.lastPathComponent, fileSize: 1, bookmark: try url.bookmarkData())
            clip.sourceStart = start
            return clip
        }
        func timeline(_ clips: [MixClip]) -> MixTimeline { var timeline = MixTimeline(frame: RationalTime(1, 25)); timeline.clips = clips; return timeline }
        let two = try await movie("two microphones.mov", [one, stops]), lone = try await movie("one microphone.mov", [one, none])
        var found = try await AudioBalance().measure(timeline([try clip("Both", two, from: 0), try clip("One", two, from: 5), try clip("Alone", lone, from: 0), try clip("Alone too", lone, from: 5)]), editor: 0).levels
        expect(found["Both"]?.oneChannel == false && found["One"]?.oneChannel == false && near(found["One"]?.loud, (found["Both"]?.loud ?? 0) - 6.02), "both clips are measured on both tracks: \(text(found["Both"]?.loud)) and \(text(found["One"]?.loud))")
        expect(found["Alone"]?.oneChannel == true && found["Alone too"]?.oneChannel == true && found["Alone"]?.loud == found["Alone too"]?.loud, "and with a track that is silent throughout, both on the other one")
        // Only the parts a timeline uses decide.
        found = try await AudioBalance().measure(timeline([try clip("One", two, from: 5), try clip("One more", two, from: 4.5)]), editor: 0).levels
        expect(found["One"]?.oneChannel == true && found["One more"]?.oneChannel == true, "a track that is silent wherever the file is used does not count")

        // A clip with a speed change is measured where it plays. One whose place cannot be told is not measured, and is named.
        let loudThenQuiet = try wav("loud then quiet.wav", [talk(0.2, seconds: 4) + talk(0.02, seconds: 4)])
        var slow = try clip("Slow", loudThenQuiet, from: 0), lost = try clip("Lost", loudThenQuiet, from: 0)
        slow.retimed = true; slow.played = 4.5...7.5
        lost.retimed = true
        let project = timeline([try clip("Loud", loudThenQuiet, from: 0.5), try clip("Quiet", loudThenQuiet, from: 4.5), slow, lost])
        let measured = try await AudioBalance().measure(project, editor: 0)
        found = measured.levels
        expect(found["Slow"]?.loud == found["Quiet"]?.loud && near(found["Slow"]?.loud, (found["Loud"]?.loud ?? 0) - 20), "a slowed clip is measured where it plays: \(text(found["Slow"]?.loud)), not \(text(found["Quiet"]?.loud))")
        expect(found["Lost"] == nil && measured.offline.isEmpty && measured.unreadable.isEmpty, "one that cannot be followed is not measured, and its file is not to blame")
    }
}
