import AppKit
import AVFoundation

/// Checks whole runs of the balance, the echo command and Undo against a stand-in for Final Cut Pro (tests/StandIn.swift).
/// The command that builds and runs them is in AGENTS.md, under "Checks":
///
///     swiftc -O -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,MixTimeline,SoundReader,MixLevels,MixPlan,MixReport,MixUndo,MixCurve,MixRides,MixLoudness,MixEcho,MixWorkflow,EchoWorkflow,Speech,SecondOpinion,LevelsDialog,CaptionStyleDialog}.swift tests/{ClipFixture,StandIn,RunTests}.swift -o /tmp/run-tests && /tmp/run-tests
///
/// Reports and undo records land in a temporary home folder that is deleted at the end. `--random <seed> <count>` runs
/// only the random sequences, and `--trace` prints every step of them.
@main struct RunTests {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    // MARK: A home of its own

    /// Starts the program again with a temporary folder for a home. A run writes its report into Movies and its undo
    /// record into Application Support, and neither may be the real one.
    static func moveIn() -> URL {
        if let home = ProcessInfo.processInfo.environment["RUN_TESTS_HOME"] { return URL(fileURLWithPath: home, isDirectory: true) }
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fcp-audio-master-run-tests-\(getpid())", isDirectory: true)
        try! FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        for name in ["RUN_TESTS_HOME", "CFFIXED_USER_HOME", "HOME"] { setenv(name, home.path, 1) }
        var arguments = CommandLine.arguments.map { strdup($0) } + [nil]
        execv(Bundle.main.executablePath!, &arguments)
        fatalError("could not start again in a temporary home")
    }

    // MARK: Recordings

    static func wav(_ samples: [Float], to url: URL) {
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(Data("RIFF".utf8)); put(UInt32(36 + samples.count * 2)); data.append(Data("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(48_000)); put(UInt32(96_000)); put(UInt16(2)); put(UInt16(16))
        data.append(Data("data".utf8)); put(UInt32(samples.count * 2))
        data.append(samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }.withUnsafeBytes { Data($0) })
        try! data.write(to: url)
    }

    /// Bursts of noise with pauses between them, like phrases, in a room that rings on for `tail` seconds.
    static func phrases(seconds: Double, tail: Double, scale: Double) -> [Float] {
        let rate = 48_000.0
        var random = Random(state: 42)
        var low = 0.0, lower = 0.0, energy = 0.0
        let keep = pow(10.0, -3.0 / (tail * rate)), start = pow(10.0, -15.0 / 20.0)
        return (0..<Int(rate * seconds)).map { index in
            var dry = 0.0
            if Int(Double(index) / rate / 0.6) % 2 == 0 {
                low += 0.25 * (random.noise() - low)
                lower += 0.02 * (low - lower)
                dry = 0.5 * (low - lower)
            }
            energy = energy * keep * keep + dry * dry * (1 - keep * keep)
            return Float((dry + start * energy.squareRoot() * random.noise() * 1.7 + 0.0001 * random.noise()) * scale)
        }
    }

    nonisolated(unsafe) static var recordings = [String: MediaReference]()
    /// Held open, because the helper finds a library by the files Final Cut has open in it. Here this program is Final Cut.
    nonisolated(unsafe) static var library: FileHandle?

    static func record(in home: URL) {
        let bundle = home.appendingPathComponent("Stand-in.fcpbundle", isDirectory: true)
        let folder = bundle.appendingPathComponent("Event/Original Media", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var random = Random(state: 7)
        var low = 0.0
        let hum = (0..<(48_000 * 24)).map { _ -> Float in low += 0.2 * (random.noise() - low); return Float(low * 0.6) }
        // A shot with two noises at its start and nothing after them: not a recording of somebody talking.
        let shot = phrases(seconds: 24, tail: 0.6, scale: 1).enumerated().map { $0.offset < 48_000 * 2 ? $0.element : $0.element * 0.0001 }
        for (name, samples) in [("near.wav", phrases(seconds: 24, tail: 0.6, scale: 1)), ("far.wav", phrases(seconds: 24, tail: 0.6, scale: 0.3)), ("music.wav", hum), ("shot.wav", shot)] {
            let file = folder.appendingPathComponent(name)
            wav(samples, to: file)
            recordings[name] = MediaReference(relativePath: "Original Media/" + name, fileSize: Int64(44 + samples.count * 2))
        }
        library = try! FileHandle(forReadingFrom: folder.appendingPathComponent("near.wav"))
        recordings["gone.wav"] = MediaReference(relativePath: "Original Media/gone.wav", fileSize: 1000)
    }

    // MARK: Clips and commands

    /// A clip of the main storyline, playing `from` seconds into its recording.
    static func clip(_ id: String, _ recording: String, _ from: Double, _ frames: Int, _ change: (inout MixClip) -> Void = { _ in }) -> MixClip {
        // Neighbours share a name, as pieces of one recording do in a real timeline.
        var clip = MixClip(id: id, name: recording == "near.wav" ? "IMG_1" : "IMG_2", row: .main, start: 0, frames: frames)
        clip.media = recordings[recording]
        clip.sourceStart = from
        clip.curveOrigin = from
        change(&clip)
        return clip
    }

    static func music(_ id: String, at start: Int, _ frames: Int, _ change: (inout MixClip) -> Void = { _ in }) -> MixClip {
        clip(id, "music.wav", 0, frames) { $0.name = "Song"; $0.row = .connected; $0.start = start; $0.audioOnly = true; change(&$0) }
    }

    /// Volume keyframes of the editor's own.
    static func keyed(_ clip: inout MixClip, _ first: Double = 0, _ second: Double = -6) {
        clip.keyframed = true
        clip.volume = first
        clip.curve = VolumeCurve(level: first, points: [.init(time: clip.sourceStart + 1, level: first), .init(time: clip.sourceStart + 2, level: second)])
    }

    /// Starts over with these clips and no undo record.
    static func fresh(_ clips: [MixClip]) {
        MixUndoRecord.remove(project: StandIn.project)
        StandIn.clips = clips
        StandIn.layOut()
        StandIn.unreachable = []
        StandIn.stop = nil
        StandIn.stopLiningUp = nil
        StandIn.afterReading = nil
        StandIn.afterChanges = nil
        StandIn.betweenChanges = nil
        StandIn.stopReading = nil
        StandIn.part = nil
        StandIn.grouped = false
        StandIn.clicked = nil
        StandIn.begin()
    }
    /// Three clips of talk from two recordings.
    static func talk() -> [MixClip] { [clip("A", "near.wav", 0, 300), clip("B", "far.wav", 0, 300), clip("C", "near.wav", 12, 240)] }

    static func said(_ run: () async throws -> String) async -> String {
        StandIn.begin()
        begun = []
        do { return try await run() } catch { return error is CancellationError ? "Stopped." : error.localizedDescription }
    }
    @MainActor @discardableResult static func balance(_ scope: BalanceScope = .voices) async -> String {
        var balance = AudioBalance()
        balance.scope = scope
        balance.began = { begun.append(StandIn.log.count) }
        return await said { try await balance.run() }
    }
    @MainActor @discardableResult static func undo() async -> String {
        var balance = AudioBalance()
        balance.began = { begun.append(StandIn.log.count) }
        return await said { try await balance.undo() }
    }
    /// `asked` goes by the screen that asks for the Amount, answered at once.
    @MainActor @discardableResult static func echo(_ amount: Int, asked: Bool = true) async -> String {
        var echo = EchoReduction()
        if asked { echo.ask = { _ in amount } } else { echo.amount = amount }
        echo.began = { begun.append(StandIn.log.count) }
        return await said { try await echo.run() }
    }
    /// How much had been done each time the last command said that it was about to change something: once, and nothing.
    nonisolated(unsafe) static var begun = [Int]()

    static var record: MixUndoRecord? { MixUndoRecord.load(project: StandIn.project) }

    /// What of a clip is not as it was, by name: volume, gain, loudness, isolation.
    static func changed(_ clip: MixClip, since original: MixClip) -> Set<String> {
        var found = Set<String>()
        let moved = (clip.curve?.points ?? []).count == (original.curve?.points ?? []).count
            && zip(clip.curve?.points ?? [], original.curve?.points ?? []).allSatisfy { abs($0.time - $1.time) < 0.001 && abs($0.level - $1.level) < 0.01 }
        if clip.keyframed != original.keyframed || (clip.keyframed && !moved) || (!clip.keyframed && abs(clip.volume - original.volume) > 0.151) { found.insert("volume") }
        if abs((clip.gain ?? 0) - (original.gain ?? 0)) > 0.6 { found.insert("gain") }
        if clip.loudness != original.loudness || (clip.loudness && (abs((clip.loudnessAmount ?? -9) - (original.loudnessAmount ?? -9)) > 1 || abs((clip.loudnessUniformity ?? -9) - (original.loudnessUniformity ?? -9)) > 1.5)) { found.insert("loudness") }
        if clip.voiceIsolation != original.voiceIsolation || (clip.voiceIsolation && abs((clip.isolationAmount ?? -9) - (original.isolationAmount ?? -9)) > 1) { found.insert("isolation") }
        return found
    }

    static func describe(_ clip: MixClip?) -> String {
        guard let clip else { return "gone" }
        func number(_ value: Double?) -> String { value.map { String(format: "%g", ($0 * 100).rounded() / 100) } ?? "none" }
        return "\(clip.id): volume \(number(clip.volume))\(clip.keyframed ? " with keyframes" : ""), Loudness \(clip.loudness ? "\(number(clip.loudnessAmount))/\(number(clip.loudnessUniformity))" : "off"), "
            + "Voice Isolation \(clip.voiceIsolation ? number(clip.isolationAmount) : "off"), Gain \(number(clip.gain))"
    }

    /// Every named clip must be as the original it is, or was cut from.
    static func expectBack(_ originals: [String: MixClip], _ what: String, line: Int = #line) {
        for clip in StandIn.clips {
            guard let original = originals[clip.id] else { continue }
            let off = changed(clip, since: original)
            expect(off.isEmpty, "\(what): \(off.sorted().joined(separator: ", ")) not back. \(describe(clip)), was \(describe(original))", line: line)
        }
    }

    // MARK: Checks

    /// The stand-in's timeline reads back as it is, through the real reader.
    static func reads() {
        fresh([clip("A", "near.wav", 1.5, 100) { $0.volume = -3.4; $0.gain = 5; $0.loudness = true; $0.loudnessAmount = 36; $0.loudnessUniformity = 100 },
               clip("B", "far.wav", 2, 50) { keyed(&$0); $0.voiceIsolation = true; $0.isolationAmount = 45; $0.loudnessAmount = 20; $0.loudnessUniformity = 30 },
               clip("C", "near.wav", 3, 70) { $0.retimed = true; $0.isolationAmount = 30 }, clip("D", "near.wav", 4, 60) { _ in }, music("M", at: 40, 90) { $0.volume = -12 }])
        StandIn.speed("D", clock: 2)
        let read = try! MixTimeline(clipboard: StandIn.copied())
        expect(read.clips.count == 5 && read.totalFrames == 340 && read.rate == 30, "the stand-in's timeline reads: \(read.clips.count) clips, \(read.totalFrames) frames")
        for clip in StandIn.clips {
            guard let found = read.clips.first(where: { $0.id == clip.id }) else { expect(false, "\(clip.id) is not read"); continue }
            expect(changed(found, since: clip).isEmpty && found.name == clip.name && found.start == clip.start && found.frames == clip.frames && abs(found.sourceStart - clip.sourceStart) < 0.001
                   && found.audioOnly == clip.audioOnly && found.retimed == clip.retimed && found.mediaKey == clip.mediaKey && found.row == clip.row && (found.played == nil) == (clip.id != "D")
                   && abs((found.played ?? 4...6).lowerBound - 4) < 0.001 && abs((found.played ?? 4...6).upperBound - 6) < 0.001, "reads as it is: \(describe(found)) at \(found.start) for \(describe(clip)) at \(clip.start)")
        }
    }

    /// A run, a second run that finds nothing to do, and Undo.
    @MainActor static func plain() async {
        fresh(talk() + [music("M", at: 100, 330)])
        let start = Dictionary(uniqueKeysWithValues: StandIn.clips.map { ($0.id, $0) })
        var said = await balance()
        expect(said.hasPrefix("Balanced 3 clips."), "a voices balance: \(said)")
        expect(StandIn["A"]!.loudness && StandIn["B"]!.loudness && StandIn["M"]!.volume == 0, "voices are set and the music is not")
        said = await balance()
        expect(said == "Audio already balanced. Nothing changed.", "a second balance: \(said)")
        said = await balance(.music)
        expect(said.hasPrefix("Balanced 1 music clip."), "a music balance: \(said)")
        expect(StandIn["M"]!.volume < -5, "the music is turned down: \(describe(StandIn["M"]))")
        said = await echo(45)
        expect(said.hasPrefix("Reduced echo on 3 clips"), "an echo run: \(said)")
        said = await undo()
        expect(said == "Put back 4 clips", "Undo: \(said)")
        expectBack(start, "a run and Undo")
        expect(record == nil, "nothing is left on record")
    }

    /// The clips as they stand now, by identifier, with the pieces that will be cut from them under their own names.
    static func originals(_ pieces: [String: String] = [:]) -> [String: MixClip] {
        var found = Dictionary(uniqueKeysWithValues: StandIn.clips.map { ($0.id, $0) })
        for (piece, whole) in pieces { found[piece] = found[whole] }
        return found
    }

    /// Undo puts back a piece cut from a clip after the run that changed it.
    @MainActor static func cutPieces() async {
        for keepSecond in [false, true] {
            let which = keepSecond ? "the second piece keeps the identifier" : "the first piece keeps the identifier"
            fresh(talk())
            var start = originals(["A2": "A"])
            await balance()
            StandIn.cut("A", at: 150, new: "A2", keepSecond: keepSecond)
            var said = await undo()
            expect(said == "Put back 4 clips", "voices, cut, Undo, \(which): \(said)")
            expectBack(start, "voices, cut, Undo, \(which)")
            expect(record == nil, "nothing is left on record, \(which)")

            fresh(talk())
            await balance()
            StandIn.cut("A", at: 150, new: "A2", keepSecond: keepSecond)
            said = await balance()
            expect(said == "Audio already balanced. Nothing changed.", "a cut gives a second balance nothing to do: \(said)")
            await undo()
            expectBack(start, "voices, cut, voices, Undo, \(which)")

            // Cut more than once, with the clip the pieces came from deleted.
            fresh(talk())
            start = originals(["A2": "A", "A3": "A", "A4": "A"])
            await balance()
            StandIn.cut("A", at: 200, new: "A2", keepSecond: keepSecond)
            StandIn.cut("A2", at: 80, new: "A3", keepSecond: keepSecond)
            await balance()
            StandIn.cut("A3", at: 40, new: "A4", keepSecond: keepSecond)
            StandIn.delete("A")
            StandIn.delete("A3")
            await undo()
            expectBack(start, "cut again and again, the first clip deleted, \(which)")

            fresh(talk() + [music("M", at: 60, 330) { $0.volume = -3 }])
            start = originals(["M2": "M"])
            await balance(.music)
            StandIn.cut("M", at: 200, new: "M2", keepSecond: keepSecond)
            said = await undo()
            expect(said == "Put back 2 clips", "music, cut, Undo, \(which): \(said)")
            expectBack(start, "music, cut, Undo, \(which)")
        }

        // Balanced again at other levels, the piece still goes back to how the project started.
        fresh(talk())
        var start = originals(["A2": "A"])
        await balance()
        StandIn.cut("A", at: 150, new: "A2")
        var other = AudioBalance()
        other.levels = BalanceLevels(speech: -9, limit: -8)
        _ = await said { try await other.run() }
        await undo()
        expectBack(start, "voices, cut, voices at other levels, Undo")

        // A piece that cannot be reached is named, stays on record, and the next Undo puts it back.
        fresh(talk())
        await balance()
        StandIn.cut("A", at: 150, new: "A2")
        StandIn.unreachable = ["A2"]
        var said = await undo()
        expect(said.hasPrefix("Put back 3 clips. 1 could not be reached: IMG_1."), "a piece out of reach: \(said)")
        StandIn.unreachable = []
        said = await undo()
        expect(said == "Put back 1 clip", "the second Undo: \(said)")
        expectBack(start, "a piece out of reach, then Undo again")

        // A run stopped halfway: the piece has its new volume and not yet its Loudness.
        for late in [false, true] {
            fresh(talk())
            StandIn.stop = (3, late)
            said = await balance()
            StandIn.stop = nil
            expect(said == "Stopped.", "the run is stopped: \(said)")
            StandIn.cut("A", at: 150, new: "A2")
            StandIn.cut("B", at: 100, new: "B2")
            start["B2"] = start["B"]
            await undo()
            expectBack(start, "stopped, cut, Undo")
        }

        // The piece turned down by hand keeps that volume, and still loses the Loudness it was given.
        fresh(talk())
        await balance()
        StandIn.cut("A", at: 150, new: "A2")
        StandIn.edit("A2") { $0.volume = -15 }
        await undo()
        expect(StandIn["A2"].map { !$0.loudness && $0.volume == -15 } == true, "a piece turned down by hand: \(describe(StandIn["A2"]))")
    }

    /// A clip that was in the timeline during a run and was left alone is never touched by Undo, whatever it looks like.
    @MainActor static func leftAlone() async {
        fresh(talk())
        await balance()
        let set = StandIn["A"]!
        // The same recording, inside the stretch of A, and by the editor's hand exactly what the balance gives A.
        let twin = clip("X", "near.wav", 1, 240) { $0.volume = set.volume; $0.loudness = true; $0.loudnessAmount = set.loudnessAmount; $0.loudnessUniformity = 100 }
        fresh(talk() + [twin])
        let start = originals()
        await balance()
        expect(record?.entries.contains { $0.id == "X" } == false, "a clip that needs nothing is not on record")
        await undo()
        expectBack(start, "a clip that was left alone")

        // The same for Voice Isolation of the editor's own, at the Amount the command uses.
        fresh(talk() + [clip("X", "near.wav", 1, 240) { $0.voiceIsolation = true; $0.isolationAmount = 45 }])
        let before = originals()
        await echo(45)
        await undo()
        expectBack(before, "Voice Isolation of the editor's own")
    }

    /// The same footage in the timeline more than once. A piece goes back to what the clip it was cut from had, and a piece
    /// of a clip that no run touched is not touched either.
    @MainActor static func sameFootage() async {
        // A song that has the right level already, and once more at another. Only the second is set, only the first is cut.
        for again in [false, true] {
            fresh(talk() + [music("M", at: 0, 300) { $0.volume = -28 }, music("K", at: 400, 300)])
            var start = originals(["M2": "M"])
            var said = await balance(.music)
            // The level the balance gives the second becomes the first one's own.
            let level = StandIn["K"]!.volume
            fresh(talk() + [music("M", at: 0, 300) { $0.volume = level }, music("K", at: 400, 300)])
            start = originals(["M2": "M"])
            said = await balance(.music)
            expect(said.hasPrefix("Balanced 1 music clip."), "one of two songs is set: \(said)")
            StandIn.cut("M", at: 150, new: "M2")
            if again { await balance(.music) }
            said = await undo()
            expect(said == "Put back 1 clip", "a piece of a song that was left alone\(again ? ", music again" : ""): \(said)")
            expectBack(start, "a piece of a song that was left alone\(again ? ", music again" : "")")
        }
        // The same with talk, and with Voice Isolation at the Amount the command uses.
        fresh(talk())
        await balance()
        let set = StandIn["A"]!
        fresh(talk() + [clip("X", "near.wav", 0, 300) { $0.volume = set.volume; $0.loudness = true; $0.loudnessAmount = set.loudnessAmount; $0.loudnessUniformity = 100 }])
        var start = originals(["X2": "X", "X3": "X"])
        await balance()
        StandIn.cut("X", at: 150, new: "X2")
        StandIn.cut("X2", at: 60, new: "X3")
        await undo()
        expectBack(start, "pieces of talk that was left alone")
        fresh(talk() + [clip("X", "near.wav", 0, 300) { $0.voiceIsolation = true; $0.isolationAmount = 45 }])
        start = originals(["X2": "X"])
        for between in [false, true] {
            fresh(talk() + [clip("X", "near.wav", 0, 300) { $0.voiceIsolation = true; $0.isolationAmount = 45 }])
            await echo(45)
            StandIn.cut("X", at: 150, new: "X2", keepSecond: between)
            if between { await balance() }
            await undo()
            expectBack(start, "a piece with Voice Isolation of the editor's own\(between ? ", voices in between" : "")")
        }

        // One line used twice at two volumes, both balanced to the same setting and both cut, in either order.
        for order in [[0.0, -9.0], [-9, 0]] {
            fresh([clip("A", "near.wav", 2, 300) { $0.volume = order[0] }, clip("B", "near.wav", 2, 300) { $0.volume = order[1] }])
            start = originals(["A2": "A", "B2": "B"])
            await balance()
            StandIn.cut("A", at: 150, new: "A2")
            StandIn.cut("B", at: 150, new: "B2")
            let said = await undo()
            expect(said == "Put back 4 clips", "one line twice, both cut: \(said)")
            expectBack(start, "one line twice at \(order), both cut")
            fresh(talk() + [music("M", at: 0, 300) { $0.volume = order[0] - 3 }, music("K", at: 400, 300) { $0.volume = order[1] - 3 }])
            start = originals(["M2": "M", "K2": "K"])
            await balance(.music)
            StandIn.cut("M", at: 100, new: "M2", keepSecond: true)
            StandIn.cut("K", at: 200, new: "K2")
            await undo()
            expectBack(start, "one song twice at \(order), both cut")
        }

        // A picture and its sound, one above the other and cut at the same place: each piece goes with its own.
        fresh([clip("A", "near.wav", 2, 300), clip("S", "near.wav", 2, 300) { $0.row = .connected; $0.audioOnly = true; $0.role = "dialogue"; $0.volume = -9 }])
        start = originals(["A2": "A", "S2": "S"])
        await balance()
        StandIn.cut("A", at: 150, new: "A2")
        StandIn.cut("S", at: 150, new: "S2")
        await undo()
        expectBack(start, "a picture above its sound, both cut")

        // A copy of a balanced clip goes back with it.
        fresh(talk())
        start = originals(["A2": "A"])
        await balance()
        var copy = StandIn["A"]!
        copy.id = "A2"
        StandIn.clips.append(copy)
        StandIn.layOut()
        let said = await undo()
        expect(said == "Put back 4 clips", "a copy: \(said)")
        expectBack(start, "a copy of a balanced clip")
    }

    /// What the random sequences turned up, each as a scene of its own: a change to the tester gives its numbers another meaning.
    @MainActor static func foundAtRandom() async {
        // A run is stopped partway up one clip's volume. The clip is cut and its first piece deleted, so the other one moves
        // up into its place, with a volume that is neither what the clip had nor what it was to get.
        for again in [false, true] {
            fresh([clip("A", "near.wav", 4, 238) { $0.volume = -3.4 }, clip("B", "near.wav", 11, 141) { $0.volume = -3.4 }, clip("C", "near.wav", 10.5, 160) { $0.volume = -3.4 }])
            let start = originals(["B2": "B"])
            StandIn.stop = (1, true)
            await balance()
            StandIn.stop = nil
            expect(StandIn["B"].map { $0.volume > -3.2 && $0.volume < StandIn["A"]!.volume - 0.2 } == true, "stopped partway: \(describe(StandIn["B"])) beside \(describe(StandIn["A"]))")
            StandIn.cut("B", at: 100, new: "B2")
            StandIn.delete("B")
            if again { await balance() }
            await undo()
            expectBack(start, "the second half of a clip stopped partway\(again ? ", balanced again" : "")")
        }

        // A clip that already had Loudness and could not be reached is copied. The copy goes with it, and not with a clip of
        // the same take that got the same Loudness from the balance.
        for by in [0.0, -4] {
            fresh([clip("A", "near.wav", 1, 161) { $0.volume = -3.4 }, clip("C", "near.wav", 2.5, 164) { $0.volume = -3.4 }, clip("D", "far.wav", 2, 200)])
            await balance()
            let set = StandIn["C"]!
            fresh([clip("A", "near.wav", 1, 161) { $0.volume = -3.4; $0.loudness = true; $0.loudnessAmount = set.loudnessAmount; $0.loudnessUniformity = 100 },
                   clip("C", "near.wav", 2.5, 164) { $0.volume = -3.4 }, clip("D", "far.wav", 2, 200)])
            var start = originals(["A2": "A"])
            StandIn.unreachable = ["A"]
            await balance()
            StandIn.unreachable = []
            var copy = StandIn["A"]!
            copy.id = "A2"
            copy.volume += by
            start["A2"]!.volume += by
            StandIn.clips.insert(copy, at: 0)
            StandIn.layOut()
            await undo()
            expectBack(start, "a copy of a clip that could not be reached\(by == 0 ? "" : ", turned down by hand")")
        }
    }

    /// A copy of a clip as it is now, put into the timeline under another identifier.
    static func copy(_ id: String, _ new: String, _ change: (inout MixClip) -> Void = { _ in }) {
        guard var copy = StandIn[id] else { return }
        copy.id = new
        StandIn.keepingPace(&copy, change)
        StandIn.clips.append(copy)
        StandIn.layOut()
    }

    /// Slipped or given another speed since the run, a clip no longer tells by what it plays which pieces were cut from it.
    @MainActor static func slipped() async {
        // Once with the map that says what the clip plays then, and once without.
        for hidden in [false, true] {
            func speed(_ id: String, _ clock: Double) { StandIn.speed(id, clock: clock, hidden: hidden) }
            func slip(_ id: String, _ seconds: Double) { StandIn.edit(id) { $0.sourceStart += seconds; $0.curveOrigin += seconds } }
            var ways: [(String, () -> Void)] = [
                ("slowed down, then cut", { speed("A", 2); StandIn.cut("A", at: 300, new: "A2") }),
                ("sped up, then cut", { speed("A", 0.5); StandIn.cut("A", at: 60, new: "A2", keepSecond: true) }),
                ("cut, one piece sped up", { StandIn.cut("A", at: 150, new: "A2"); speed("A2", 0.25) }),
                ("cut in three, the middle sped up", { StandIn.cut("A", at: 200, new: "A3"); StandIn.cut("A", at: 100, new: "A2"); speed("A2", 0.25) }),
                ("cut in four, two pieces sped up", { StandIn.cut("A", at: 220, new: "A4"); StandIn.cut("A", at: 150, new: "A3"); StandIn.cut("A", at: 80, new: "A2"); speed("A2", 0.25); speed("A3", 0.5); StandIn.delete("A4") }),
                ("slipped a little, then cut", { slip("A", 2); StandIn.cut("A", at: 150, new: "A2") }), ("slipped, then cut", { slip("A", 6); StandIn.cut("A", at: 150, new: "A2") }),
                ("slipped a long way, then cut", { slip("A", -9.5); StandIn.cut("A", at: 150, new: "A2", keepSecond: true) }), ("cut, one piece slipped", { StandIn.cut("A", at: 150, new: "A2"); slip("A2", 6) }),
                ("sped up, then copied", { speed("A", 0.5); copy("A", "A2") }), ("slowed down, then a piece of it copied", { speed("A", 2); copy("A", "A2") { $0.frames = 200 } }),
            ]
            if !hidden { ways += [("copied, the copy sped up", { copy("A", "A2"); speed("A2", 0.5) }), ("cut, the first one deleted, the other sped up and moved", { StandIn.cut("A", at: 150, new: "A2"); StandIn.delete("A"); speed("A2", 0.5); StandIn.clips.swapAt(0, 1); StandIn.layOut() })] }
            for (what, edit) in ways {
                for again in [false, true] {
                    fresh([clip("B", "far.wav", 0, 300), clip("A", "near.wav", 10, 300) { $0.volume = -3.4 }])
                    let start = originals(["A2": "A", "A3": "A", "A4": "A"])
                    await balance()
                    edit()
                    if again { await echo(45) }
                    await undo()
                    expectBack(start, "\(what)\(hidden ? " without a map" : "")\(again ? ", an echo run" : ""), Undo")
                }
            }
            // A song: here the volume is all there is to go by. A piece that was slipped or sped up goes back.
            for (what, edit) in [("slipped", { slip("M2", 8) }), ("sped up", { speed("M2", 0.25) }), ("the first one sped up", { speed("M", 0.25) }), ("both sped up", { speed("M", 0.5); speed("M2", 0.25) })] as [(String, () -> Void)] {
                for second in [false, true] {
                    fresh(talk() + [music("M", at: 60, 330)])
                    let start = originals(["M2": "M"])
                    await balance(.music)
                    StandIn.cut("M", at: 150, new: "M2", keepSecond: second)
                    edit()
                    await undo()
                    expectBack(start, "a song cut in two\(second ? ", the first piece new" : ""), \(what)\(hidden ? " without a map" : "")")
                }
            }
        }
        // The rest of the song, put in behind it later with the volume matched by hand, stays as it is.
        fresh(talk() + [music("M", at: 60, 330)])
        await balance(.music)
        let level = StandIn["M"]!.volume
        StandIn.clips.append(music("N", at: 390, 200) { $0.sourceStart = 11; $0.curveOrigin = 11; $0.volume = level })
        StandIn.layOut()
        let said = await undo()
        expect(StandIn["N"]?.volume == level && StandIn["M"]?.volume == 0, "the rest of a song put in behind it: \(said) \(describe(StandIn["N"]))")

        // A clip that was there before, and one fresh from the browser that goes on just where a balanced clip ends, are no pieces.
        for stopped in [false, true] {
            fresh([clip("A", "near.wav", 0, 150) { $0.volume = -6 }, clip("K", "near.wav", 14, 150) { $0.volume = -6; $0.loudness = true; $0.loudnessAmount = 20; $0.loudnessUniformity = 50 }, clip("B", "far.wav", 0, 300)])
            var start = originals()
            if stopped { StandIn.stop = (0, false) }
            await balance()
            StandIn.stop = nil
            StandIn.clips.insert(clip("N", "near.wav", 5, 120), at: 1)
            StandIn.layOut()
            start["N"] = StandIn["N"]
            await undo()
            expectBack(start, "a fresh clip that goes on where a balanced one ends\(stopped ? ", after a stopped run" : "")")
        }
    }

    /// When more than one clip could be the one that a new clip was cut or copied from.
    @MainActor static func whichOrigin() async {
        // One that has gone, and one that still stands in the same place with the same setting. The names of the clips say nothing.
        for (gone, piece) in [("A", "Q"), ("Q", "A")] {
            fresh([clip(gone, "near.wav", 2, 300), clip("B", "far.wav", 0, 300)])
            var start = originals([piece: gone, "P": gone])
            await balance()
            StandIn.cut(gone, at: 150, new: piece, keepSecond: true)
            StandIn.delete(gone)
            await undo()
            expectBack(start, "the half that is left")
            StandIn.edit(piece) { $0.volume = -8 }
            (start[piece]!.volume, start["P"]!.volume) = (-8, -8)
            await balance()
            StandIn.cut(piece, at: 75, new: "P", keepSecond: true)
            await undo()
            expectBack(start, "\(gone) deleted, \(piece) set by hand, balanced and cut")

            // The same take put in again at another volume.
            fresh([clip(gone, "near.wav", 2, 300), clip("B", "far.wav", 0, 300)])
            await balance()
            StandIn.delete(gone)
            StandIn.clips.insert(clip(piece, "near.wav", 2, 300) { $0.volume = -9 }, at: 0)
            StandIn.layOut()
            start = originals(["P": piece])
            start["B"] = clip("B", "far.wav", 0, 300)
            await balance()
            StandIn.cut(piece, at: 150, new: "P")
            await undo()
            expectBack(start, "\(gone) replaced by \(piece) at another volume, balanced and cut")

            // Then only the second half is left. Both takes are gone, and it is a piece of the one that was there last.
            fresh([clip(gone, "near.wav", 2, 300) { $0.volume = 5 }, clip("B", "far.wav", 0, 300)])
            await balance()
            StandIn.delete(gone)
            StandIn.clips.insert(clip(piece, "near.wav", 2, 300) { $0.volume = -9 }, at: 0)
            StandIn.layOut()
            start = originals(["P": piece])
            start["B"] = clip("B", "far.wav", 0, 300)
            await balance()
            StandIn.cut(piece, at: 150, new: "P")
            StandIn.delete(piece)
            await undo()
            expectBack(start, "\(gone) replaced by \(piece), of which the second half is left")
        }

        // A take taken out and put in again, whole or in part, at just the volume the balance gave it but with no Loudness.
        for frames in [300, 200] {
            fresh([clip("A", "near.wav", 0, 300) { $0.volume = -6 }, clip("B", "far.wav", 0, 300) { $0.volume = 9 }])
            await balance()
            expect(StandIn["A"]?.volume == 1 && StandIn["B"]?.volume == 1, "both are balanced to +1: \(StandIn.clips.map(describe))")
            for (old, new, recording) in [("A", "N", "near.wav"), ("B", "P", "far.wav")] {
                let place = StandIn.index(old)!
                StandIn.delete(old)
                StandIn.clips.insert(clip(new, recording, 0, frames) { $0.volume = 1 }, at: place)
                StandIn.layOut()
            }
            let said = await undo()
            expect(StandIn.clips.allSatisfy { $0.volume == 1 }, "\(frames) frames of a take put in again at +1 dB: \(said) \(StandIn.clips.map(describe))")
        }

        // A copy laid where a clip once stood that was left alone.
        for muted in [false, true] {
            fresh([clip("A", "near.wav", 0, 300), clip("B", "far.wav", 0, 300)])
            if muted { copy("A", "U1") { $0.name = "Copy"; $0.row = .connected; $0.volume = -96 } }
            let start = originals(["U2": "A"])
            await balance()
            StandIn.delete("U1")
            copy("A", "U2") { $0.name = "Copy"; $0.row = .connected }
            let said = await undo()
            expect(said == "Put back 3 clips", "a copy laid over its clip\(muted ? ", where a muted one was" : ""): \(said)")
            expectBack(start, "a copy laid over its clip\(muted ? ", where a muted one was" : "")")
        }
        // The same after an echo run, with the muted one gone or only trimmed, and in the storyline.
        for way in ["gone", "trimmed", "in the storyline"] {
            for echoed in [true, false] {
                fresh([clip("A", "near.wav", 0, 300), clip("B", "far.wav", 0, 300)])
                copy("A", "U1") { $0.name = "Copy"; $0.volume = -96; if way != "in the storyline" { $0.row = .connected } }
                let start = originals(["U2": "A"])
                if echoed { await echo(45) } else { await balance() }
                let place = StandIn.index("U1")!
                if way == "trimmed" { StandIn.edit("U1") { $0.frames = 60 } } else { StandIn.delete("U1") }
                copy("A", "U2") { clip in
                    clip.name = "Copy"
                    if way != "in the storyline" { clip.row = .connected }
                    if way == "trimmed" { clip.start = 60; clip.sourceStart += 2; clip.curveOrigin += 2; clip.frames -= 60 }
                }
                if way == "in the storyline" { StandIn.clips.insert(StandIn.clips.removeLast(), at: place); StandIn.layOut() }
                await undo()
                expectBack(start, "a copy where a muted clip was, \(way), after \(echoed ? "an echo run" : "a balance")")
            }
        }

        // Copies above the storyline of two clips that play mostly the same.
        fresh([clip("A", "near.wav", 1, 200) { $0.volume = 5 }, clip("D", "near.wav", 2, 200) { $0.volume = -3; $0.loudness = true; $0.loudnessAmount = 20; $0.loudnessUniformity = 50 }])
        copy("A", "UA") { $0.name = "Copy of A"; $0.row = .connected }
        var start = originals(["UD": "D"])
        await balance()
        copy("D", "UD") { $0.name = "Copy of D"; $0.row = .connected }
        await undo()
        expectBack(start, "a copy laid over its clip, beside a copy of another one of the take")

        // A short piece cut off a copy during the run, before Loudness was set, and a longer copy laid over it. Only the clip
        // that was made from has all of it.
        fresh([clip("B", "near.wav", 2, 300) { $0.volume = -6 }, clip("C", "far.wav", 0, 200)])
        start = originals(["U1": "B", "U2": "B", "U3": "B"])
        await echo(45)
        copy("B", "U1") { $0.name = "Copy"; $0.row = .connected }
        StandIn.afterChanges = (3, { StandIn.cut("U1", at: 36, new: "U2", keepSecond: true) })
        await balance()
        StandIn.afterChanges = nil
        expect(StandIn["U2"]?.loudness == false && StandIn["U2"]?.volume == 1 && StandIn["U1"]?.loudness == true, "a piece cut off before Loudness was set: \(describe(StandIn["U2"]))")
        copy("B", "U3") { $0.name = "Other copy"; $0.row = .connected }
        await undo()
        expectBack(start, "a copy laid over a short piece of another one")

        // A copy laid where one with another Voice Isolation was.
        fresh([clip("A", "near.wav", 2, 300), clip("B", "far.wav", 0, 300)])
        copy("A", "U1") { $0.name = "Copy"; $0.row = .connected }
        start = originals(["U2": "A"])
        await balance()
        for (amount, others) in [(70, ["U1"]), (45, ["A", "B"])] as [(Int, Set<String>)] {
            StandIn.unreachable = others
            await echo(amount)
            StandIn.unreachable = []
        }
        StandIn.delete("U1")
        copy("A", "U2") { $0.name = "Copy"; $0.row = .connected }
        await undo()
        expectBack(start, "a copy laid where one with another Voice Isolation was")

        // A piece slipped to what another clip of the take plays too, with the same setting.
        for second in [false, true] {
            fresh([clip("B", "near.wav", 3, 200) { $0.volume = 9 }, clip("C", "near.wav", 0.5, 300) { $0.volume = 12 }])
            start = originals(["B2": "B"])
            await balance()
            StandIn.cut("B", at: 60, new: "B2", keepSecond: second)
            StandIn.edit("B2") { $0.sourceStart -= 2; $0.curveOrigin -= 2 }
            await undo()
            expectBack(start, "a piece slipped to what another clip plays\(second ? ", the first one" : "")")
        }

        // After a stopped run the same take is put in again, at a volume that is none of those on the way.
        fresh([clip("A", "near.wav", 0, 300) { $0.volume = -9.6 }, clip("B", "far.wav", 0, 300)])
        StandIn.stop = (2, false)
        await balance()
        StandIn.stop = nil
        StandIn.delete("A")
        StandIn.clips.insert(clip("N", "near.wav", 0, 300) { $0.volume = -1.68 }, at: 0)
        StandIn.layOut()
        await undo()
        expect(StandIn["N"]?.volume == -1.68, "the same take put in again at its own volume after a stopped run: \(describe(StandIn["N"]))")

        // After a stopped run the same take is put in again, untouched. What it has is not what the run left halfway.
        for count in [0, 1] {
            fresh([clip("A", "near.wav", 0, 300) { $0.volume = -6 }, clip("B", "far.wav", 0, 300) { $0.volume = -6 }])
            StandIn.stop = (count, false)
            await balance()
            StandIn.stop = nil
            StandIn.delete("A")
            StandIn.clips.insert(clip("N", "near.wav", 0, 300), at: 0)
            StandIn.layOut()
            await undo()
            expect(StandIn["N"]?.volume == 0 && StandIn["B"]?.volume == -6, "the same take put in again after a run stopped at \(count): \(describe(StandIn["N"]))")
        }

        // The same after a run that ended and left the clip at 0 dB, or with its Gain effect at zero. Also when the clip was only
        // made shorter, and the fresh one goes on where it ends.
        for whole in [true, false] {
            for (volume, gain) in [(5.0, nil), (-6, nil), (0, 6)] as [(Double, Double?)] {
                fresh([clip("A", "near.wav", 0, 300) { $0.volume = volume; $0.gain = gain }, clip("B", "far.wav", 0, 300) { $0.volume = 5 }])
                start = originals()
                var other = AudioBalance()
                if gain == nil { other.levels = BalanceLevels(speech: -6.5, limit: -5) }
                _ = await said { try await other.run() }
                expect(gain == nil ? StandIn["A"]?.volume == 0 : StandIn["A"]?.gain == 0, "what the balance leaves: \(describe(StandIn["A"]))")
                if whole { StandIn.delete("A") } else { StandIn.edit("A") { $0.frames = 150 } }
                StandIn.clips.insert(clip("N", "near.wav", whole ? 0 : 5, whole ? 300 : 150), at: whole ? 0 : 1)
                StandIn.layOut()
                start["N"] = StandIn["N"]
                let said = await undo()
                expect(!said.contains("could not be reached"), "the same take put in again: \(said)")
                expectBack(start, "the same take put in again\(whole ? "" : " behind the rest of it") after \(describe(start["A"]))")
            }
        }

        // A copy made a little longer than its original. Another clip of the take has all that it plays.
        fresh([clip("E", "near.wav", 7.5, 98) { $0.volume = 9 }, clip("F", "near.wav", 7, 201) { $0.volume = -6 }])
        start = originals(["E2": "E"])
        await balance()
        copy("E", "E2") { $0.name = "Copy"; $0.row = .connected; $0.frames += 8; $0.sourceStart -= 8.0 / 30; $0.curveOrigin -= 8.0 / 30 }
        await undo()
        expectBack(start, "a copy made longer than its original")

        // A copy of a clip whose Loudness the editor has changed since the balance, or switched off.
        for on in [true, false] {
            fresh([clip("A", "near.wav", 0, 300) { $0.volume = -6 }, clip("B", "far.wav", 0, 300)])
            start = originals(["A2": "A"])
            await balance()
            StandIn.edit("A") { if on { ($0.loudnessAmount, $0.loudnessUniformity) = (50, 60) } else { $0.loudness = false } }
            copy("A", "A2") { $0.name = "Copy"; $0.row = .connected }
            await undo()
            expectBack(start, "a copy of a clip with Loudness \(on ? "changed" : "switched off") by hand")
        }

        // The editor gives a clip a Gain effect after a run that was stopped before its Loudness, and copies a part of it. The
        // same with a song, where a run sets only the volume. A new clip with just the same Gain effect is theirs.
        for (stopped, copied) in [(true, true), (false, true), (false, false)] {
            fresh(talk() + [music("M", at: 0, 300) { $0.volume = -3 }])
            start = originals(copied ? [stopped ? "A2" : "M2": stopped ? "A" : "M"] : [:])
            if stopped { StandIn.stop = (StandIn.clips.filter { $0.row == .main }.count, false) }
            await balance(stopped ? .voices : .music)
            StandIn.stop = nil
            let one = stopped ? "A" : "M"
            expect(StandIn[one]!.volume != start[one]!.volume && !StandIn[one]!.loudness, "what the run leaves: \(describe(StandIn[one]))")
            StandIn.edit(one) { $0.gain = 6 }
            if copied {
                copy(one, one + "2") { $0.name = "Copy"; $0.frames -= 45 }
            } else {
                StandIn.clips.append(music("N", at: 450, 200) { $0.gain = 6 })
                StandIn.layOut()
                start["N"] = StandIn["N"]
            }
            await undo()
            expectBack(start, copied ? "a copy of a \(stopped ? "clip" : "song") that was given a Gain effect by hand" : "a new clip of a song, both given a Gain effect by hand")
        }

        // A take put in again during a run, at just the volume the run gives. The clip it replaces had a Gain effect.
        fresh([clip("D", "near.wav", 3, 112) { $0.volume = 5; $0.gain = -3 }, clip("B", "far.wav", 0, 300)])
        StandIn.afterChanges = (2, {
            StandIn.delete("D")
            StandIn.clips.insert(clip("N", "near.wav", 3, 112) { $0.volume = 1 }, at: 0)
            StandIn.layOut()
        })
        await balance()
        await undo()
        expect(StandIn["N"]?.volume == 1 && StandIn["B"]?.volume == 0, "a take put in again during a run: \(StandIn.clips.map(describe))")

        // The same, where the clip it replaces had Voice Isolation, and another clip of the take begins at the same moment.
        fresh([clip("F", "near.wav", 8, 249) { $0.voiceIsolation = true; $0.isolationAmount = 60 }, clip("E", "near.wav", 8, 180) { $0.volume = 9 }])
        StandIn.afterChanges = (2, {
            StandIn.delete("F")
            StandIn.clips.insert(clip("N", "near.wav", 8, 249) { $0.volume = 1 }, at: 0)
            StandIn.layOut()
        })
        await balance()
        await undo()
        expect(StandIn["N"]?.volume == 1 && StandIn["E"]?.volume == 9, "a take put in again for one with Voice Isolation: \(StandIn.clips.map(describe))")

        // A take is put in again for a clip that had Voice Isolation, Loudness or a Gain effect, balanced, and then copied.
        for kind in 0..<3 {
            fresh([clip("A", "near.wav", 0, 300) { clip in
                clip.volume = 9
                if kind == 0 { (clip.voiceIsolation, clip.isolationAmount) = (true, 60) } else if kind == 1 { (clip.loudnessAmount, clip.loudnessUniformity) = (0, 0) } else { clip.gain = 4 }
            }, clip("B", "far.wav", 0, 300)])
            await balance()
            StandIn.delete("A")
            StandIn.clips.insert(clip("N", "near.wav", 0, 300) { $0.volume = -3 }, at: 0)
            StandIn.layOut()
            start = originals(["N2": "N"])
            start["B"] = nil
            await balance()
            copy("N", "N2") { $0.name = "Copy"; $0.row = .connected }
            await undo()
            expectBack(start, "a copy of a take that was put in again")
        }

        // A piece cut off a clip that Undo had left halfway and another command had seen since. That clip is silenced then.
        fresh([clip("D", "far.wav", 5, 271) { $0.volume = 12 }, clip("A", "near.wav", 0, 200)])
        start = originals(["D2": "D"])
        await balance()
        StandIn.stop = (0, true)
        await undo()
        StandIn.stop = nil
        expect(StandIn["D"].map { $0.volume > 1 && $0.volume < 12 } == true, "Undo stopped halfway: \(describe(StandIn["D"]))")
        await echo(70)
        StandIn.cut("D", at: 60, new: "D2")
        StandIn.edit("D") { $0.volume = -96 }
        await undo()
        expectBack(start, "cut after a stopped Undo and an echo run, one piece silenced")

        // A clip is taken out during a run when it has all it was to get. Its take put in again at the same volume is another.
        fresh([clip("C", "near.wav", 5, 253) { $0.volume = 9 }, clip("B", "far.wav", 0, 300)])
        StandIn.afterChanges = (4, { StandIn.delete("C") })
        await balance()
        StandIn.clips.insert(clip("N", "near.wav", 5, 253) { $0.volume = 1 }, at: 0)
        StandIn.layOut()
        await undo()
        expect(StandIn["N"]?.volume == 1, "a clip taken out during a run, its take put in again: \(describe(StandIn["N"]))")

        // A clip set back by hand, and a fresh one of the same take that then looks like it.
        fresh([clip("A", "near.wav", 0, 300) { $0.volume = -3.4 }, clip("B", "far.wav", 0, 300)])
        await balance()
        StandIn.edit("A") { $0.volume = 0; $0.loudness = false }
        StandIn.clips.append(clip("F", "near.wav", 2, 200))
        StandIn.layOut()
        await undo()
        expect(StandIn["F"]?.volume == 0, "a fresh clip beside one that was set back by hand: \(describe(StandIn["F"]))")
        // A clip that a stopped run left halfway, and a copy of it.
        fresh([clip("A", "near.wav", 0, 300) { $0.volume = -9 }, clip("B", "far.wav", 0, 300)])
        start = originals(["A2": "A"])
        StandIn.stop = (0, true)
        await balance()
        StandIn.stop = nil
        copy("A", "A2")
        await undo()
        expectBack(start, "a copy of a clip that a stopped run left halfway")
    }

    /// A new clip the editor sets by hand is theirs, also after a run that was stopped halfway.
    @MainActor static func newClips() async {
        for stopped in [true, false] {
            fresh(talk() + [music("M", at: 0, 400)])
            if stopped { StandIn.stop = (0, true) }
            await balance(.music)
            StandIn.stop = nil
            let level = StandIn["M"]!.volume
            StandIn.clips.append(music("N", at: 450, 200) { $0.sourceStart = 2; $0.curveOrigin = 2; $0.volume = level - 6 })
            StandIn.layOut()
            let said = await undo()
            expect(said == "Put back 1 clip" && StandIn["M"]?.volume == 0 && StandIn["N"]?.volume == level - 6, "a new clip of the same song\(stopped ? " after a stopped run" : ""): \(said), \(describe(StandIn["N"]))")
        }
        // The run was stopped before it changed anything: nothing to put back, on the new clip neither.
        fresh(talk() + [music("M", at: 0, 400)])
        StandIn.stop = (0, false)
        await balance(.music)
        StandIn.stop = nil
        StandIn.clips.append(music("N", at: 450, 200) { $0.sourceStart = 2; $0.curveOrigin = 2; $0.volume = -9 })
        StandIn.layOut()
        await undo()
        expect(StandIn["M"]?.volume == 0 && StandIn["N"]?.volume == -9, "stopped before the first change: \(describe(StandIn["M"])), \(describe(StandIn["N"]))")
    }

    /// A piece the editor makes longer than the clip was is still a piece of it, and so is one cut from a clip made longer.
    @MainActor static func lengthened() async {
        for (between, by) in [(false, 15), (true, 15), (false, 90)] {
            fresh([clip("A", "near.wav", 0, 300), clip("C", "far.wav", 0, 240)])
            var start = originals(["A2": "A"])
            await balance()
            StandIn.cut("A", at: 150, new: "A2")
            StandIn.edit("A2") { $0.frames += by }
            if between {
                var other = AudioBalance()
                other.levels = BalanceLevels(speech: -9, limit: -8)
                _ = await said { try await other.run() }
            }
            await undo()
            expectBack(start, "a piece made \(by) frames longer\(between ? ", balanced again" : "")")

            fresh([clip("A", "near.wav", 4, 300), clip("C", "far.wav", 0, 240)])
            start = originals(["A2": "A"])
            await balance()
            StandIn.edit("A") { $0.frames += by; $0.sourceStart -= Double(by) / 30; $0.curveOrigin -= Double(by) / 30 }
            StandIn.cut("A", at: 150, new: "A2", keepSecond: true)
            if between { await balance() }
            await undo()
            expectBack(start, "a clip made \(by) frames longer at its start, then cut\(between ? ", balanced again" : "")")
        }
    }

    /// What the editor sets by hand on a piece is theirs. What the balance set on it still goes.
    @MainActor static func handsOnPieces() async {
        // Keyframes of the editor's own, taken off again for one flat volume. The clip had none to go back to.
        for whole in [false, true] {
            fresh(talk())
            StandIn.edit("A") { keyed(&$0, -2, -7) }
            await balance()
            StandIn.cut("A", at: 150, new: "A2")
            StandIn.stop = (0, false)
            await undo()
            StandIn.stop = nil
            StandIn.edit(whole ? "A" : "A2") { $0.keyframed = false; $0.curve = nil; $0.volume = -12 }
            await undo()
            expect(StandIn[whole ? "A" : "A2"].map { $0.volume == -12 && !$0.loudness } == true, "one flat volume in place of the keyframes: \(describe(StandIn[whole ? "A" : "A2"]))")
        }
        // A later balance sets that flat volume, and Undo gives it back.
        fresh(talk())
        StandIn.edit("A") { keyed(&$0, -2, -7) }
        await balance()
        StandIn.edit("A") { $0.keyframed = false; $0.curve = nil; $0.volume = -12 }
        await balance()
        expect(StandIn["A"].map { $0.volume > -12 } == true, "the flat volume is balanced: \(describe(StandIn["A"]))")
        await undo()
        expect(StandIn["A"].map { abs($0.volume + 12) < 0.2 && !$0.loudness } == true, "and comes back: \(describe(StandIn["A"]))")

        // The same on a piece that was moved away: Loudness unticked, or set to something else. The volume and the Gain are
        // still what the balance made of them. A take that was put in anew and has another volume by hand is not touched.
        for (how, moved) in [("unticked", true), ("changed", true), ("changed", false)] {
            fresh([clip("A", "near.wav", 0, 300) { $0.volume = 9; $0.gain = 4 }, clip("B", "far.wav", 0, 300), clip("C", "far.wav", 11, 100)])
            var start = originals(["A2": "A"])
            await balance()
            StandIn.cut("A", at: 180, new: "A2")
            if !moved {
                StandIn.delete("A2")
                StandIn.clips.append(clip("A2", "near.wav", 6, 120) { $0.volume = -3; $0.gain = 0; $0.loudness = true })
            }
            let piece = StandIn["A2"]!
            StandIn.clips.removeAll { $0.id == "A2" }
            StandIn.clips.append(piece)
            StandIn.layOut()
            StandIn.edit("A2") { if how == "unticked" { $0.loudness = false } else { ($0.loudnessAmount, $0.loudnessUniformity) = (50, 60) } }
            let left = StandIn["A2"]!
            if !moved { start["A2"] = left }
            await undo()
            expect(StandIn["A2"].map { $0.volume == start["A2"]!.volume && $0.gain == start["A2"]!.gain && $0.loudness == left.loudness && $0.loudnessAmount == left.loudnessAmount } == true,
                   "\(moved ? "a piece moved away" : "a take put in anew"), its Loudness \(how) by hand: \(describe(StandIn["A2"]))")
            start["A2"] = nil
            expectBack(start, "the rest of that timeline")
        }

        // Loudness set by hand on a piece stays. Its volume was the balance's, and goes back.
        fresh(talk())
        await balance()
        StandIn.cut("A", at: 150, new: "A2")
        StandIn.edit("A2") { $0.loudnessAmount = 80; $0.loudnessUniformity = 40 }
        await undo()
        expect(StandIn["A2"].map { $0.volume == 0 && $0.loudness && $0.loudnessAmount == 80 } == true, "Loudness set by hand on a piece: \(describe(StandIn["A2"]))")
    }

    /// A 2.x balance switched Loudness off and noted no Amount. A 3.x balance on top of it must not lose that Amount.
    @MainActor static func olderRecord() async {
        fresh(talk().map { clip in
            var clip = clip
            (clip.volume, clip.loudnessAmount, clip.loudnessUniformity) = (9, 0, 100)
            return clip
        })
        var start = originals()
        for id in start.keys { start[id]!.volume = 12; start[id]!.loudness = true }
        MixUndoRecord(project: StandIn.project, date: Date(), entries: StandIn.clips.map { MixUndoEntry(id: $0.id, name: $0.name, volume: 12, gain: nil, loudness: true) }).save()
        await balance()
        await undo()
        expectBack(start, "2.x, 3.x, Undo")

        // The same footage twice, the second set by hand to just what a balance gives the first. A record from before 3.4.2
        // does not name the clips that were left alone, so there only a piece is known, and never a copy.
        fresh(talk())
        await balance()
        let given = StandIn["A"]!
        for echoed in [true, false] {
            fresh(talk() + [clip("X", "near.wav", 0, 300) { clip in
                (clip.volume, clip.loudness, clip.loudnessAmount, clip.loudnessUniformity) = (given.volume, given.loudness, given.loudnessAmount, given.loudnessUniformity)
                (clip.voiceIsolation, clip.isolationAmount) = (true, 30)
            }])
            start = originals(["B2": "B"])
            await balance()
            if echoed { await echo(45) }
            var old = record!
            expect(!old.entries.contains { $0.id == "X" }, "the clip set by hand is left alone")
            old.seen = nil
            for index in old.entries.indices {
                (old.entries[index].balanced, old.entries[index].balancedMedia, old.entries[index].balancedStart, old.entries[index].balancedSeconds) = (nil, nil, nil, nil)
                (old.entries[index].isolationEarlier, old.entries[index].keyed) = (nil, nil)
            }
            old.save()
            // Where a clip lay is known to such a record from an echo run alone, and so are its pieces: one that stands where
            // it was cut, and one from the middle that was moved.
            if echoed {
                start["C2"] = start["C"]
                start["C3"] = start["C"]
                StandIn.cut("B", at: 100, new: "B2")
                StandIn.cut("C", at: 180, new: "C3")
                StandIn.cut("C", at: 60, new: "C2")
                StandIn.clips.insert(StandIn.clips.remove(at: StandIn.index("C2")!), at: 0)
                StandIn.layOut()
            }
            let said = await undo()
            expect(said == "Put back \(echoed ? 6 : 3) clips", "3.3.0, Undo: \(said)")
            expectBack(start, "3.3.0\(echoed ? " with an echo run" : ""), Undo")

            // Balanced once more with nothing to change, such a record knows what the others know, and every piece goes back.
            fresh(talk())
            start = originals(["B2": "B"])
            await balance()
            old.entries = record!.entries
            for index in old.entries.indices {
                (old.entries[index].balanced, old.entries[index].balancedMedia, old.entries[index].balancedStart, old.entries[index].balancedSeconds) = (nil, nil, nil, nil)
                old.entries[index].keyed = nil
            }
            old.save()
            var now = await balance()
            expect(now == "Audio already balanced. Nothing changed.", "3.3.0, balanced once more: \(now)")
            StandIn.cut("B", at: 100, new: "B2")
            now = await undo()
            expect(now == "Put back 4 clips", "3.3.0, balanced once more, cut, Undo: \(now)")
            expectBack(start, "3.3.0, balanced once more, cut, Undo")
        }
    }

    /// A clip as 2.5 or 2.6 left it: evened out inside, with the line it was given on record.
    @MainActor static func evened(_ ids: [String]) {
        var entries = [MixUndoEntry]()
        for id in ids {
            StandIn.edit(id) { keyed(&$0, 12, 3) }
            let clip = StandIn[id]!
            var entry = MixUndoEntry(id: id, name: clip.name, volume: 0, gain: nil, loudness: false)
            (entry.rides, entry.media, entry.sourceStart, entry.sourceSeconds) = (true, clip.mediaKey, clip.sourceStart, Double(clip.frames) / 30)
            entry.line = clip.curve!.points.flatMap { [$0.time, $0.level] }
            entries.append(entry)
        }
        MixUndoRecord(project: StandIn.project, date: Date(), entries: entries).save()
    }

    /// Volume lines of 2.5 and 2.6 stay the balancer's own until they are really off the clip.
    @MainActor static func evenedLines() async {
        fresh(talk())
        let start = originals(["A2": "A", "C2": "C"])
        evened(["A", "C"])
        await balance()
        expect(StandIn["A"]?.keyframed == false && StandIn["C"]?.keyframed == false, "the lines are taken off")
        await undo()
        expectBack(start, "evened out, voices, Undo")

        // What is changed first is the volume of B, then come the lines.
        for late in [false, true] {
            for again in [false, true] {
                fresh(talk())
                evened(["A", "C"])
                StandIn.stop = (2, late)
                await balance()
                StandIn.stop = nil
                if again {
                    await balance()
                    expect(!StandIn.clips.contains(where: \.keyframed), "stopped, then balanced to the end: \(StandIn.clips.map(describe))")
                }
                await undo()
                expectBack(start, "evened out, voices stopped\(again ? ", voices" : ""), Undo")
            }
        }
        fresh(talk())
        evened(["A", "C"])
        StandIn.unreachable = ["C"]
        await balance()
        StandIn.unreachable = []
        await undo()
        expectBack(start, "evened out, one clip out of reach, Undo")

        // Pieces: one with speech, one with the pause between two phrases and nothing else.
        fresh(talk())
        evened(["A", "C"])
        StandIn.cut("A", at: 150, new: "A2")
        StandIn.cut("C", at: 222, new: "C2")
        await balance()
        await undo()
        expectBack(start, "evened out, cut, voices, Undo")
    }

    /// The editor's own volume keyframes stay theirs, and what a balance set on such a clip is still undone.
    @MainActor static func keyframedByHand() async {
        fresh(talk())
        StandIn.edit("A") { keyed(&$0); $0.gain = 4 }
        var start = originals()
        await balance()
        expect(StandIn["A"]?.loudness == true && StandIn["A"]?.keyframed == true && StandIn["A"]?.gain == 0, "Loudness is set, the keyframes stay: \(describe(StandIn["A"]))")
        StandIn.unreachable = ["A"]
        var said = await undo()
        expect(said.hasPrefix("Put back 2 clips. 1 could not be reached: IMG_1."), "a clip with keyframes that cannot be reached is named: \(said)")
        StandIn.unreachable = []
        said = await undo()
        expect(said == "Put back 1 clip", "and is put back by the next Undo: \(said)")
        expectBack(start, "keyframes of the editor's, out of reach, Undo twice")

        fresh(talk())
        for id in ["A", "B", "C"] { StandIn.edit(id) { keyed(&$0) } }
        start = originals()
        await balance()
        said = await undo()
        expect(said == "Put back 3 clips", "with keyframes on every clip: \(said)")
        expectBack(start, "keyframes on every clip")
    }

    /// Voice Isolation the echo command set goes off every piece again, whatever ran in between.
    @MainActor static func echoPieces() async {
        for last in ["undo", "0", "70"] {
            fresh(talk())
            let start = originals(["A2": "A"])
            await echo(45)
            StandIn.cut("A", at: 150, new: "A2")
            await balance()
            if last == "undo" { await undo(); expectBack(start, "echo, cut, voices, Undo") }
            else {
                await echo(Int(last)!)
                expect(StandIn["A2"].map { last == "0" ? !$0.voiceIsolation : $0.isolationAmount == 70 } == true, "echo, cut, voices, echo \(last): \(describe(StandIn["A2"]))")
            }
        }
        // The other way round: the pieces of a balanced clip, put on record by an echo run.
        fresh(talk())
        var start = originals(["A2": "A"])
        await balance()
        StandIn.cut("A", at: 150, new: "A2")
        await echo(45)
        await undo()
        expectBack(start, "voices, cut, echo, Undo")

        // A second run at another Amount leaves a piece alone that was turned down as background.
        fresh(talk())
        start = originals(["A2": "A"])
        start["A2"]!.volume = -15
        await echo(45)
        StandIn.cut("A", at: 150, new: "A2")
        StandIn.edit("A2") { $0.volume = -15 }
        await echo(70)
        expect(StandIn["A"]?.isolationAmount == 70 && StandIn["A2"]?.isolationAmount == 45, "the piece turned down is left alone")
        let said = await undo()
        expect(said == "Put back 4 clips", "echo at two Amounts, Undo: \(said)")
        expectBack(start, "echo at two Amounts, Undo")
    }

    /// An echo run that changes nothing says why, and an Amount typed close to the one there is still set.
    @MainActor static func echoMessages() async {
        fresh(talk().map { clip in var clip = clip; (clip.voiceIsolation, clip.isolationAmount) = (true, 60); return clip })
        var said = await echo(45)
        expect(said == "Nothing changed. 3 clips left alone: Voice Isolation already on.", "the editor's own Voice Isolation everywhere: \(said)")
        fresh(talk().enumerated().map { index, clip in var clip = clip; clip.volume = -15 - Double(index); return clip })
        said = await echo(45)
        expect(said == "Nothing changed. 3 clips left alone: turned down as background.", "every clip turned down: \(said)")
        StandIn.edit("A") { $0.voiceIsolation = true; $0.volume = 0; $0.isolationAmount = 45 }
        said = await echo(45)
        expect(said == "Nothing changed. 3 clips left alone, most of them: turned down as background.", "two reasons: \(said)")

        fresh(talk())
        await echo(45)
        said = await echo(45)
        expect(said == "Every dialogue clip already has Voice Isolation 45. Nothing changed.", "the same Amount again: \(said)")
        StandIn.edit("C") { $0.volume = -15 }
        said = await echo(45)
        expect(said == "Nothing changed. 2 clips already at 45, 1 clip left alone: turned down as background.", "the same Amount, one clip turned down since: \(said)")
        said = await echo(43)
        expect(said.hasPrefix("Reduced echo on 2 clips") && StandIn["A"]?.isolationAmount == 43, "two points less: \(said)")
        await echo(0)
        said = await echo(0)
        expect(said == "No clip has Voice Isolation from this command. Nothing changed.", "off, twice: \(said)")

        // "Every dialogue clip" is only said when every clip that can be one was heard.
        fresh(talk() + [clip("L", "gone.wav", 0, 90) { $0.name = "Lost" }, music("M", at: 60, 330) { $0.media = recordings["gone.wav"] }])
        await echo(45)
        said = await echo(45)
        expect(said == "Nothing changed. 3 clips already at 45, 1 clip left alone: missing file.", "one recording is missing: \(said)")
        fresh([clip("H", "music.wav", 0, 300), clip("L", "gone.wav", 0, 90), clip("K", "gone.wav", 0, 90)])
        said = await echo(45)
        expect(said == "This timeline has no dialogue to work on. 2 clips left alone: missing file.", "nothing but clips without a recording: \(said)")
        let there = talk().map { EchoReduction.Line(clip: $0) }
        func unread(_ change: (inout MixClip) -> Void) -> [EchoReduction.Line] {
            EchoReduction.unread([clip("U", "near.wav", 0, 90) { $0.name = "Shut"; change(&$0) }] + talk(), levels: Dictionary(uniqueKeysWithValues: talk().map { ($0.id, ClipLevels(peak: -6, trimmedPeak: -8, loud: -20, floor: -50, count: 200, spread: 0)) }),
                                 offline: [], unreadable: ["Shut"], frameSeconds: 1.0 / 30)
        }
        for (change, wanted) in [({ _ in }, "3 clips already at 45, 1 clip left alone: unreadable file."), ({ $0.nested = true }, "3 clips already at 45, 1 clip left alone: clips inside a clip."),
                                 ({ $0.name = "Slow"; $0.retimed = true }, "3 clips already at 45, 1 clip left alone: speed change."), ({ $0.volume = -60 }, nil), ({ $0.audioOnly = true }, nil), ({ $0.role = "music" }, nil)] as [((inout MixClip) -> Void, String?)] {
            said = EchoReduction.unchanged(there + unread(change), amount: 45)
            expect(said == (wanted.map { "Nothing changed. " + $0 } ?? "Every dialogue clip already has Voice Isolation 45. Nothing changed."), "a clip that could not be heard: \(said)")
        }
    }

    /// A clip that cannot be listened to is not one without speech. The report names it and says why, and names the files
    /// that could not be read too.
    @MainActor static func echoUnheard() async {
        func run(_ clips: [MixClip]) async -> (said: String, report: String) {
            let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Audio Balance Reports")
            try? FileManager.default.removeItem(at: folder)
            fresh(clips)
            var echo = EchoReduction()
            (echo.amount, echo.language) = (45, "xx")
            let said = await said { try await echo.run() }
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasSuffix(" echo.txt") }
            return (said, files.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "no report")
        }
        let voice = clip("V", "near.wav", 0, 300) { $0.name = "vo1"; $0.row = .connected; $0.start = 10; $0.audioOnly = true }
        let ran = await run(talk() + [clip("P", "shot.wav", 0, 90) { $0.name = "Product" }, voice, clip("S", "near.wav", 3, 90) { $0.name = "Slow"; $0.retimed = true }])
        expect(ran.said.contains("1 left alone (speed change)") || ran.said.contains(", speed change)"), "a speed change that hides what a clip plays: \(ran.said)")
        expect(ran.report.contains("1 clip: " + MixPlanner.unfollowed) && ran.report.contains("  Slow\n"), "the echo report names a clip whose speed change hides what it plays: \(ran.report)")
        expect(ran.said.hasPrefix("Reduced echo on 3 clips"), "with two clips that cannot be listened to: \(ran.said)")
        expect(ran.report.contains("1 clip: could not be listened to, left alone (") && ran.report.contains("1 clip: could be someone talking, but could not be listened to, left alone (") && !ran.report.contains("no speech heard"),
               "the echo report says what could not be listened to: \(ran.report)")
        let compound = clip("N", "near.wav", 0, 90) { $0.name = "Compound" }
        let report = EchoReport.text(project: "Test", finding: EchoFinding(), amount: 45, lines: [], failed: [], notes: [], offline: ["Lost"], unreadable: ["Shut"], nested: [compound], rate: 30, origin: 108_000, dropFrame: false)
        for line in ["Media not found for: Lost", "1 clip holds other clips (compound, multicam or synchronized), which are not changed from here. Open it in Final Cut and run Reduce Project Echo on the clips inside:",
                     "    01:00:00:00  Compound", "Could not read the sound of: Shut. The files are there."] { expect(report.contains(line), "the echo report has “\(line)”: \(report)") }
        let alone = await run([clip("H", "music.wav", 0, 300), voice])
        expect(alone.said.hasPrefix("This timeline has no dialogue to work on. 1 sound clip could not be listened to: ") && StandIn.changes == 0, "only a voice-over that cannot be listened to: \(alone.said)")
    }

    /// A stopped echo run has no claim on the clips it never got to.
    @MainActor static func stoppedEcho() async {
        for late in [false, true] {
            fresh(talk())
            var start = originals(["A2": "A"])
            StandIn.stop = (1, late)
            var said = await echo(45)
            StandIn.stop = nil
            expect(said == "Stopped." && StandIn["A"]?.voiceIsolation == true && StandIn["C"]?.voiceIsolation == false, "stopped after the first clip: \(said)")
            StandIn.edit("C") { $0.voiceIsolation = true; $0.isolationAmount = 60 }
            (start["C"]!.voiceIsolation, start["C"]!.isolationAmount) = (true, 60)
            said = await echo(45)
            expect(StandIn["C"]?.isolationAmount == 60 && StandIn["B"]?.isolationAmount == 45, "the next echo run leaves the editor's own setting alone: \(said)")
            await undo()
            expectBack(start, "echo stopped, the editor's own Voice Isolation, Undo")

            // Stopped on the way from one Amount to another, then cut: the pieces have the old one or the new one.
            fresh(talk())
            start = originals(["A2": "A", "B2": "B", "C2": "C"])
            await echo(45)
            StandIn.stop = (1, late)
            said = await echo(70)
            StandIn.stop = nil
            for id in ["A", "B", "C"] { StandIn.cut(id, at: 100, new: id + "2") }
            await undo()
            expectBack(start, "echo at 45, stopped on the way to 70, cut, Undo")

            // The same with a balance in between, which writes an entry of its own for each clip.
            fresh(talk())
            start = originals(["A2": "A", "B2": "B", "C2": "C"])
            await echo(45)
            StandIn.stop = (1, late)
            await echo(70)
            StandIn.stop = nil
            await balance()
            for id in ["A", "B", "C"] { StandIn.cut(id, at: 100, new: id + "2") }
            await undo()
            expectBack(start, "echo at 45, stopped on the way to 70, balanced, cut, Undo")
        }
    }

    /// A balance that was stopped. What the editor does from then on with the clips it never got to is the editor's.
    @MainActor static func stoppedBalance() async {
        for late in [false, true] {
            // Stopped at the second of three clips. The third is turned down by hand, and then the run's work is taken off again.
            fresh(talk())
            var start = originals()
            StandIn.stop = (1, late)
            var said = await balance()
            StandIn.stop = nil
            expect(said == "Stopped." && Set(record?.entries.map(\.id) ?? []) == ["A", "B"], "on record are the clips it got to: \(said) \(record?.entries.map(\.id) ?? [])")
            StandIn.edit("C") { $0.volume = -9 }
            start["C"]!.volume = -9
            said = await undo()
            expect(said == "Put back 1 clip", "stopped, one clip turned down by hand, Undo: \(said)")
            expectBack(start, "stopped, one clip turned down by hand, Undo")
            expect(record == nil, "nothing is left on record")

            // The same on top of a balance that ended. What the clips had before that one stays on record.
            fresh(talk())
            start = originals(["C2": "C"])
            await balance()
            var other = AudioBalance()
            other.levels = BalanceLevels(speech: -9, limit: -8)
            StandIn.stop = (1, late)
            said = await self.said { try await other.run() }
            StandIn.stop = nil
            StandIn.cut("C", at: 100, new: "C2")
            said = await undo()
            expect(said == "Put back 4 clips", "balanced, stopped at other levels, cut, Undo: \(said)")
            expectBack(start, "balanced, stopped at other levels, cut, Undo")

            // The song was in hand when the music was stopped. It is taken out and put in again, or its first bars are used
            // elsewhere, at a level on the way between the one it had and the one it was to get.
            for (way, voices) in [("whole", false), ("whole", true), ("first bars", false)] {
                fresh(talk() + [music("M", at: 60, 330) { $0.volume = -6 }])
                start = originals()
                StandIn.stop = (0, late)
                await balance(.music)
                StandIn.stop = nil
                if voices { await balance() }
                if way == "whole" { StandIn.delete("M") } else { StandIn.edit("M") { $0.start += 60; $0.frames -= 60; $0.sourceStart += 2; $0.curveOrigin += 2 } }
                StandIn.clips.append(music("N", at: way == "whole" ? 60 : 450, way == "whole" ? 330 : 60) { $0.volume = -9 })
                start["N"] = StandIn["N"]
                said = await undo()
                expectBack(start, "music stopped\(voices ? ", voices balanced" : ""), the song put in again (\(way)): \(said)")
            }

            // The same with talk, put in again a little louder than it was.
            fresh([clip("A", "near.wav", 0, 300) { $0.volume = -6 }, clip("B", "far.wav", 0, 300) { $0.volume = -12 }])
            StandIn.stop = (1, late)
            await balance()
            StandIn.stop = nil
            StandIn.delete("B")
            StandIn.clips.append(clip("P", "far.wav", 0, 300) { $0.volume = -3 })
            StandIn.layOut()
            await undo()
            expect(StandIn["A"]?.volume == -6 && StandIn["P"]?.volume == -3, "stopped, a take put in again at -3: \(StandIn.clips.map(describe))")
        }

        // After a stopped run a part of the take is put in at the volume a balance gives. The next balance finds it there.
        fresh([clip("C", "near.wav", 3, 227) { $0.volume = 9 }, clip("B", "far.wav", 0, 300)])
        StandIn.stop = (0, false)
        await balance()
        StandIn.stop = nil
        StandIn.clips.append(clip("N", "near.wav", 5, 150) { $0.volume = 1 })
        StandIn.layOut()
        await balance()
        await undo()
        expect(StandIn["N"]?.volume == 1 && StandIn["C"]?.volume == 9, "stopped, a take put in at +1, balanced, Undo: \(StandIn.clips.map(describe))")

        // Undo is stopped when a clip has its volume back and still its Loudness. The take is put in again as the balance left it.
        fresh([clip("C", "near.wav", 5.5, 207) { $0.volume = 9 }, clip("B", "far.wav", 0, 300)])
        await balance()
        StandIn.stop = (1, false)
        await undo()
        StandIn.stop = nil
        StandIn.delete("C")
        StandIn.clips.insert(clip("N", "near.wav", 5.5, 207) { $0.volume = 1 }, at: 0)
        StandIn.layOut()
        await undo()
        expect(StandIn["N"]?.volume == 1 && StandIn["B"]?.volume == 0, "Undo stopped, a take put in again at +1, Undo: \(StandIn.clips.map(describe))")

        // Stopped while the view is lined up for the Loudness, with the clips on record already: none was changed.
        let ready = [clip("A", "near.wav", 0, 300) { $0.volume = 1 }, clip("B", "far.wav", 0, 300) { $0.volume = 1 }]
        fresh(ready)
        StandIn.stopLiningUp = 2
        var said = await balance()
        expect(said == "Stopped." && StandIn.stopLiningUp == nil && StandIn.changes == 0 && begun.isEmpty && record == nil, "stopped while lining up: \(said) \(begun) \(record?.entries.count ?? 0) on record")
        // And the same with a clip that could not be reached to the end.
        fresh(talk())
        var start = originals()
        StandIn.unreachable = ["C"]
        said = await balance()
        StandIn.unreachable = []
        expect(said == "Balanced 2 clips. 1 could not be reached, see the report." && record?.entries.contains { $0.id == "C" } == false, "a clip out of reach is not on record: \(said)")
        StandIn.edit("C") { $0.volume = -9 }
        start["C"]!.volume = -9
        said = await undo()
        expect(said == "Put back 2 clips", "a clip out of reach, turned down by hand, Undo: \(said)")
        expectBack(start, "a clip out of reach, turned down by hand, Undo")
        // The same with a Gain effect the editor gives it while the run is at work.
        fresh(talk())
        start = originals()
        (start["C"]!.gain, start["C"]!.volume) = (-4, 2)
        StandIn.unreachable = ["C"]
        StandIn.afterChanges = (1, { StandIn.edit("C") { $0.gain = -4 } })
        await balance()
        StandIn.unreachable = []
        StandIn.edit("C") { $0.volume = 2 }
        await undo()
        expectBack(start, "a clip out of reach, set by hand during the run and after it, Undo")
    }

    /// The editor clicks a clip just when the timeline is copied, and the copy holds that clip alone. With a click on anything
    /// that is no clip of the storyline it is no timeline at all.
    @MainActor static func clicks() async {
        let song = music("M", at: 100, 330)
        fresh(talk() + [song])
        let start = originals()
        // With nothing for the command to do on the clicked clip there would be no second reading that shows it.
        StandIn.clicked = (1, "A")
        let music = await balance(.music)
        expect(music.hasPrefix("The timeline was edited while ") && StandIn.changes == 0 && record == nil, "a click on a clip of talk at the first reading of a music balance: \(music)")
        await balance()
        let set = originals()
        for id in ["C", "nothing"] {
            for reading in 1...4 {
                fresh(talk() + [song])
                StandIn.clicked = (reading, id)
                var said = await balance()
                if reading == 1, id == "C" {
                    // Nobody knows yet what there should be. The next reading comes before the first change and shows it.
                    expect(said == "The timeline was edited while the balance was reading it, so nothing was changed. Choose the command again." && StandIn.changes == 0 && record == nil, "a click at the first reading: \(said)")
                    said = await balance()
                }
                expect(said.hasPrefix("Balanced 3 clips. Report"), "a click on \(id) at reading \(reading) of a balance: \(said)")
                expectBack(set, "a click on \(id) at reading \(reading) of a balance")

                StandIn.clicked = (reading, id)
                said = await balance()
                expect(said == "Audio already balanced. Nothing changed.", "a click on \(id) at reading \(reading) of a second balance: \(said)")

                StandIn.clicked = (reading, id)
                said = await undo()
                expect(said == "Put back 3 clips" && record == nil, "a click on \(id) at reading \(reading) of Undo: \(said)")
                expectBack(start, "a click on \(id) at reading \(reading) of Undo")

                StandIn.clicked = (reading, id)
                said = await echo(45)
                if reading == 1, id == "C" {
                    expect(said.hasPrefix("The timeline was edited while ") && StandIn.changes == 0 && record == nil, "a click at the first reading of the echo command: \(said)")
                    said = await echo(45)
                }
                expect(said.hasPrefix("Reduced echo on 3 clips with Voice Isolation 45. Report"), "a click on \(id) at reading \(reading) of the echo command: \(said)")
                await undo()
                expectBack(start, "a click on \(id) at reading \(reading) of the echo command, Undo")
            }
        }
    }

    /// Between a reading and the changes that follow it the editor deletes a clip or puts one in. The driver goes by name and
    /// place, so what was meant for one clip lands on another. Undo brings all of them back, also when the run was stopped.
    @MainActor static func astray() async {
        func row() -> [MixClip] { [("A", 0.0), ("B", -6), ("C", -10), ("D", 0), ("E", 3)].enumerated().map { place, one in clip(one.0, "near.wav", Double(place) * 3, 150) { $0.volume = one.1 } } }
        func away() { StandIn.delete("A") }
        func new() { StandIn.clips.insert(clip("N", "near.wav", 15, 150), at: 1); StandIn.layOut() }
        let ways: [(String, () -> Void)] = [("a clip deleted", away), ("a clip put in", new), ("a clip cut", { StandIn.cut("B", at: 70, new: "B2", keepSecond: true) })]
        for (what, edit) in ways {
            for (name, from) in [("a balance", 2), ("its Loudness", 3), ("an echo run", 2)] {
                // Not stopped, stopped while the next reading is taken, and stopped at the third and the second change after the edit.
                for stopped in 0...3 {
                    fresh(row())
                    var start = originals(["B2": "B"])
                    start["N"] = clip("N", "near.wav", 15, 150)
                    StandIn.afterReading = (from, edit)
                    if stopped == 1 { StandIn.stopReading = from + 1 }
                    if stopped > 1 { StandIn.stop = ((name == "its Loudness" ? 5 : 0) + 4 - stopped, true) }
                    let ran = name == "an echo run" ? await echo(45) : await balance(), log = StandIn.log
                    (StandIn.stop, StandIn.stopReading, StandIn.afterReading) = (nil, nil, nil)
                    expect(stopped == 0 || ran == "Stopped.", "\(what) during \(name), stopped: \(ran)")
                    let here = StandIn.clips
                    await undo()
                    expectBack(start, "\(what) during \(name)\(["", ", stopped at the next reading", ", stopped on the way", ", stopped early on the way"][stopped]) \(log), Undo")
                    // A clip that has gone stays on record: it can come back.
                    expect(record?.entries.allSatisfy { $0.id == "A" && StandIn["A"] == nil } ?? true, "\(what) during \(name): nothing else is left on record: \(record?.entries.map(\.id) ?? [])")
                    // The same with one more run before Undo.
                    guard stopped < 2 else { continue }
                    StandIn.clips = here
                    fresh(row())
                    StandIn.afterReading = (from, edit)
                    if stopped == 1 { StandIn.stopReading = from + 1 }
                    if name == "an echo run" { await echo(45) } else { await balance() }
                    (StandIn.stopReading, StandIn.afterReading) = (nil, nil)
                    if name == "an echo run" { await echo(45) } else { await balance() }
                    await undo()
                    expectBack(start, "\(what) during \(name)\(stopped == 1 ? ", stopped" : ""), run once more, Undo")
                }
            }
            // During Undo, with clips in the row that no command has ever changed.
            for stopped in [false, true] {
                fresh(row().map { var clip = $0; if ["C", "E"].contains(clip.id) { (clip.volume, clip.loudness, clip.loudnessAmount, clip.loudnessUniformity) = (1, true, 36, 100) }; return clip })
                var start = originals(["B2": "B"])
                start["N"] = clip("N", "near.wav", 15, 150)
                await balance()
                expect(record?.entries.contains { ["C", "E"].contains($0.id) } == false, "two clips are as a balance would set them: \(record?.entries.map(\.id) ?? [])")
                StandIn.afterReading = (1, edit)
                if stopped { StandIn.stopReading = 2 }
                await undo()
                (StandIn.stopReading, StandIn.afterReading) = (nil, nil)
                if stopped { await undo() }
                expectBack(start, "\(what) during Undo\(stopped ? ", stopped, Undo once more" : "")")
                expect(record?.entries.allSatisfy { $0.id == "A" && StandIn["A"] == nil } ?? true, "\(what) during Undo: nothing else is left on record: \(record?.entries.map(\.id) ?? [])")
            }
        }
        // A clip put in with a volume of its own, just before Loudness or Voice Isolation is set. It keeps the volume.
        for (name, from) in [("its Loudness", 3), ("an echo run", 2)] {
            fresh(row())
            let own = clip("N", "near.wav", 15, 150) { $0.volume = -1.7 }
            var start = originals()
            start["N"] = own
            StandIn.afterReading = (from, { StandIn.clips.insert(own, at: 1); StandIn.layOut() })
            if name == "an echo run" { await echo(45) } else { await balance() }
            StandIn.afterReading = nil
            expect(StandIn["N"].map { $0.loudness || $0.voiceIsolation } == true, "a clip with its own volume put in during \(name) got what was meant for another: \(describe(StandIn["N"]))")
            await undo()
            expectBack(start, "a clip with its own volume put in during \(name)")
        }
        // A copy of a balanced clip, put in just before Voice Isolation is set. It goes back to what its original had.
        fresh(row())
        let before = originals(["N": "C"])
        await balance()
        StandIn.afterReading = (2, { var copy = StandIn["C"]!; copy.id = "N"; StandIn.clips.insert(copy, at: 1); StandIn.layOut() })
        await echo(45)
        StandIn.afterReading = nil
        expect(StandIn["N"].map { $0.voiceIsolation && $0.loudness } == true, "a copy put in during an echo run got what was meant for another: \(describe(StandIn["N"]))")
        await undo()
        expectBack(before, "a copy of a balanced clip put in during an echo run")
        // Stopped with nothing astray. What the editor sets by hand from then on is theirs, also where it looks like a step.
        fresh(row())
        StandIn.stop = (2, false)
        await balance()
        StandIn.stop = nil
        StandIn.edit("D") { $0.volume = 7 }
        StandIn.edit("E") { ($0.volume, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (4, true, 50, 60) }
        await undo()
        expect(StandIn["D"]?.volume == 7 && StandIn["E"]?.volume == 4 && StandIn["E"]?.loudnessAmount == 50 && StandIn["A"]?.volume == 0 && StandIn["B"]?.volume == -6, "set by hand after a stop: \(StandIn.clips.map(describe))")
    }

    /// The same with clips of uneven lengths, where the driver often finds nobody in a place, or somebody by the end.
    @MainActor static func astrayUneven() async {
        func row(_ volumes: [Double], _ frames: [Int]) -> [MixClip] {
            volumes.enumerated().map { place, volume in clip(["A", "B", "C", "D", "E", "F"][place], "near.wav", Double(place) * 3, frames[place]) { $0.volume = volume } }
        }
        func move(_ id: String, to index: Int) { StandIn.clips.insert(StandIn.clips.remove(at: StandIn.index(id)!), at: index); StandIn.layOut() }
        for frames in [[150, 150, 150, 150, 150, 150], [150, 90, 180, 120, 150, 100]] {
            // A clip is cut out and pasted further back, and gets what was meant for the one that stood there as well.
            for (name, from) in [("a balance", 2), ("its Loudness", 3), ("an echo run", 2)] {
                for place in 1...4 {
                    fresh(row([5, -6, -10, -3, 7, 9], frames))
                    let start = originals(["B2": "B"])
                    if name == "an echo run" { await balance() }
                    StandIn.afterReading = (from, { StandIn.edit("B") { $0.id = "B2" }; move("B2", to: place) })
                    if name == "an echo run" { await echo(45) } else { await balance() }
                    StandIn.afterReading = nil
                    await undo()
                    expectBack(start, "cut out and pasted at place \(place) during \(name), lengths \(frames)")
                }
            }
            // A clip is moved to the front, or replaced further back. Another one ends just where it ended.
            for late in [false, true] {
                for at in 0...5 {
                    for (what, edit) in [("moved to the front", { move("D", to: 0) }), ("replaced further back", { StandIn.delete("A"); StandIn.clips.insert(clip("N", "near.wav", 17, 150), at: 2); StandIn.layOut() })] as [(String, () -> Void)] {
                        fresh(row([5, -6, -10, -3, 7, 9], frames))
                        var start = originals()
                        start["N"] = clip("N", "near.wav", 17, 150)
                        StandIn.afterReading = (2, edit)
                        if at > 0 { StandIn.stop = (at, late) }
                        await balance()
                        let log = StandIn.log
                        (StandIn.stop, StandIn.afterReading) = (nil, nil)
                        await undo()
                        expectBack(start, "a clip \(what)\(at > 0 ? ", stopped at \(at)\(late ? " late" : "")" : ""), lengths \(frames), \(log)")
                    }
                }
            }
        }
        // What one clip got of the next one's change is just what it was to get itself.
        fresh(row([0, -6, -10, 0, 3, 5], [150, 90, 180, 120, 150, 100]))
        var start = originals()
        start["N"] = clip("N", "near.wav", 15, 150)
        StandIn.betweenChanges = (3, { StandIn.clips.insert(clip("N", "near.wav", 15, 150), at: 1); StandIn.layOut() })
        StandIn.stop = (5, true)
        await balance()
        (StandIn.stop, StandIn.betweenChanges) = (nil, nil)
        await balance()
        await undo()
        expectBack(start, "a part that looks like a clip's own change")

        // Loudness by hand, with the Amount a balance gives and another Uniformity.
        fresh(row([1, 1, 1, 1, 1, 1], [150, 90, 180, 120, 150, 100]).map { var clip = $0; (clip.loudness, clip.loudnessAmount, clip.loudnessUniformity) = (true, 36, 40); return clip })
        start = originals()
        StandIn.betweenChanges = (2, { StandIn.delete("A") })
        StandIn.stopReading = 3
        await balance()
        (StandIn.stopReading, StandIn.betweenChanges) = (nil, nil)
        await echo(45)
        await undo()
        expectBack(start, "Loudness by hand with another Uniformity")

        // Undo sets exact volumes with the slider, from the middle on. Stopped there, a clip it took for another one stays loud.
        for at in 0...8 {
            fresh(row([-23.2, -7.3, 2.6, -14.8], [150, 150, 150, 150]) + [clip("X", "near.wav", 12, 150) { ($0.volume, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (1, true, 36, 100) }])
            start = originals()
            await balance()
            StandIn.afterReading = (2, { StandIn.delete("A") })
            StandIn.stop = (at, true)
            await undo()
            let log = StandIn.log
            (StandIn.stop, StandIn.afterReading) = (nil, nil)
            await undo()
            expectBack(start, "exact volumes, Undo stopped at \(at), \(log)")
        }
    }

    /// The volumes go in groups, so a stop can leave several clips halfway, the wrong ones among them. And after a stop the
    /// editor goes on further forward, so that nothing stands any more where the driver was sent.
    @MainActor static func astrayInGroups() async {
        let ids = ["A", "B", "C", "D", "E", "F"]
        func row(_ volumes: [Double], _ frames: [Int]) -> [MixClip] {
            volumes.enumerated().map { place, volume in clip(ids[place], "near.wav", Double(place) * 3, frames[place]) { $0.volume = volume } }
        }
        func move(_ id: String, to index: Int) { StandIn.clips.insert(StandIn.clips.remove(at: StandIn.index(id)!), at: index); StandIn.layOut() }
        let edits: [(String, () -> Void)] = [
            ("nothing edited", {}), ("C moved to the front", { move("C", to: 0) }), ("D moved to the front", { move("D", to: 0) }), ("A moved behind B", { move("A", to: 1) }), ("A moved behind D", { move("A", to: 3) }),
            ("B moved behind D", { move("B", to: 3) }), ("a clip put in second", { StandIn.clips.insert(clip("N", "near.wav", 17, 130), at: 1); StandIn.layOut() }), ("B cut", { StandIn.cut("B", at: 40, new: "B2", keepSecond: true) }),
        ]
        for frames in [[150, 150, 150, 150, 150, 150], [150, 90, 180, 120, 150, 100]] {
            for volumes in [[5.0, 5, 5, 5, 5, 5], [5, 5, 5, 9, 9, 9], [5, 9, 5, 9, 5, 9]] {
                for (what, edit) in edits {
                    for (at, part) in [(0, 1), (0, 2), (0, 3), (1, nil), (1, 2), (2, nil)] as [(Int, Int?)] {
                        fresh(row(volumes, frames))
                        var start = originals(["B2": "B"])
                        start["N"] = clip("N", "near.wav", 17, 130)
                        (StandIn.grouped, StandIn.afterReading, StandIn.stop, StandIn.part) = (true, (2, edit), (at, part != nil), part)
                        await balance()
                        let log = StandIn.log
                        (StandIn.grouped, StandIn.afterReading, StandIn.stop, StandIn.part) = (false, nil, nil, nil)
                        await undo()
                        // What a clip had that was put in meanwhile, nobody saw, so a single decibel stays.
                        if part == 1, StandIn["N"]?.volume == -1 { start["N"]!.volume = -1 }
                        expectBack(start, "volumes in groups, \(what), stopped at \(at) after \(part ?? 0) decibels, volumes \(volumes), lengths \(frames), \(log)")
                    }
                }
            }
        }
        let later: [(String, () -> Void)] = [("nothing more edited", {}), ("the first clip trimmed", { StandIn.edit(StandIn.clips[0].id) { $0.frames -= 10 } }), ("a clip put in at the front", { StandIn.clips.insert(clip("N", "far.wav", 3, 80), at: 0); StandIn.layOut() }),
                                                 ("the first clip deleted", { StandIn.delete(StandIn.clips[0].id) })]
        for volume in [nil, -6, 5] as [Double?] {
            for (more, change) in later {
                for index in 1...4 {
                    for (what, edit) in [("deleted", { StandIn.delete(ids[index]) }), ("moved to the front", { move(ids[index], to: 0) }), ("moved to the end", { move(ids[index], to: 5) })] {
                        for stop in 1...4 {
                            fresh(row(Array(repeating: volume ?? 0, count: 6), [150, 90, 118, 104, 141, 97]))
                            var start = originals()
                            start["N"] = clip("N", "far.wav", 3, 80)
                            StandIn.betweenChanges = (index, edit)
                            if stop < 4 { StandIn.stop = (index + stop, false) }
                            StandIn.stopReading = 3
                            if volume == nil { await echo(45) } else { await balance() }
                            let log = StandIn.log
                            (StandIn.stop, StandIn.betweenChanges, StandIn.stopReading) = (nil, nil, nil)
                            change()
                            await undo()
                            expectBack(start, "\(volume == nil ? "echo" : "a balance from \(volume!) dB"), \(ids[index]) \(what) before its turn, stopped, then \(more): \(log)")
                        }
                    }
                }
            }
        }
        // The same words stand in the timeline twice. The piece cut from one of them during a run is not taken for one of the other.
        for frames in [[150, 150, 150, 150, 150, 150], [150, 90, 180, 120, 150, 100]] {
            for late in [false, true] {
                fresh([5.0, 9, 5, 9, 5, 9].enumerated().map { place, volume in clip(ids[place], "near.wav", Double(place / 2) * 6, frames[place]) { $0.volume = volume } })
                let start = originals(["B2": "B"])
                (StandIn.grouped, StandIn.afterReading, StandIn.stop) = (true, (2, { StandIn.cut("B", at: 40, new: "B2", keepSecond: true) }), (1, late))
                await balance()
                let log = StandIn.log
                (StandIn.grouped, StandIn.afterReading, StandIn.stop) = (false, nil, nil)
                await undo()
                expectBack(start, "a piece of one of two clips that play the same, lengths \(frames), \(log)")
            }
        }
    }

    /// After a stopped run the editor goes on: trims and deletes, sets clips by hand to just what others have got, copies some.
    /// None of that is a change of the run on the wrong clip.
    @MainActor static func afterStop() async {
        func row(_ change: (inout MixClip) -> Void = { _ in }) -> [MixClip] {
            ["A", "B", "C", "D", "E"].enumerated().map { place, id in clip(id, "near.wav", Double(place) * 3, [150, 140, 170, 130, 160][place]) { change(&$0) } }
        }
        func copy(_ id: String, _ new: String) { var copy = StandIn[id]!; copy.id = new; StandIn.clips.insert(copy, at: 0); StandIn.layOut() }
        let edits: [(String, () -> Void)] = [("nothing edited", {}), ("a clip that was done deleted", { StandIn.delete("A") }), ("the first clip trimmed", { StandIn.edit("A") { $0.frames -= 10 } }), ("a clip copied to the start", { copy("A", "A2") })]
        for (what, edit) in edits {
            for late in [false, true] {
                for next in ["undo", "echo 70", "echo 0"] {
                    // The rest is set by hand to the Amount the command had set.
                    fresh(row())
                    StandIn.stop = (2, late)
                    await echo(45)
                    StandIn.stop = nil
                    edit()
                    for id in ["D", "E"] { StandIn.edit(id) { ($0.voiceIsolation, $0.isolationAmount) = (true, 45) } }
                    if next == "undo" { await undo() } else { await echo(next == "echo 70" ? 70 : 0) }
                    expect(["D", "E"].allSatisfy { StandIn[$0].map { $0.voiceIsolation && $0.isolationAmount == 45 } == true }, "echo stopped\(late ? " late" : ""), \(what), the rest set by hand, \(next): \(StandIn.clips.map(describe))")
                    guard next != "echo 70" else { continue }
                    // Voice Isolation of the editor's own, switched off by hand while the command's own was being taken off.
                    fresh(row { if $0.id == "E" { ($0.voiceIsolation, $0.isolationAmount) = (true, 62) } })
                    await echo(45)
                    StandIn.stop = (2, late)
                    await echo(0)
                    StandIn.stop = nil
                    edit()
                    StandIn.edit("E") { $0.voiceIsolation = false }
                    if next == "undo" { await undo() } else { await echo(0) }
                    expect(StandIn["E"]?.voiceIsolation == false, "Amount 0 stopped\(late ? " late" : ""), \(what), the editor's own switched off by hand, \(next): \(describe(StandIn["E"]))")
                }
                // A decibel up by hand, as much as the others had got.
                fresh(row())
                StandIn.stop = (2, late)
                await balance()
                StandIn.stop = nil
                edit()
                StandIn.edit("E") { $0.volume += 1 }
                await undo()
                expect(StandIn["E"]?.volume == 1, "a balance stopped\(late ? " late" : ""), \(what), a decibel by hand: \(describe(StandIn["E"]))")
                // Loudness of one that is done pasted on a clip whose file is not there, so that no command changes it.
                fresh(row() + [clip("X", "gone.wav", 0, 90) { $0.name = "IMG_1" }])
                StandIn.stop = (6, late)
                await balance()
                StandIn.stop = nil
                expect(MixUndoRecord.load(project: StandIn.project)?.entries.contains { $0.id == "X" } == false, "a clip whose file is not there is not balanced")
                let done = StandIn["A"]!
                edit()
                StandIn.edit("X") { ($0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (done.loudness, done.loudnessAmount, done.loudnessUniformity) }
                await undo()
                expect(StandIn["X"].map { $0.loudness && $0.loudnessAmount == done.loudnessAmount } == true, "a balance stopped at Loudness\(late ? " late" : ""), \(what), pasted on another clip: \(describe(StandIn["X"]))")
            }
        }
        // Stopped between the tick and the Amount of Voice Isolation, the clip in hand has an Amount nobody asked for. Pieces and
        // copies of it have the same.
        for earlier in [nil, 30] as [Double?] {
            for (what, edit) in [("cut", { StandIn.cut("C", at: 60, new: "C2") }), ("copied", { copy("C", "C2") }), ("copied and deleted", { copy("C", "C2"); StandIn.delete("C") }),
                                 ("cut, and the first piece deleted", { StandIn.cut("C", at: 60, new: "C2"); StandIn.delete("C") }),
                                 ("cut, and the first piece set by hand", { StandIn.cut("C", at: 60, new: "C2"); StandIn.edit("C") { $0.isolationAmount = 62 } })] as [(String, () -> Void)] {
                for next in ["undo", "a balance and Undo", "a balance, another cut and Undo"] {
                    fresh(row { if $0.id == "C" { $0.isolationAmount = earlier } })
                    let start = originals(["C2": "C"])
                    StandIn.stop = (2, true)
                    await echo(45)
                    StandIn.stop = nil
                    expect(StandIn["C"]?.voiceIsolation == true && StandIn["C"]?.isolationAmount == earlier ?? 50, "stopped between the tick and the Amount: \(describe(StandIn["C"]))")
                    edit()
                    if next != "undo" { await balance() }
                    if next.contains("another") { StandIn.cut("C2", at: 30, new: "C3") }
                    await undo()
                    expectBack(start.merging(["C3": start["C"]!]) { old, _ in old }, "Voice Isolation just ticked, the clip \(what), \(next), Amount before \(earlier ?? -1)")
                }
            }
        }
        // A clip that lies above its double is deleted while a balance is at work, before its Loudness was set. Later the double
        // is copied to the same place, with all it was given.
        for count in 1...7 {
            fresh([clip("A", "near.wav", 8, 260) { $0.volume = 3 }, clip("B", "near.wav", 8, 160) { ($0.volume, $0.gain) = (5, 4) }, clip("B1", "near.wav", 8, 160) { ($0.volume, $0.gain, $0.row, $0.start) = (5, 4, .connected, 300) }])
            let start = originals(["B2": "B"])
            StandIn.betweenChanges = (count, { StandIn.delete("B1") })
            await balance()
            StandIn.betweenChanges = nil
            var double = StandIn["B"]!
            (double.id, double.row, double.start) = ("B2", .connected, 300)
            StandIn.clips.append(double)
            await undo()
            expectBack(start, "a double laid where one was deleted after \(count) changes, \(StandIn.log)")
        }
        // A piece is cut to just the length of a clip that has gone and played the same.
        fresh([clip("A", "near.wav", 8, 158) { $0.volume = -3 }, clip("B", "near.wav", 2.5, 294) { $0.volume = -6 }, clip("C", "near.wav", 8, 260)])
        var gone = originals(["C1": "C"])
        await balance()
        StandIn.delete("A")
        await undo()
        StandIn.stop = (1, false)
        StandIn.unreachable = ["B"]
        await balance()
        (StandIn.stop, StandIn.unreachable) = (nil, [])
        expect(StandIn["C"]?.volume == 1, "stopped with only the volume of the last clip set: \(StandIn.clips.map(describe))")
        await echo(0)
        StandIn.cut("C", at: 158, new: "C1", keepSecond: true)
        StandIn.delete("C")
        await undo()
        expectBack(gone, "a piece as long as a clip that has gone")
        // Undo is under way when a clip is cut, just before its turn. The first piece stands where the driver looks for the
        // whole clip, and another clip has that stretch of the recording too.
        for keepSecond in [true, false] {
            for count in 1...3 {
                fresh([clip("A", "near.wav", 2, 229) { ($0.volume, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (-6, true, 20, 50) }, clip("B", "near.wav", 2.2, 91) { ($0.volume, $0.gain, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (5, 4, true, 20, 50) }, clip("C", "near.wav", 12, 180) { $0.volume = 9 }])
                gone = originals(["B1": "B"])
                await balance()
                StandIn.betweenChanges = (count, { StandIn.cut("B", at: 40, new: "B1", keepSecond: keepSecond) })
                await undo()
                StandIn.betweenChanges = nil
                await undo()
                expectBack(gone, "a clip cut while Undo was at work, after \(count) changes, the \(keepSecond ? "second" : "first") piece keeps the identifier, \(StandIn.log)")
            }
        }
        // A copy with a speed change that hides what it plays, laid where the clip in hand stood. Its volume is that of its
        // original, and not a part of what was meant for the other one.
        for late in [false, true] {
            fresh(row { if $0.id == "A" { $0.volume = 12 } else if $0.id == "D" { ($0.volume, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (-6, true, 36, 100) } })
            let start = originals(["D2": "D"])
            StandIn.stop = (0, late)
            await balance()
            StandIn.stop = nil
            copy("D", "D2")
            StandIn.speed("D2", clock: 0.5, hidden: true)
            await echo(70)
            await undo()
            expectBack(start, "a sped-up copy in the place of the clip in hand\(late ? ", stopped late" : "")")
        }
        // The clip in hand is cut to the clipboard, and pasted only after another command.
        for earlier in [nil, 30] as [Double?] {
            fresh(row { if $0.id == "C" { $0.isolationAmount = earlier } })
            let start = originals(["C2": "C"])
            StandIn.stop = (2, true)
            await echo(45)
            StandIn.stop = nil
            var pasted = StandIn["C"]!
            pasted.id = "C2"
            StandIn.delete("C")
            await balance()
            StandIn.clips.append(pasted)
            StandIn.layOut()
            await undo()
            expectBack(start, "Voice Isolation just ticked, the clip pasted after a balance, Amount before \(earlier ?? -1)")
        }
        // What was meant for a clip went to another one, because it was moved just then, and it could not be reached after that.
        // It never had anything from the run, so what is set on it by hand from then on stays.
        for echoing in [false, true] {
            for stopped in [false, true] {
                fresh(["A", "B", "C", "D"].enumerated().map { place, id in clip(id, "near.wav", Double(place) * 4, 150) { $0.volume = 3 } })
                StandIn.unreachable = ["D"]
                StandIn.betweenChanges = (1, { StandIn.clips.insert(StandIn.clips.remove(at: 3), at: 1); StandIn.layOut() })
                // By then every place has had its turn once, whoever stood there, and the timeline was read after that.
                if stopped, echoing { StandIn.stopReading = 4 } else if stopped { StandIn.stop = (5, false) }
                let said = echoing ? await echo(45) : await balance()
                let log = StandIn.log
                (StandIn.stop, StandIn.stopReading, StandIn.betweenChanges, StandIn.unreachable) = (nil, nil, nil, [])
                expect(StandIn["D"].map { $0.volume == 3 && !$0.loudness && !$0.voiceIsolation } == true && StandIn.changes >= 3 && said.hasPrefix("Stopped") == stopped, "a clip moved out of the way got nothing: \(said) \(log)")
                StandIn.edit("D") { ($0.volume, $0.gain, $0.voiceIsolation, $0.isolationAmount) = (-2, -4, true, 62) }
                await undo()
                expect(StandIn["D"].map { $0.volume == -2 && $0.gain == -4 && $0.voiceIsolation && $0.isolationAmount == 62 } == true,
                       "a clip that \(echoing ? "an echo run" : "a balance") never got to, set by hand after\(stopped ? " it was stopped" : "wards"): \(describe(StandIn["D"])), \(log)")
                expect(["A", "B", "C"].allSatisfy { StandIn[$0].map { $0.volume == 3 && !$0.loudness && !$0.voiceIsolation } == true }, "the others are back: \(StandIn.clips.map(describe))")
            }
        }
        // A take is put in again for one that has had its change, with a volume by hand as far off again.
        for (had, given) in [(5.0, -3.0), (-6, 8), (-1, 3)] {
            for stopped in [false, true] {
                fresh(row { if $0.id == "A" { $0.volume = had } })
                var start = originals()
                start["N"] = clip("N", "near.wav", 0, 150) { $0.volume = given }
                StandIn.betweenChanges = (2, { StandIn.delete("A"); StandIn.clips.insert(start["N"]!, at: 0); StandIn.layOut() })
                if stopped { StandIn.stop = (4, false) }
                await balance()
                (StandIn.stop, StandIn.betweenChanges) = (nil, nil)
                await undo()
                expectBack(start, "a take put in again with \(given) dB for one that had \(had)\(stopped ? ", stopped" : "")")
            }
        }
        // Once the next command has seen what a stopped balance left, a new clip is no piece of a clip just because it has the
        // Amount of an echo run.
        fresh(row())
        StandIn.stop = (8, true)
        await balance()
        StandIn.stop = nil
        await echo(45)
        StandIn.clips.insert(clip("N", "near.wav", 3, 100) { ($0.volume, $0.voiceIsolation, $0.isolationAmount) = (-20, true, 45) }, at: 5)
        StandIn.layOut()
        await undo()
        expect(StandIn["N"].map { $0.voiceIsolation && $0.volume == -20 } == true, "a new clip with the Amount of the echo run: \(describe(StandIn["N"]))")

        for late in [false, true] {
            // Copies of clips that were set by hand to just what the command gives, and left alone.
            fresh(row { if $0.id == "E" { ($0.voiceIsolation, $0.isolationAmount) = (true, 45) } })
            StandIn.stop = (2, late)
            await echo(45)
            StandIn.stop = nil
            copy("E", "E2")
            await undo()
            expect(StandIn["E2"]?.voiceIsolation == true, "a copy of the editor's own after a stopped echo run\(late ? ", late" : ""): \(describe(StandIn["E2"]))")
            fresh(row { if $0.id == "E" { ($0.volume, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (1, true, 36, 100) } })
            StandIn.stop = (6, late)
            await balance()
            StandIn.stop = nil
            copy("E", "E2")
            await undo()
            expect(StandIn["E2"].map { $0.volume == 1 && $0.loudness } == true, "a copy of the editor's own after a stopped balance\(late ? ", late" : ""): \(describe(StandIn["E2"]))")
            // Undo is stopped at every change. The first clip is copied, and has all it had or gets it back.
            for at in 0...8 {
                fresh([clip("A", "near.wav", 0, 150) { $0.volume = 5; $0.gain = -3 }, clip("B", "near.wav", 5, 200), clip("C", "near.wav", 12, 240)])
                let start = originals(["A2": "A"])
                await balance()
                StandIn.stop = (at, late)
                await undo()
                let log = StandIn.log
                StandIn.stop = nil
                copy("A", "A2")
                await undo()
                expectBack(start, "a copy after Undo was stopped at \(at)\(late ? " late" : ""), \(log)")
            }
        }
    }

    /// A run is stopped, and the editor goes on by hand: some clips change places or go, others get just what the command had
    /// been giving. Whatever is set by hand on a clip no command ever changed stays.
    @MainActor static func goneOnByHand() async {
        func row(_ change: (inout MixClip) -> Void = { _ in }) -> [MixClip] {
            ["A", "B", "C", "D", "E", "F"].enumerated().map { place, id in clip(id, "near.wav", Double(place) * 3, [150, 140, 170, 130, 160, 120][place]) { change(&$0) } }
        }
        func move(_ id: String, to index: Int) { StandIn.clips.insert(StandIn.clips.remove(at: StandIn.index(id)!), at: index); StandIn.layOut() }
        func isolate(_ ids: [String], _ amount: Double = 45) { for id in ids { StandIn.edit(id) { ($0.voiceIsolation, $0.isolationAmount) = (true, amount) } } }
        func trim() { StandIn.edit("A") { $0.frames -= 10 } }
        func off(_ id: String) { StandIn.edit(id) { $0.voiceIsolation = false } }
        // Stopped with C in hand, before (false) or after (true) it had got it.
        let days: [(String, Bool, () -> Void, [String])] = [
            ("the first clip trimmed, D moved before C and set by hand", false, { trim(); move("D", to: 2); isolate(["D"]) }, ["D"]),
            ("C moved behind D and switched off, the rest by hand", true, { move("C", to: 3); off("C"); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the same, the first clip trimmed", true, { trim(); move("C", to: 3); off("C"); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("B deleted, C moved behind D, the rest by hand", true, { StandIn.delete("B"); move("C", to: 2); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the same, the first clip trimmed", true, { trim(); StandIn.delete("B"); move("C", to: 2); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("C deleted, the rest by hand", true, { StandIn.delete("C"); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the same, the first clip trimmed", true, { trim(); StandIn.delete("C"); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the first clip trimmed, B to 30, C moved behind D, the rest by hand", true, { trim(); isolate(["B"], 30); move("C", to: 3); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the first clip trimmed, C moved to the end and switched off, the rest by hand", true, { trim(); move("C", to: 5); off("C"); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the first clip trimmed, C moved to the end, the rest by hand", false, { trim(); move("C", to: 5); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the first clip trimmed, the rest by hand", false, { trim(); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the first clip trimmed, F moved to the front, the rest by hand", false, { trim(); move("F", to: 0); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("the first clip trimmed, D moved to the front, the rest by hand", false, { trim(); move("D", to: 0); isolate(["D", "E", "F"]) }, ["D", "E", "F"]),
            ("a clip put in at the front, C moved to the end, D by hand", false, { StandIn.clips.insert(clip("N", "far.wav", 3, 80), at: 0); StandIn.layOut(); move("C", to: 6); isolate(["D"]) }, ["D"]),
            // It began where it was sent, so it got it, and the editor took it off.
            ("the first clip switched off, C moved behind D, D by hand", true, { off("A"); move("C", to: 3); isolate(["D"]) }, ["D"]),
        ]
        for (what, late, edit, mine) in days {
            for next in ["undo", "echo 70 and Undo", "a balance and Undo"] {
                fresh(row())
                StandIn.stop = (2, late)
                await echo(45)
                StandIn.stop = nil
                edit()
                if next.hasPrefix("echo") { await echo(70) } else if next.hasPrefix("a balance") { await balance() }
                await undo()
                expect(mine.allSatisfy { StandIn[$0].map { $0.voiceIsolation && $0.isolationAmount == 45 } == true }, "stopped with C in hand, \(what), \(next): \(StandIn.clips.map(describe))")
            }
        }
        // The same with volumes: stopped in the middle of the sweep, with the first two in hand.
        for part in 1...3 {
            for lengths in [[150, 150, 150, 170], [150, 120, 150, 170], [150, 120, 130, 170]] {
                fresh([clip("W", "near.wav", 0, lengths[0]) { $0.volume = 9 }, clip("X", "near.wav", 5, lengths[1]) { $0.volume = 9 }, clip("Y", "near.wav", 10, lengths[2]) { $0.volume = 5 }, clip("Z", "near.wav", 15, lengths[3]) { $0.volume = 5 }])
                var start = originals()
                (StandIn.grouped, StandIn.stop, StandIn.part) = (true, (0, true), part)
                await balance()
                (StandIn.grouped, StandIn.stop, StandIn.part) = (false, nil, nil)
                StandIn.delete("W")
                StandIn.edit("Y") { $0.volume = 3 }
                start["Y"] = StandIn["Y"]
                await undo()
                expectBack(start, "stopped after \(part) dB, the first clip deleted, the third turned down by 2 dB by hand, lengths \(lengths)")
            }
            // Another take in the place of one that was in hand, with a volume of its own.
            for (gone, volume) in [("B", -4.0), ("C", -4), ("B", 0), ("C", -2)] {
                fresh([clip("A", "near.wav", 0, 150) { $0.volume = 5 }, clip("B", "near.wav", 4, 121) { $0.volume = 5 }, clip("C", "near.wav", 8, 133) { $0.volume = 5 }, clip("D", "near.wav", 12, 170) { $0.volume = 5 }])
                var start = originals()
                (StandIn.grouped, StandIn.stop, StandIn.part) = (true, (0, true), part)
                await balance()
                (StandIn.grouped, StandIn.stop, StandIn.part) = (false, nil, nil)
                let at = StandIn.index(gone)!
                StandIn.delete(gone)
                StandIn.clips.insert(clip("N", "near.wav", 18, 110) { $0.volume = volume }, at: at)
                StandIn.layOut()
                start["N"] = StandIn["N"]
                await undo()
                expectBack(start, "stopped after \(part) dB, another take at \(volume) dB in the place of \(gone)")
            }
        }
        // The clip that was in hand is cut out and pasted somewhere else, with the decibels it had got by then.
        // Back in its old place, a part of a change cannot be told from the volume of another take put there: the editor's.
        for (id, place) in [("B", 0), ("B", 1), ("B", 3), ("C", 0), ("C", 2), ("C", 3), ("A", 0), ("A", 2), ("A", 3)] {
            for part in [1, 3, 5, 7] {
                for grouped in [false, true] {
                    for next in ["undo", "a balance and Undo"] {
                        fresh([clip("A", "near.wav", 1, 167) { $0.volume = -6 }, clip("B", "near.wav", 4, 176) { $0.volume = -6 }, clip("C", "near.wav", 8, 136) { $0.volume = -6 }, clip("D", "near.wav", 12, 133)])
                        var was = originals(["X": id])
                        (StandIn.grouped, StandIn.stop, StandIn.part) = (grouped, (grouped ? 1 : ["A", "B", "C"].firstIndex(of: id)!, true), part)
                        await balance()
                        let log = StandIn.log
                        (StandIn.grouped, StandIn.stop, StandIn.part) = (false, nil, nil)
                        expect(StandIn[id]?.volume == Double(part - 6), "stopped \(part) dB on the way with \(id): \(StandIn.clips.map(describe))")
                        var pasted = StandIn[id]!
                        pasted.id = "X"
                        StandIn.delete(id)
                        StandIn.clips.insert(pasted, at: place)
                        StandIn.layOut()
                        if part < 7, ["A", "B", "C"].firstIndex(of: id) == place { was["X"] = pasted }
                        if next != "undo" { await balance() }
                        await undo()
                        expectBack(was, "\(log), \(id) cut out with \(part) of 7 dB and pasted at \(place), \(next)")
                    }
                }
            }
        }
        // A copy at the front, and the first clip put in again from the browser, with nothing on it.
        fresh([clip("A", "near.wav", 0, 120) { $0.volume = 3 }, clip("B", "near.wav", 3, 120) { $0.volume = 3 }, clip("C", "far.wav", 6, 120) { $0.volume = -4 }])
        var start = originals(["A1": "A"])
        (StandIn.grouped, StandIn.stop, StandIn.part) = (true, (0, true), 2)
        await balance()
        (StandIn.grouped, StandIn.stop, StandIn.part) = (false, nil, nil)
        var other = StandIn["A"]!
        other.id = "A1"
        StandIn.clips.insert(other, at: 0)
        (other.id, other.volume) = ("A2", 0)
        StandIn.clips[StandIn.index("A")!] = other
        StandIn.layOut()
        start["A2"] = StandIn["A2"]
        await undo()
        expectBack(start, "a copy at the front, and the take put in again from the browser")
        // Loudness of the editor's own, on a clip a balance had changed only in its volume. It is gone while the music is
        // balanced, and comes back as it was.
        fresh([clip("A", "near.wav", 0, 150) { ($0.volume, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (5, true, 36, 100) }, clip("B", "near.wav", 3, 140) { ($0.volume, $0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (5, true, 36, 100) },
               clip("C", "near.wav", 6, 170) { $0.volume = 5 }, music("M", at: 100, 330)])
        start = originals(["B1": "B"])
        await balance()
        StandIn.edit("B") { $0.loudnessAmount = 28 }
        await balance(.music)
        var back = StandIn["B"]!
        back.id = "B1"
        StandIn.delete("B")
        await balance(.music)
        StandIn.clips.insert(back, at: 1)
        StandIn.layOut()
        await undo()
        start["B1"]!.loudnessAmount = 28
        expectBack(start, "Loudness by hand on a clip that was gone while the music was balanced")
        // Voice Isolation of the editor's own on a clip that plays more than the one an echo run of an older version changed.
        for older in [false, true] {
            fresh([clip("A", "far.wav", 13.5, 166) { ($0.voiceIsolation, $0.isolationAmount) = (true, 45) }, clip("B", "near.wav", 2, 132), clip("E", "far.wav", 8.5, 263)])
            await echo(45)
            if older {
                var old = record!
                old.seen = nil
                for index in old.entries.indices { (old.entries[index].isolationEarlier, old.entries[index].keyed) = (nil, nil) }
                old.save()
            }
            await undo()
            expect(StandIn["A"]?.voiceIsolation == true && StandIn["E"]?.voiceIsolation == false, "Voice Isolation by hand on a clip that overlaps a changed one\(older ? ", record of an older version" : ""): \(StandIn.clips.map(describe))")
        }
    }

    /// Editing after a balance the way it is done all day: pauses cut out, pieces used elsewhere and drawn out.
    @MainActor static func editingDays() async {
        // The pieces behind deleted pauses no longer stand where they were cut. Loudness is changed by hand on some of them.
        fresh([clip("A", "near.wav", 1, 480) { $0.volume = 5 }, clip("B", "far.wav", 0, 300)])
        var start = originals(["P1": "A", "P2": "A", "P3": "A", "P4": "A", "P5": "A"])
        await balance()
        for (number, at) in [420, 330, 250, 160, 90].enumerated() { StandIn.cut("A", at: at, new: "P\(5 - number)") }
        StandIn.delete("P1")
        StandIn.delete("P3")
        StandIn.edit("P2") { ($0.loudnessAmount, $0.loudnessUniformity) = (50, 60) }
        StandIn.edit("P4") { $0.loudness = false }
        await undo()
        expect(StandIn["P2"].map { $0.volume == 5 && $0.loudness && $0.loudnessAmount == 50 } == true && StandIn["P4"].map { $0.volume == 5 && !$0.loudness } == true, "Loudness by hand on pieces behind deleted pauses: \(StandIn.clips.map(describe))")
        (start["P2"], start["P4"]) = (nil, nil)
        expectBack(start, "pauses cut out")

        // The last two seconds are moved to the front and drawn out over what follows there in the recording.
        for longer in [30, 60, 150] {
            fresh([clip("A", "near.wav", 1, 300) { $0.volume = 5 }, clip("B", "far.wav", 0, 300), clip("C", "near.wav", 16, 200) { $0.volume = -6 }])
            start = originals(["T": "A"])
            await balance()
            StandIn.cut("A", at: 240, new: "T")
            let teaser = StandIn["T"]!
            StandIn.clips.removeAll { $0.id == "T" }
            StandIn.clips.insert(teaser, at: 0)
            // Something stands between it and the clip it was cut from.
            StandIn.clips.insert(clip("X", "far.wav", 12, 60), at: 1)
            StandIn.layOut()
            StandIn.edit("T") { $0.frames += longer }
            start["X"] = StandIn["X"]
            await undo()
            expectBack(start, "a teaser drawn out by \(longer) frames")
        }

        // A clip is drawn out over the rest of its recording and cut into pieces, with the pauses between them deleted.
        fresh([clip("A", "near.wav", 0, 90) { $0.volume = 9 }, clip("B", "far.wav", 0, 300)])
        start = originals(Dictionary(uniqueKeysWithValues: (1...20).map { ("A\($0)", "A") }))
        await balance()
        StandIn.edit("A") { $0.frames = 660 }
        for number in stride(from: 20, through: 1, by: -1) { StandIn.cut("A", at: number * 30, new: "A\(number)") }
        for number in stride(from: 3, through: 18, by: 5) { StandIn.delete("A\(number)") }
        await undo()
        expectBack(start, "a clip drawn out and cut into pieces")

        // Turned down and cut while a run is at work that cannot reach it: both pieces are the editor's.
        fresh(talk())
        StandIn.unreachable = ["C"]
        StandIn.afterReading = (2, { StandIn.edit("C") { $0.volume = -10 }; StandIn.cut("C", at: 100, new: "C2") })
        await balance()
        StandIn.unreachable = []
        await undo()
        expect(StandIn["C"]?.volume == -10 && StandIn["C2"]?.volume == -10 && StandIn["A"]?.volume == 0, "turned down and cut during a run that never got to it: \(StandIn.clips.map(describe))")

        // A balanced song is shortened while the echo command listens, and the part that stays is the new clip.
        fresh(talk() + [music("M", at: 60, 330) { $0.volume = -3 }])
        start = originals(["M2": "M"])
        await balance(.music)
        StandIn.afterReading = (1, { StandIn.cut("M", at: 200, new: "M2", keepSecond: true); StandIn.delete("M") })
        await echo(45)
        await undo()
        expectBack(start, "a song shortened while the echo command listens")

        // Only the clips of the last reading are expected at the next one.
        fresh(talk())
        await balance()
        for number in 1...6 { StandIn.cut("A", at: 40, new: "A\(number)"); StandIn.edit("A") { $0.frames = 300 } }
        await balance()
        for number in 1...6 { StandIn.delete("A\(number)") }
        await balance()
        expect(record?.known == ["A", "B", "C"], "the clips of the last reading: \(record?.known.sorted() ?? [])")

        // A slipped piece stands between the clip it was cut from and another one that has all it plays, set the same.
        fresh([clip("B", "far.wav", 0, 90), clip("E", "near.wav", 6, 270) { $0.loudnessAmount = 0; $0.loudnessUniformity = 0 }, clip("F", "near.wav", 4.5, 155) { $0.volume = 5 }])
        start = originals(["F1": "F"])
        await balance()
        StandIn.cut("F", at: 107, new: "F1", keepSecond: true)
        StandIn.edit("F1") { $0.sourceStart += 4; $0.curveOrigin += 4 }
        await undo()
        expectBack(start, "a slipped piece between two clips of the take")
    }

    /// The editor works on while a run measures or changes clips.
    @MainActor static func edits() async {
        // Four clips of one recording and one length: after a deletion each stands where its neighbour stood.
        func row() -> [MixClip] {
            let talk = ["A", "B", "C", "D"].enumerated().map { place, id in clip(id, id == "C" ? "far.wav" : "near.wav", Double(place) * 4, 150) { $0.name = "IMG_1" } }
            return talk + [music("M", at: 200, 330)]
        }
        let refused = "The timeline was edited while the balance was reading it, so nothing was changed. Choose the command again."
        fresh(row())
        await balance()
        let set = originals()
        expect(set["C"]!.loudnessAmount! > set["A"]!.loudnessAmount! + 5, "the quiet clip gets more Loudness than its neighbours")
        func expectSet(_ ids: [String], _ what: String, line: Int = #line) {
            for id in ids { expect(StandIn[id].map { changed($0, since: set[id]!).isEmpty } == true, "\(what): \(describe(StandIn[id])), not \(describe(set[id]))", line: line) }
        }

        // While it measures: a clip of the plan deleted, trimmed, or changed by hand.
        let whileMeasuring: [(String, () -> Void)] = [("deleted", { StandIn.delete("A") }), ("cut", { StandIn.cut("A", at: 50, new: "A2") }), ("trimmed", { StandIn.edit("B") { $0.frames -= 40 } }),
                                                      ("slipped", { StandIn.edit("B") { $0.sourceStart += 1; $0.curveOrigin += 1 } }), ("turned down", { StandIn.edit("B") { $0.volume = -4 } }),
                                                      ("given Loudness", { StandIn.edit("B") { ($0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = (true, 20, 50) } }), ("given a Gain effect", { StandIn.edit("B") { $0.gain = 3 } })]
        for (what, edit) in whileMeasuring {
            fresh(row())
            StandIn.afterReading = (1, edit)
            let said = await balance()
            expect(said == refused && StandIn.changes == 0 && record == nil && begun.isEmpty, "a clip \(what) while measuring: \(said) \(StandIn.log)")
        }
        // Clips that only moved are found where they are now, and what is not in the plan may change.
        fresh(row())
        StandIn.afterReading = (1, {
            StandIn.clips.insert(clip("X", "music.wav", 3, 77) { $0.name = "IMG_1" }, at: 0)
            StandIn.layOut()
            StandIn.edit("M") { $0.volume = -8 }
        })
        var said = await balance()
        expect(said == "Balanced 4 clips. 1 came in meanwhile (choose the command again), see the report.", "clips that moved while measuring: \(said)")
        expectSet(["A", "B", "C", "D"], "clips that moved while measuring")
        expect(StandIn["M"]?.volume == -8 && StandIn["X"]?.volume == 0 && StandIn["X"]?.loudness == false, "what is not in the plan stays as the editor has it: \(describe(StandIn["M"]))")
        await undo()
        expect(StandIn["M"]?.volume == -8, "also after Undo")
        // Clips that come in during a music balance, talk or a song, and during an echo run.
        for song in [false, true] {
            fresh(row())
            func put() {
                StandIn.clips.append(song ? music("X", at: 300, 200) { $0.name = "Other"; $0.sourceStart = 1; $0.curveOrigin = 1; $0.volume = 3 } : clip("X", "far.wav", 8, 90) { $0.volume = 3 })
                StandIn.layOut()
            }
            StandIn.afterChanges = (1, put)
            said = await balance(.music)
            expect(said.hasPrefix("Balanced 1 music clip. 1 came in meanwhile (choose the command again), see"), "\(song ? "a song" : "talk") put in during a music balance: \(said)")
            fresh(row())
            StandIn.afterChanges = (1, put)
            said = await echo(45)
            expect(said.hasPrefix("Reduced echo on 4 clips with Voice Isolation 45. " + (song ? "Report" : "1 came in meanwhile (choose the command again), see")), "\(song ? "a song" : "talk") put in during an echo run: \(said)")
        }

        // While it changes clips. The first four changes are volumes, the next four Loudness.
        for count in [1, 4, 5, 8] {
            fresh(row())
            StandIn.afterChanges = (count, { StandIn.delete("A") })
            said = await balance()
            expect(said.hasPrefix("Balanced 3 clips. Report"), "a clip deleted after \(count) changes: \(said)")
            expectSet(["B", "C", "D"], "a clip deleted after \(count) changes")
            expect(!StandIn.log.contains { $0.hasPrefix("M") }, "nothing else is touched")

            fresh(row())
            let start = originals(["B2": "B"])
            StandIn.afterChanges = (count, { StandIn.cut("B", at: 60, new: "B2") })
            said = await balance()
            // Cut after the volumes were set, the new piece has no Loudness yet. Cut after that, it has all its clip has.
            expect(said.hasPrefix("Balanced 4 clips. " + (count < 5 ? "1 came in meanwhile (choose the command again), see" : "Report")), "a clip cut after \(count) changes: \(said)")
            expectSet(["A", "C", "D"], "a clip cut after \(count) changes")
            await undo()
            expectBack(start, "a clip cut after \(count) changes, Undo")
        }

        // A clip that is not in the plan and gets another volume meanwhile has it from the editor, who keeps it. Only one that can
        // have been hit by mistake goes back: it has the name of a clip that was to be changed, and moved as that one was to,
        // here a decibel up.
        for (moved, back) in [(1.0, true), (-1.0, false), (-3.0, false), (5.0, false), (0.4, false), (-6.5, false), (-96.0, false)] {
            fresh([clip("X", "music.wav", 3, 77) { $0.name = "IMG_1" }] + row())
            StandIn.afterChanges = (1, { StandIn.edit("X") { $0.volume += moved }; StandIn.edit("M") { $0.volume = -8 } })
            said = await balance()
            expect(set["A"]!.volume == 1 && said.hasPrefix("Balanced 4 clips. Report"), "changed by hand during a voices balance: \(said)")
            expectSet(["A", "B", "C", "D"], "changed by hand during a voices balance")
            expect(StandIn["M"]?.volume == -8, "the music stays as the editor has it: \(describe(StandIn["M"]))")
            expect(StandIn["X"]?.volume == (back ? 0 : moved), "\(moved) dB on a clip of the same name: \(describe(StandIn["X"]))")
            await undo()
            expect(StandIn["M"]?.volume == -8 && StandIn["X"]?.volume == (back ? 0 : moved), "also after Undo")
        }
        // One of a recording's pieces is a bad take, silenced while a new one is balanced.
        for level in [-96.0, -60.0, -20.0] {
            fresh(row())
            await balance()
            StandIn.clips.append(clip("N", "near.wav", 17, 150) { $0.name = "IMG_1" })
            StandIn.layOut()
            StandIn.afterChanges = (1, { StandIn.edit("B") { $0.volume = level } })
            said = await balance()
            expect(said.hasPrefix("Balanced 1 clip. Report") && StandIn["B"]?.volume == level, "a clip set to \(level) during a run: \(said) \(describe(StandIn["B"]))")
        }
        // The music turned down a decibel at a time, with a look at the timeline after the first or the second.
        for first in [1.0, 2.0] {
            fresh(row())
            StandIn.afterChanges = (3, { StandIn.edit("M") { $0.volume -= first }; StandIn.afterChanges = (0, { StandIn.edit("M") { $0.volume -= 6 - first } }) })
            said = await balance()
            expect(said.hasPrefix("Balanced 4 clips. Report") && StandIn["M"]?.volume == -6, "music turned down step by step during a voices balance: \(said) \(describe(StandIn["M"]))")
        }
        // A clip of another name can have got one step, and a clip at Final Cut's limit part of one.
        func hit(_ was: Double, _ now: Double, _ value: Int, name: String = "IMG_1") -> Bool {
            AudioBalance.hit(clip("X", "near.wav", 0, 90) { $0.volume = now }, was: was, by: [ClipTarget(id: "A", name: name, start: 0, frames: 90, value: value)])
        }
        expect(hit(0, -8, -8) && hit(0, -3, -8) && !hit(0, -2.5, -8) && hit(-3.4, -1.4, 5) && hit(9.7, 12, 5), "a clip with the name of one that was to be changed")
        expect(!hit(0, -16, -8) && !hit(0, 3, -8) && !hit(1, -96, 1) && !hit(0, -1, 5), "further than that one was to go, or the other way")
        expect(!hit(0, -8, -8, name: "Song") && !hit(0, -0.5, -8, name: "Song") && hit(0, -1, -8, name: "Song") && !hit(0, 1, -8, name: "Song") && hit(11.4, 12, 5, name: "Song"), "a clip of another name")

        // Undo and the echo command.
        for count in [1, 4, 5] {
            fresh(row())
            var start = originals(["B2": "B"])
            await balance()
            StandIn.afterChanges = (count, { StandIn.delete("A"); StandIn.cut("B", at: 60, new: "B2") })
            said = await undo()
            // With five changes made, the clip was cut when it was back already.
            expect(said == "Put back \(count == 5 ? 3 : 4) clips" && record?.entries.contains { $0.id != "A" } != true, "a clip deleted and one cut after \(count) changes of Undo: \(said)")
            expectBack(start, "edited after \(count) changes of Undo")

            fresh(row())
            start = originals(["B2": "B"])
            StandIn.unreachable = ["D"]
            StandIn.afterChanges = (min(count, 3), { StandIn.delete("A"); StandIn.cut("B", at: 60, new: "B2"); StandIn.unreachable = [] })
            said = await echo(45)
            expect(said.hasPrefix("Reduced echo on 3 clips with Voice Isolation 45. Report"), "a clip deleted and one cut during an echo run: \(said)")
            expect(StandIn.clips.allSatisfy { $0.id == "M" ? !$0.voiceIsolation : $0.isolationAmount == 45 }, "the clips that are left have it: \(StandIn.clips.map(describe))")
            await undo()
            expectBack(start, "edited during an echo run, Undo")
        }
        for asked in [true, false] {
            fresh(row())
            StandIn.afterReading = (1, { StandIn.delete("A") })
            said = await echo(45, asked: asked)
            expect(said.hasPrefix("The timeline was edited while ") && said.hasSuffix(", so nothing was changed. Choose Reduce Project Echo again.") && StandIn.changes == 0 && record == nil && begun.isEmpty,
                   "a clip deleted while the echo command listens: \(said)")
        }
    }

    /// The message at the end counts what could not be reached or was left alone.
    @MainActor static func messages() async {
        func closing(_ scope: BalanceScope, _ changed: Int, missed: Int = 0, alone: [String] = [], added: Int = 0) -> String { AudioBalance.closing(scope, changed: changed, missed: missed, alone: alone, added: added) }
        for (said, wanted) in [
            (closing(.voices, 0), "Audio already balanced. Nothing changed."),
            (closing(.music, 0), "Music already balanced. Nothing changed."),
            (closing(.voices, 12), "Balanced 12 clips. Report is in Movies › Audio Balance Reports"),
            (closing(.music, 1), "Balanced 1 music clip. Report is in Movies › Audio Balance Reports"),
            (closing(.voices, 12, missed: 2), "Balanced 12 clips. 2 could not be reached, see the report."),
            (closing(.voices, 0, missed: 1), "1 clip could not be balanced, see the report."),
            (closing(.music, 0, missed: 2), "2 music clips could not be balanced, see the report."),
            (closing(.music, 0, alone: ["keyframes"]), "No music was changed. 1 left alone (keyframes), see the report."),
            (closing(.music, 2, alone: ["missing file", "keyframes", "keyframes"]), "Balanced 2 music clips. 3 left alone (keyframes, missing file), see the report."),
            (closing(.voices, 0, alone: ["missing file", "missing file"]), "No clip was changed. 2 left alone (missing file), see the report."),
            (closing(.music, 3, missed: 1, alone: ["speed change"]), "Balanced 3 music clips. 1 could not be reached, 1 left alone (speed change), see the report."),
            (closing(.music, 0, missed: 1, alone: ["speed change"]), "1 music clip could not be balanced, 1 left alone (speed change), see the report."),
            (closing(.voices, 3, added: 1), "Balanced 3 clips. 1 came in meanwhile (choose the command again), see the report."),
            (closing(.music, 2, missed: 1, alone: ["keyframes"], added: 2), "Balanced 2 music clips. 1 could not be reached, 1 left alone (keyframes), 2 came in meanwhile (choose the command again), see the report."),
            // Without a report nobody is sent looking for one.
            (AudioBalance.closing(.voices, changed: 12, missed: 0, alone: [], reported: false), "Balanced 12 clips. The report could not be saved in Movies."),
            (AudioBalance.closing(.music, changed: 2, missed: 1, alone: [], reported: false), "Balanced 2 music clips. 1 could not be reached. The report could not be saved in Movies."),
            (AudioBalance.closing(.voices, changed: 0, missed: 0, alone: [], reported: false), "Audio already balanced. Nothing changed."),
            (EchoReduction.closing(done: 4, missed: 0, amount: 45, reported: true), "Reduced echo on 4 clips with Voice Isolation 45. Report is in Movies › Audio Balance Reports"),
            (EchoReduction.closing(done: 4, missed: 0, amount: 45, reported: false), "Reduced echo on 4 clips with Voice Isolation 45. The report could not be saved in Movies."),
            (EchoReduction.closing(done: 0, missed: 2, amount: 0, reported: false), "Voice Isolation could not be taken off 2 clips. The report could not be saved in Movies."),
            (EchoReduction.closing(done: 3, missed: 0, alone: ["missing file"], amount: 45, reported: true), "Reduced echo on 3 clips with Voice Isolation 45. 1 left alone (missing file), see the report."),
            (EchoReduction.closing(done: 3, missed: 1, alone: ["missing file", "could not be listened to"], amount: 45, reported: true), "Reduced echo on 3 clips with Voice Isolation 45. 1 could not be reached, 2 left alone (could not be listened to, missing file), see the report."),
            (EchoReduction.closing(done: 0, missed: 2, alone: ["missing file"], amount: 45, reported: false), "Voice Isolation could not be set on 2 clips, 1 left alone (missing file). The report could not be saved in Movies."),
            (EchoReduction.closing(done: 2, missed: 0, alone: ["missing file"], amount: 0, reported: true), "Took Voice Isolation off 2 clips."),
            // Stopped while it was still reading and listening, or on the way.
            (AudioBalance.stopped(undoing: false, begun: false), "Stopped. No clip was changed."),
            (AudioBalance.stopped(undoing: true, begun: false), "Stopped. No clip was changed."),
            (AudioBalance.stopped(undoing: false, begun: true), "Stopped. Changes made so far are kept. Services › Undo Audio Balance puts them back."),
            (AudioBalance.stopped(undoing: true, begun: true), "Undo stopped partway. Choose Services › Undo Audio Balance again to finish it."),
        ] { expect(said == wanted, "“\(said)” should be “\(wanted)”") }

        // The report's file. A project can have a longer name than a file, and one with a slash or a dot in front.
        let movies = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-audio-master-reports-\(ProcessInfo.processInfo.processIdentifier)")
        defer { try? FileManager.default.removeItem(at: movies) }
        let moment = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 22, hour: 15, minute: 7).date!
        for (project, kind, name) in [("Tour", "", "Tour 2026-12-22 1507.txt"), ("A/B", "music", "A-B 2026-12-22 1507 music.txt"), (".Draft", "echo", "-Draft 2026-12-22 1507 echo.txt"),
                                      (String(repeating: "é", count: 200), "", String(repeating: "é", count: 100) + " 2026-12-22 1507.txt")] {
            let file = MixReport.save("Text", project: project, kind: kind, date: moment, movies: movies)
            expect(file?.lastPathComponent == name && (try? String(contentsOf: file!, encoding: .utf8)) == "Text", "the report of “\(project.prefix(12))”: \(file?.lastPathComponent ?? "not written")")
        }
        try? FileManager.default.removeItem(at: movies)
        try? Data().write(to: movies)
        expect(MixReport.save("Text", project: "Tour", movies: movies) == nil, "a report that cannot be written is not claimed")

        // Two of three clips cannot be selected, in two runs.
        fresh(talk())
        StandIn.unreachable = ["A", "B"]
        var said = await balance()
        expect(said == "Balanced 1 clip. 2 could not be reached, see the report.", "two clips out of reach: \(said)")
        said = await balance()
        expect(said == "2 clips could not be balanced, see the report.", "and again: \(said)")
        StandIn.unreachable = ["A"]
        said = await balance()
        expect(said == "Balanced 1 clip. 1 could not be reached, see the report.", "one of them can be reached now: \(said)")

        // Music that is left alone, next to a short sound effect with keyframes, which is no concern of the command's.
        let effect = clip("E", "far.wav", 0, 60) { $0.name = "Effect"; $0.row = .connected; $0.start = 10; $0.audioOnly = true; keyed(&$0) }
        fresh(talk() + [music("M", at: 60, 330) { keyed(&$0, 0, -6) }, effect])
        said = await balance(.music)
        expect(said == "No music was changed. 1 left alone (keyframes), see the report.", "music with keyframes: \(said)")
        fresh(talk() + [music("M", at: 60, 330) { keyed(&$0, 0, -6) }, music("N", at: 400, 330), music("O", at: 400, 330) { $0.name = "Lost"; $0.media = recordings["gone.wav"] },
                        music("P", at: 420, 330) { $0.retimed = true }, effect])
        said = await balance(.music)
        expect(said == "Balanced 1 music clip. 3 left alone (keyframes, missing file, speed change), see the report.", "music of every kind: \(said)")
        said = await balance()
        expect(said.hasPrefix("Balanced 3 clips. Report"), "none of which concerns the voices: \(said)")
        fresh(talk().map { clip in var clip = clip; if clip.id != "A" { clip.media = recordings["gone.wav"] }; return clip })
        said = await balance()
        expect(said == "Balanced 1 clip. 2 left alone (missing file), see the report.", "two recordings missing: \(said)")
        said = await balance()
        expect(said == "No clip was changed. 2 left alone (missing file), see the report.", "and again: \(said)")

        // A sound file that may be a voice-over and could not be listened to is this command's concern too.
        for expected in ["Balanced 3 clips. 1 left alone (could not be listened to), see the report.", "No clip was changed. 1 left alone (could not be listened to), see the report."] {
            if expected.hasPrefix("Balanced") { fresh(talk() + [clip("V", "near.wav", 0, 300) { $0.name = "vo1"; $0.row = .connected; $0.start = 10; $0.audioOnly = true }, effect]) }
            var deaf = AudioBalance()
            deaf.language = "xx"
            said = await self.said { try await deaf.run() }
            expect(said == expected, "a voice-over that cannot be listened to: \(said)")
        }
        // What nobody can hear is no loss.
        fresh(talk() + [music("O", at: 60, 330) { $0.volume = -60; $0.media = recordings["gone.wav"] }])
        said = await balance(.music)
        expect(said == "Music already balanced. Nothing changed.", "muted music without its file: \(said)")

        // The echo command.
        fresh(talk() + [clip("L", "gone.wav", 0, 90) { $0.name = "Lost" }])
        said = await echo(45)
        expect(said == "Reduced echo on 3 clips with Voice Isolation 45. 1 left alone (missing file), see the report.", "echo, one recording missing: \(said)")
        fresh(talk())
        StandIn.unreachable = ["A", "B"]
        said = await echo(45)
        expect(said == "Reduced echo on 1 clip with Voice Isolation 45. 2 could not be reached, see the report.", "echo, two clips out of reach: \(said)")
        said = await echo(45)
        expect(said == "Voice Isolation could not be set on 2 clips, see the report.", "echo again: \(said)")
        StandIn.unreachable = []
        await echo(45)
        StandIn.unreachable = ["A", "B"]
        said = await echo(0)
        expect(said == "Took Voice Isolation off 1 clip. 2 could not be reached, see the report.", "off, two clips out of reach: \(said)")
    }

    /// Each command says once that it is about to change something: just before the first clip gets something new, and not
    /// at all when there is nothing to change.
    @MainActor static func announced() async {
        UserDefaults.standard.register(defaults: ["balanceSnapshot": true])
        defer { UserDefaults.standard.register(defaults: ["balanceSnapshot": false]) }
        fresh(talk() + [music("M", at: 100, 330)])
        for (name, command) in [("voices", { await balance() }), ("music", { await balance(.music) }), ("echo", { await echo(45) })] as [(String, @MainActor () async -> String)] {
            var said = await command()
            expect(begun == [1] && StandIn.log.first == "menu Edit > Snapshot Project", "\(name): \(begun), \(said), \(StandIn.log.first ?? "nothing done")")
            said = await command()
            expect(begun.isEmpty && StandIn.log.isEmpty, "\(name), again: \(begun), \(said)")
        }
        await undo()
        expect(begun == [0] && !StandIn.log.isEmpty, "Undo: \(begun)")
        await undo()
        expect(begun.isEmpty, "nothing to undo: \(begun)")

        // Stopped while it still reads and listens, a command has announced nothing, changed nothing and noted nothing.
        for (name, command) in [("voices", { await balance() }), ("music", { await balance(.music) }), ("echo", { await echo(45) }), ("Undo", { await undo() })] as [(String, @MainActor () async -> String)] {
            fresh(talk() + [music("M", at: 100, 330)])
            if name == "Undo" { await balance() }
            let before = StandIn.clips.map(describe), noted = record?.entries.count
            var task: Task<String, Never>?
            StandIn.afterReading = (1, { task?.cancel() })
            task = Task { @MainActor in await command() }
            let said = await task!.value
            expect(said == "Stopped." && begun.isEmpty && StandIn.log.isEmpty && StandIn.clips.map(describe) == before && record?.entries.count == noted, "\(name), stopped while it reads: \(said) \(begun) \(StandIn.log)")
        }
        // The same when it is stopped after the copy of the project was made: no clip was changed yet.
        for (name, command) in [("voices", { await balance() }), ("music", { await balance(.music) }), ("echo", { await echo(45) })] as [(String, @MainActor () async -> String)] {
            fresh(talk() + [music("M", at: 100, 330)])
            let before = StandIn.clips.map(describe)
            var task: Task<String, Never>?
            StandIn.afterMenu = { task?.cancel() }
            task = Task { @MainActor in await command() }
            let said = await task!.value
            expect(said == "Stopped." && begun.isEmpty && StandIn.log.count == 1 && StandIn.clips.map(describe) == before && record == nil, "\(name), stopped after the snapshot: \(said) \(begun) \(StandIn.log)")
        }
    }

    // MARK: A system that stops handing out sound

    /// Takes the place of the system's reader. After so many pieces it does not come back any more, until it is let go.
    final class Stopping: @unchecked Sendable {
        private let gate = NSCondition()
        private var left: Int, isOpen = false, held = 0, given = 0
        init(after pieces: Int = .max) { left = pieces }

        func next(_ output: AVAssetReaderTrackOutput) -> CMSampleBuffer? {
            gate.lock()
            left -= 1
            given += 1
            if left < 0 {
                held += 1
                while !isOpen { gate.wait() }
                held -= 1
            }
            gate.unlock()
            return output.copyNextSampleBuffer()
        }
        /// How many reads wait in here, and how often anything was asked for.
        var waiting: Int { gate.withLock { held } }
        var asked: Int { gate.withLock { given } }
        func letGo() { gate.withLock { isOpen = true; gate.broadcast() } }
    }

    /// On macOS 27.2 the system now and then stops handing out sound, and never begins again in the same program. Until 3.4.2 a
    /// balance waited for it until the helper was killed. Now a run says so and ends before it has changed anything, whatever it
    /// was measuring or listening to, and the same command in a new helper finds everything as it was.
    @MainActor static func standstill(in home: URL) async {
        let usual = SoundReader.next, patience = SoundReader.patience, told = "macOS stopped handing out sound, so nothing was changed. Choose the command again."
        // Without an answer these checks would wait for good too.
        let limit = Task.detached {
            try await Task.sleep(for: .seconds(120))
            print("FAILED: a run waits for sound that does not come")
            try? FileManager.default.removeItem(at: home)
            exit(1)
        }
        defer { limit.cancel() }
        /// What a new helper starts with. The reads of before are gone by then. One that is still under way would keep the clock at the
        /// pace it began with.
        func anew(_ reader: Stopping? = nil) async {
            reader?.letGo()
            while (reader?.waiting ?? 0) + SoundReader.underWay > 0 { try? await Task.sleep(for: .milliseconds(5)) }
            (SoundReader.next, SoundReader.patience, SoundReader.isStuck) = (usual, patience, false)
        }
        /// The way before 3.0 measures the parts of each clip, too, and listens to the quiet ones when the volumes are set. That
        /// needs a speech model, and nobody has one for this language.
        func older(_ status: @escaping (String) -> Void = { _ in }) async -> String {
            UserDefaults.standard.register(defaults: ["classicBalance": true])
            defer { UserDefaults.standard.register(defaults: ["classicBalance": false]) }
            var balance = AudioBalance()
            (balance.language, balance.status, balance.began) = ("xx", status, { begun.append(StandIn.log.count) })
            return await Self.said { try await balance.run() }
        }
        let clips = talk() + [music("M", at: 100, 330)], voice = clip("V", "near.wav", 0, 300) { $0.name = "vo1"; $0.row = .connected; $0.start = 10; $0.audioOnly = true }
        // A voice by the editor's own hand. No words are listened for in it, and so no later look finds out.
        var marked = voice
        (marked.loudness, marked.loudnessAmount, marked.loudnessUniformity) = (true, 36, 100)
        for (name, clips, command) in [("voices", clips, { await balance() }), ("voices the older way", clips, { await older() }), ("music", clips, { await balance(.music) }), ("echo", clips, { await echo(45) }),
                                       ("echo of a voice-over", [clip("H", "music.wav", 0, 300), marked], { await echo(45) })] as [(String, [MixClip], @MainActor () async -> String)] {
            // The whole of it once, to know how much is read.
            fresh(clips)
            let whole = Stopping()
            SoundReader.next = whole.next
            let usually = await command(), after = StandIn.clips.map(describe)
            expect(StandIn.changes > 0 && whole.asked > 20, "\(name): \(usually), \(whole.asked) pieces read")
            // Its first piece, one in the middle and one near the end. How many there are is not quite the same every time.
            for pieces in [0, whole.asked / 2, whole.asked * 9 / 10] {
                fresh(clips)
                let before = StandIn.clips.map(describe), reader = Stopping(after: pieces)
                (SoundReader.next, SoundReader.patience) = (reader.next, 0.3)
                var said = await command()
                expect(said == told && begun.isEmpty && StandIn.log.isEmpty && StandIn.clips.map(describe) == before && record == nil, "\(name), nothing comes after \(pieces) pieces: \(said) \(begun) \(StandIn.log)")
                // In the same helper nothing is tried again.
                let asked = reader.asked
                said = await command()
                expect(said == told && reader.asked == asked && StandIn.log.isEmpty, "\(name), again in the same helper: \(said)")
                await anew(reader)
                said = await command()
                expect(said == usually && StandIn.clips.map(describe) == after, "\(name), in a new helper: \(said), not \(usually)")
            }
            // Stopped by the editor, it does not wait until the minute is over.
            fresh(clips)
            let reader = Stopping(after: whole.asked / 2)
            SoundReader.next = reader.next
            let run = Task { @MainActor in await command() }
            while reader.waiting == 0 { try? await Task.sleep(for: .milliseconds(5)) }
            let pressed = Date()
            run.cancel()
            let said = await run.value
            expect(said == "Stopped." && Date().timeIntervalSince(pressed) < 5 && StandIn.log.isEmpty && record == nil, "\(name), stopped while nothing comes: \(said)")
            await anew(reader)
        }

        // What an earlier run has on record stays, and Undo needs no sound.
        fresh(clips)
        let start = originals()
        await balance()
        await echo(45)
        let noted = try? Data(contentsOf: MixUndoRecord.file(for: StandIn.project, in: MixUndoRecord.folder)), reader = Stopping(after: 3)
        (SoundReader.next, SoundReader.patience) = (reader.next, 0.3)
        var said = await balance(.music)
        expect(said == told && noted != nil && (try? Data(contentsOf: MixUndoRecord.file(for: StandIn.project, in: MixUndoRecord.folder))) == noted, "nothing comes after two runs: \(said)")
        said = await undo()
        expect(said == "Put back 3 clips", "Undo while nothing comes: \(said)")
        expectBack(start, "two runs, a third without sound, Undo")
        await anew(reader)

        // It can also happen while a sound file or a shot is listened to. Taken for one in which nobody talks, a voice-over would
        // be set as low as music. Listening needs a speech model, so here the word comes from the message on the screen.
        for (name, extra, message) in [("a voice-over", voice, "listening to “vo1”"), ("a shot", clip("P", "shot.wav", 0, 90) { $0.name = "Product" }, "listening for words")] {
            for isEcho in [false, true] where isEcho || extra.audioOnly {
                fresh(talk() + [extra])
                var isTold = false
                func status(_ text: String) { if text.contains(message) { (isTold, SoundReader.isStuck) = (true, true) } }
                var balance = AudioBalance(), echo = EchoReduction()
                (balance.language, echo.language, echo.amount, balance.status, echo.status) = ("xx", "xx", 45, status, status)
                let (levels, room) = (balance, echo), said = await Self.said { try await isEcho ? room.run() : levels.run() }
                expect(isTold && said == told && StandIn.changes == 0 && record == nil, "nothing comes while \(name) is listened to, \(isEcho ? "echo" : "voices"): \(said)")
                await anew()
            }
        }
        // The older way listens once more when the volumes are set. They stay, and the report says what is missing.
        for isStuck in [false, true] {
            fresh(talk())
            let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Audio Balance Reports")
            try? FileManager.default.removeItem(at: folder)
            var isTold = false
            let said = await older { if $0.contains("listening for words") { (isTold, SoundReader.isStuck) = (true, isStuck) } }
            let report = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "no report"
            expect(isTold && StandIn["B"]!.volume > 11 && report.contains("macOS stopped handing out sound, so not every quiet clip could be listened to") == isStuck, "the older way\(isStuck ? ", nothing comes after the volumes are set" : ""): \(said) \(report)")
            await anew()
        }
    }

    // MARK: Random sequences

    /// Runs of every kind, stopped at random and with clips out of reach, with cuts, trims, slips, speed changes, deletions,
    /// moves, copies, new clips and changes by hand in between and during them. After every Undo that put everything back,
    /// and after a last one with everything in reach, every clip, every piece and every copy must be as its original was, but
    /// for what was changed by hand, and a new clip as it was made. From there on what a clip has then is its original.
    @MainActor static func random(_ seed: UInt64, trace: Bool) async {
        var random = Random(state: seed &* 7_919)
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        func pick<T>(_ list: [T]) -> T { list.randomElement(using: &random)! }
        func note(_ text: @autoclosure () -> String) { if trace { print("  " + text()) } }

        var clips = (0..<Int.random(in: 3...6, using: &random)).map { number in
            clip(String(Character(UnicodeScalar(65 + number)!)), pick(["near.wav", "near.wav", "far.wav"]), Double(Int.random(in: 0...28, using: &random)) / 2, Int.random(in: 90...300, using: &random)) { clip in
                clip.volume = pick([0, 0, -3.4, 5, 12, -6, 9])
                if chance(30) { (clip.loudness, clip.loudnessAmount, clip.loudnessUniformity) = pick([(true, 20, 50), (true, 36, 100), (false, 45, 100), (true, 0, 0)]) }
                if chance(20) { clip.gain = pick([4, -3, 0]) }
                if chance(25) { (clip.voiceIsolation, clip.isolationAmount) = pick([(true, 60), (false, 30), (true, 45)]) }
                if chance(15) { keyed(&clip, 0, -8) }
            }
        }
        clips += (0..<Int.random(in: 1...2, using: &random)).map { number in
            music("M\(number)", at: 40 + number * 250, 330) { clip in
                clip.volume = pick([0, -3, -12.5])
                if chance(20) { keyed(&clip, 0, -8) }
            }
        }
        fresh(clips)
        var start = originals()
        /// What was changed by hand, by clip.
        var hands = [String: Set<String>]()
        /// The clips a command has changed, with their pieces and copies. What is set by hand on any other clip is its original.
        var touched = Set<String>()
        var running = false
        func noteTouched() { touched.formUnion(StandIn.log.compactMap { $0.contains(": ") ? $0.components(separatedBy: ": ")[0] : nil }) }
        var pieces = 0
        /// A name for a new clip: before or after the others in the alphabet, as Final Cut's own identifiers fall at random.
        func named(_ id: String) -> String {
            pieces += 1
            let new = "\(pick(["", "0", "Z"]))\(id.prefix(while: { $0 != "." })).\(pieces)"
            if touched.contains(id) { touched.insert(new) }
            return new
        }
        func byHand(_ id: String, _ what: String) {
            if touched.contains(id) || running { hands[id, default: []].insert(what) } else { start[id] = StandIn[id] }
        }
        for clip in StandIn.clips { note("\(describe(clip)), \(clip.name) \(clip.sourceStart) + \(clip.frames)") }

        func edit() {
            noteTouched()
            guard let clip = StandIn.clips.randomElement(using: &random) else { return }
            switch Int.random(in: 0..<174, using: &random) {
            case 164..<169:
                guard clip.audioOnly == false else { return }
                let setting = pick([(true, 50, 60), (true, 28, 100), (false, clip.loudnessAmount, clip.loudnessUniformity)] as [(Bool, Double?, Double?)])
                StandIn.edit(clip.id) { ($0.loudness, $0.loudnessAmount, $0.loudnessUniformity) = setting }
                byHand(clip.id, "loudness")
                note("\(clip.id) Loudness to \(setting.0 ? "\(setting.1!)/\(setting.2!)" : "off") by hand")
            case 169..<174:
                let gain = pick([6.0, -4])
                StandIn.edit(clip.id) { $0.gain = gain }
                byHand(clip.id, "gain")
                note("\(clip.id) Gain to \(gain) by hand")
            case 130..<138:
                let by = Double(Int.random(in: -8...8, using: &random))
                guard !clip.retimed, by != 0, clip.sourceStart + by >= 0, clip.sourceStart + by + Double(clip.frames) / 30 <= 24 else { return }
                StandIn.edit(clip.id) { $0.sourceStart += by; $0.curveOrigin += by }
                note("slip \(clip.id) by \(by) s")
            case 138..<146:
                // The whole clock of the clip goes with its speed.
                let clock = pick([0.25, 0.5, 2])
                guard !clip.retimed, !clip.keyframed, Double(clip.frames) * clock > 20 else { return }
                let hidden = chance(25)
                StandIn.speed(clip.id, clock: clock, hidden: hidden)
                note("speed of \(clip.id) times \(1 / clock)\(hidden ? ", without a map" : "")")
            case 146..<156:
                guard clip.row == .main, clip.frames > 60 else { return }
                let new = named(clip.id), trim = pick([0, 0, 10, 45])
                (start[new], hands[new]) = (start[clip.id], hands[clip.id])
                copy(clip.id, new) { ($0.name, $0.row, $0.start, $0.frames, $0.sourceStart, $0.curveOrigin) = ($0.name + " copy \(pieces)", .connected, $0.start + trim, $0.frames - trim, $0.sourceStart + Double(trim) / 30, $0.curveOrigin + Double(trim) / 30) }
                note("copy \(clip.id) above itself as \(new), \(trim) frames shorter")
            case 156..<164:
                // Deleted, and the same take put in again from the browser: untouched, or set to something of its own.
                guard clip.row == .main, let at = StandIn.index(clip.id) else { return }
                let new = named(clip.id)
                var fresh = clip
                (fresh.id, fresh.volume, fresh.keyframed, fresh.curve, fresh.gain) = (new, pick([0, 0, -1.7, -20.3, 2, -3, -20]), false, nil, nil)
                (fresh.loudness, fresh.loudnessAmount, fresh.loudnessUniformity, fresh.voiceIsolation, fresh.isolationAmount) = (false, nil, nil, false, nil)
                if let plays = clip.played { (fresh.retimed, fresh.played, fresh.sourceStart, fresh.curveOrigin, fresh.frames) = (false, nil, plays.lowerBound, plays.lowerBound, Int((plays.upperBound - plays.lowerBound) * 30)) }
                StandIn.clips[at] = fresh
                StandIn.layOut()
                (start[new], hands[new]) = (fresh, [])
                note("\(clip.id) replaced by \(describe(fresh))")
            case 100..<107:
                // A new clip of a recording that is in use already, set by hand to nothing any command would set.
                let new = named("N"), song = clip.mediaKey == music("", at: 0, 1).mediaKey
                var fresh = song ? music(new, at: StandIn.clips.map { $0.start + $0.frames }.max()! + 30, 150) : self.clip(new, chance(50) ? "near.wav" : "far.wav", Double(Int.random(in: 0...28, using: &random)) / 2, 150)
                (fresh.sourceStart, fresh.curveOrigin) = song ? (3, 3) : (fresh.sourceStart, fresh.sourceStart)
                fresh.volume = pick([0, -1.7, -20.3, -9.6, 2, -3, -20])
                StandIn.clips.append(fresh)
                StandIn.layOut()
                start[new] = StandIn[new]
                note("new clip \(describe(fresh)), \(fresh.name) \(fresh.sourceStart) + \(fresh.frames)")
            case 107..<115:
                // A piece or a clip is made longer again, by as much as the recording holds.
                let by = Int.random(in: 1...30, using: &random), front = chance(50)
                let plays = clip.stretch(1 / 30.0) ?? (clip.sourceStart, Double(clip.frames) / 30), more = Double(by) / Double(clip.frames) * plays.seconds
                guard plays.start > more + 0.1, plays.start + plays.seconds + more < 24, clip.sourceStart > 1.1 else { return }
                StandIn.edit(clip.id) { clip in
                    clip.frames += by
                    if front { clip.sourceStart -= Double(by) / 30; clip.curveOrigin -= Double(by) / 30 }
                }
                note("lengthen \(clip.id) by \(by) at the \(front ? "start" : "end")")
            case 115..<123:
                guard let from = StandIn.index(clip.id), clip.row == .main else { return }
                StandIn.clips.insert(StandIn.clips.remove(at: from), at: Int.random(in: 0..<StandIn.clips.filter { $0.row == .main }.count, using: &random))
                StandIn.layOut()
                note("move \(clip.id) to \(StandIn[clip.id]!.start)")
            case 123..<130:
                guard clip.row == .main else { return }
                let new = named(clip.id)
                (start[new], hands[new]) = (start[clip.id], hands[clip.id])
                var copy = clip
                copy.id = new
                StandIn.clips.insert(copy, at: 0)
                StandIn.layOut()
                note("copy \(clip.id) to the start as \(new)")
            case 0..<55:
                guard clip.frames > 40 else { return }
                let new = named(clip.id), at = Int.random(in: 15...(clip.frames - 15), using: &random), second = chance(50)
                (start[new], hands[new]) = (start[clip.id], hands[clip.id])
                StandIn.cut(clip.id, at: at, new: new, keepSecond: second)
                note("cut \(clip.id) at \(at), \(new) is the \(second ? "first" : "second") piece")
            case 55..<75:
                guard clip.frames > 60 else { return }
                let by = Int.random(in: 1...20, using: &random), front = chance(50)
                StandIn.edit(clip.id) { clip in
                    clip.frames -= by
                    if front { clip.sourceStart += Double(by) / 30; clip.curveOrigin += Double(by) / 30 }
                }
                note("trim \(clip.id) by \(by) at the \(front ? "start" : "end")")
            case 75..<83:
                guard StandIn.clips.filter({ $0.row == .main }).count > 2 else { return }
                StandIn.delete(clip.id)
                note("delete \(clip.id)")
            case 83..<92:
                guard !clip.keyframed else { return }
                let level = pick([-15.0, -20, -3, 2, -96])
                StandIn.edit(clip.id) { $0.volume = level }
                byHand(clip.id, "volume")
                note("\(clip.id) to \(level) dB by hand")
            default:
                let amount = chance(60) ? 62 : pick([45.0, 70])
                StandIn.edit(clip.id) { ($0.voiceIsolation, $0.isolationAmount) = (true, amount) }
                byHand(clip.id, "isolation")
                note("\(clip.id) Voice Isolation to \(amount) by hand")
            }
        }
        for _ in 0..<Int.random(in: 4...9, using: &random) {
            if chance(45) { edit(); continue }
            StandIn.grouped = chance(50)
            if chance(35) { StandIn.stop = (Int.random(in: 0..<9, using: &random), chance(50)); StandIn.part = chance(50) ? nil : Int.random(in: 1...4, using: &random) }
            if chance(30) { StandIn.unreachable = Set(StandIn.clips.map(\.id).filter { _ in chance(30) }) }
            if chance(20) { StandIn.afterChanges = (Int.random(in: 1...8, using: &random), edit) }
            if chance(12) { StandIn.betweenChanges = (Int.random(in: 0...8, using: &random), { note("  after \(StandIn.changes) changes:"); edit() }) }
            if chance(8) { StandIn.stopReading = Int.random(in: 3...5, using: &random) }
            if chance(10) { StandIn.clicked = (Int.random(in: 1...6, using: &random), pick(StandIn.clips.map(\.id) + ["nothing"])) }
            let command = pick(["voices", "voices", "music", "echo 45", "echo 70", "echo 0", "undo"])
            let planned = "\(StandIn.stop.map { " stopped at \($0.at)\($0.late ? " late" : "")" } ?? "")\(StandIn.unreachable.isEmpty ? "" : ", out of reach \(StandIn.unreachable.sorted())")"
            let click = StandIn.clicked.map { " with a click on \($0.id) at reading \($0.reading)" } ?? ""
            let said: String
            running = true
            switch command {
            case "voices": said = await balance()
            case "music": said = await balance(.music)
            case "undo": said = await undo()
            default: said = await echo(Int(command.dropFirst(5))!)
            }
            running = false
            (StandIn.stop, StandIn.unreachable, StandIn.afterChanges, StandIn.clicked, StandIn.betweenChanges, StandIn.stopReading, StandIn.part, StandIn.grouped) = (nil, [], nil, nil, nil, nil, nil, false)
            noteTouched()
            note("\(command)\(planned)\(click): \(said) \(StandIn.log)")
            for clip in StandIn.clips { note("    \(describe(clip))") }
            // Nothing is left to undo, so whatever there is now is where the next run starts from.
            if command == "undo", said.hasPrefix("Put back"), !said.contains("could not") { check() }
        }
        let said = await undo()
        note("the last Undo: \(said) \(StandIn.log)")
        check()

        func check() {
            for clip in StandIn.clips {
                let off = changed(clip, since: start[clip.id]!).subtracting(hands[clip.id] ?? [])
                expect(off.isEmpty, "random sequence \(seed): \(off.sorted().joined(separator: ", ")) not back. \(describe(clip)), was \(describe(start[clip.id]))")
                start[clip.id] = clip
            }
            (hands, touched) = ([:], [])
        }
    }

    @MainActor static func main() async {
        let home = moveIn()
        for folder in [FileManager.SearchPathDirectory.moviesDirectory, .applicationSupportDirectory] {
            let place = FileManager.default.urls(for: folder, in: .userDomainMask)[0].path
            guard place.hasPrefix(home.path) else { print("FAILED: \(place) is not in the temporary home. Nothing was run."); exit(1) }
        }
        defer { try? FileManager.default.removeItem(at: home) }
        setvbuf(stdout, nil, _IONBF, 0)
        UserDefaults.standard.register(defaults: ["openReport": false, "balanceSnapshot": false])
        record(in: home)
        let began = Date()
        if let index = CommandLine.arguments.firstIndex(of: "--random"), index + 2 < CommandLine.arguments.count, let first = UInt64(CommandLine.arguments[index + 1]), let count = UInt64(CommandLine.arguments[index + 2]) {
            for seed in first..<(first + count) { await random(seed, trace: CommandLine.arguments.contains("--trace")) }
            print("\(count) random sequences in \(String(format: "%.1f", Date().timeIntervalSince(began))) s, \(failures) failures.")
            if failures > 0 { try? FileManager.default.removeItem(at: home); exit(1) }
            return
        }
        reads()
        await plain()
        await cutPieces()
        await leftAlone()
        await sameFootage()
        await foundAtRandom()
        await slipped()
        await whichOrigin()
        await newClips()
        await lengthened()
        await handsOnPieces()
        await olderRecord()
        await evenedLines()
        await keyframedByHand()
        await echoPieces()
        await stoppedEcho()
        await stoppedBalance()
        await clicks()
        await astray()
        await astrayUneven()
        await astrayInGroups()
        await afterStop()
        await goneOnByHand()
        await editingDays()
        await echoMessages()
        await echoUnheard()
        await edits()
        await messages()
        await announced()
        await standstill(in: home)
        for seed in 1...120 as ClosedRange<UInt64> { await random(seed, trace: false) }
        // From there on every run ended without a change, and many of these checks have nothing to say about that.
        expect(!SoundReader.isStuck, "the system stopped handing out sound on the way. That happens on macOS 27.2: run these checks again.")
        print(failures == 0 ? "All run checks passed in \(String(format: "%.1f", Date().timeIntervalSince(began))) s." : "\(failures) run checks failed.")
        if failures > 0 { try? FileManager.default.removeItem(at: home); exit(1) }
    }
}

/// Numbers that look random and are the same on every run.
struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        // The high bits of this generator are the good ones.
        let mixed = (state ^ (state >> 33)) &* 0xff51afd7ed558ccd
        return mixed ^ (mixed >> 33)
    }
    /// Between -1 and 1.
    mutating func noise() -> Double { Double(Int64(bitPattern: next() >> 11) % 2_000_001) / 1_000_000 - 1 }
}
