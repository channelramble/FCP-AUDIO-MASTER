import AppKit

/// Checks whole runs of the balance, the echo command and Undo against a stand-in for Final Cut Pro (tests/StandIn.swift).
/// The command that builds and runs them is in AGENTS.md, under "Checks":
///
///     swiftc -O -parse-as-library Helper/Sources/{Accessibility,BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,MixTimeline,MixLevels,MixPlan,MixReport,MixUndo,MixCurve,MixRides,MixLoudness,MixEcho,MixWorkflow,EchoWorkflow,Speech,SecondOpinion,LevelsDialog,CaptionStyleDialog}.swift tests/{ClipFixture,StandIn,RunTests}.swift -o /tmp/run-tests && /tmp/run-tests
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
        StandIn.afterReading = nil
        StandIn.afterChanges = nil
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
               clip("C", "near.wav", 3, 70) { $0.retimed = true; $0.isolationAmount = 30 }, music("M", at: 40, 90) { $0.volume = -12 }])
        let read = try! MixTimeline(clipboard: StandIn.copied())
        expect(read.clips.count == 4 && read.totalFrames == 220 && read.rate == 30, "the stand-in's timeline reads: \(read.clips.count) clips, \(read.totalFrames) frames")
        for clip in StandIn.clips {
            guard let found = read.clips.first(where: { $0.id == clip.id }) else { expect(false, "\(clip.id) is not read"); continue }
            expect(changed(found, since: clip).isEmpty && found.name == clip.name && found.start == clip.start && found.frames == clip.frames && abs(found.sourceStart - clip.sourceStart) < 0.001
                   && found.audioOnly == clip.audioOnly && found.retimed == clip.retimed && found.mediaKey == clip.mediaKey && found.row == clip.row, "reads as it is: \(describe(found)) at \(found.start) for \(describe(clip)) at \(clip.start)")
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
        let ran = await run(talk() + [clip("P", "shot.wav", 0, 90) { $0.name = "Product" }, voice])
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
        expect(said.hasPrefix("Balanced 4 clips."), "clips that moved while measuring: \(said)")
        expectSet(["A", "B", "C", "D"], "clips that moved while measuring")
        expect(StandIn["M"]?.volume == -8 && StandIn["X"]?.volume == 0 && StandIn["X"]?.loudness == false, "what is not in the plan stays as the editor has it: \(describe(StandIn["M"]))")
        await undo()
        expect(StandIn["M"]?.volume == -8, "also after Undo")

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
            await balance()
            expectSet(["A", "C", "D"], "a clip cut after \(count) changes")
            await undo()
            expectBack(start, "a clip cut after \(count) changes, Undo")
        }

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
        func closing(_ scope: BalanceScope, _ changed: Int, missed: Int = 0, alone: [String] = []) -> String { AudioBalance.closing(scope, changed: changed, missed: missed, alone: alone) }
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
            // Without a report nobody is sent looking for one.
            (AudioBalance.closing(.voices, changed: 12, missed: 0, alone: [], reported: false), "Balanced 12 clips. The report could not be saved in Movies."),
            (AudioBalance.closing(.music, changed: 2, missed: 1, alone: [], reported: false), "Balanced 2 music clips. 1 could not be reached. The report could not be saved in Movies."),
            (AudioBalance.closing(.voices, changed: 0, missed: 0, alone: [], reported: false), "Audio already balanced. Nothing changed."),
            (EchoReduction.closing(done: 4, missed: 0, amount: 45, reported: true), "Reduced echo on 4 clips with Voice Isolation 45. Report is in Movies › Audio Balance Reports"),
            (EchoReduction.closing(done: 4, missed: 0, amount: 45, reported: false), "Reduced echo on 4 clips with Voice Isolation 45. The report could not be saved in Movies."),
            (EchoReduction.closing(done: 0, missed: 2, amount: 0, reported: false), "Voice Isolation could not be taken off 2 clips. The report could not be saved in Movies."),
            // Stopped while it was still reading and listening, or on the way.
            (AudioBalance.stopped(undoing: false, begun: false), "Stopped. Nothing was changed."),
            (AudioBalance.stopped(undoing: true, begun: false), "Stopped. Nothing was changed."),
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

        // The echo command.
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

    /// Each command says once that it is about to change something: before the copy of the project is made, and not at
    /// all when there is nothing to change.
    @MainActor static func announced() async {
        UserDefaults.standard.register(defaults: ["balanceSnapshot": true])
        defer { UserDefaults.standard.register(defaults: ["balanceSnapshot": false]) }
        fresh(talk() + [music("M", at: 100, 330)])
        for (name, command) in [("voices", { await balance() }), ("music", { await balance(.music) }), ("echo", { await echo(45) })] as [(String, @MainActor () async -> String)] {
            var said = await command()
            expect(begun == [0] && StandIn.log.first == "menu Edit > Snapshot Project", "\(name): \(begun), \(said), \(StandIn.log.first ?? "nothing done")")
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
    }

    // MARK: Random sequences

    /// Runs of every kind, stopped at random and with clips out of reach, with cuts, trims, deletions, moves, copies, new
    /// clips and changes by hand in between and during them. After a last Undo with everything in reach every clip, every
    /// piece and every copy must be as its original was, but for what was changed by hand, and a new clip as it was made.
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
        var pieces = 0
        for clip in StandIn.clips { note("\(describe(clip)), \(clip.name) \(clip.sourceStart) + \(clip.frames)") }

        func edit() {
            guard let clip = StandIn.clips.randomElement(using: &random) else { return }
            switch Int.random(in: 0..<130, using: &random) {
            case 100..<107:
                // A new clip of a recording that is in use already, set by hand to nothing any command would set.
                pieces += 1
                let new = "N.\(pieces)", song = clip.mediaKey == music("", at: 0, 1).mediaKey
                var fresh = song ? music(new, at: StandIn.clips.map { $0.start + $0.frames }.max()! + 30, 150) : self.clip(new, chance(50) ? "near.wav" : "far.wav", Double(Int.random(in: 0...28, using: &random)) / 2, 150)
                (fresh.sourceStart, fresh.curveOrigin) = song ? (3, 3) : (fresh.sourceStart, fresh.sourceStart)
                fresh.volume = pick([0, -1.7, -20.3, -9.6])
                StandIn.clips.append(fresh)
                StandIn.layOut()
                start[new] = StandIn[new]
                note("new clip \(describe(fresh)), \(fresh.name) \(fresh.sourceStart) + \(fresh.frames)")
            case 107..<115:
                // A piece or a clip is made longer again, by as much as the recording holds.
                guard clip.sourceStart > 1.5, clip.sourceStart + Double(clip.frames) / 30 < 22 else { return }
                let by = Int.random(in: 1...30, using: &random), front = chance(50)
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
                pieces += 1
                let new = "\(clip.id.prefix(while: { $0 != "." })).\(pieces)"
                (start[new], hands[new]) = (start[clip.id], hands[clip.id])
                var copy = clip
                copy.id = new
                StandIn.clips.insert(copy, at: 0)
                StandIn.layOut()
                note("copy \(clip.id) to the start as \(new)")
            case 0..<55:
                guard clip.frames > 40 else { return }
                pieces += 1
                let new = "\(clip.id.prefix(while: { $0 != "." })).\(pieces)", at = Int.random(in: 15...(clip.frames - 15), using: &random), second = chance(50)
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
                StandIn.edit(clip.id) { $0.volume = -15 }
                hands[clip.id, default: []].insert("volume")
                note("\(clip.id) to -15 dB by hand")
            default:
                StandIn.edit(clip.id) { ($0.voiceIsolation, $0.isolationAmount) = (true, 62) }
                hands[clip.id, default: []].insert("isolation")
                note("\(clip.id) Voice Isolation to 62 by hand")
            }
        }
        for _ in 0..<Int.random(in: 4...9, using: &random) {
            if chance(45) { edit(); continue }
            if chance(35) { StandIn.stop = (Int.random(in: 0..<9, using: &random), chance(50)) }
            if chance(30) { StandIn.unreachable = Set(StandIn.clips.map(\.id).filter { _ in chance(30) }) }
            if chance(20) { StandIn.afterChanges = (Int.random(in: 1...8, using: &random), edit) }
            let command = pick(["voices", "voices", "music", "echo 45", "echo 70", "echo 0", "undo"])
            let planned = "\(StandIn.stop.map { " stopped at \($0.at)\($0.late ? " late" : "")" } ?? "")\(StandIn.unreachable.isEmpty ? "" : ", out of reach \(StandIn.unreachable.sorted())")"
            let said: String
            switch command {
            case "voices": said = await balance()
            case "music": said = await balance(.music)
            case "undo": said = await undo()
            default: said = await echo(Int(command.dropFirst(5))!)
            }
            (StandIn.stop, StandIn.unreachable, StandIn.afterChanges) = (nil, [], nil)
            note("\(command)\(planned): \(said) \(StandIn.log)")
            for clip in StandIn.clips { note("    \(describe(clip))") }
        }
        let said = await undo()
        note("the last Undo: \(said) \(StandIn.log)")
        for clip in StandIn.clips {
            let off = changed(clip, since: start[clip.id]!).subtracting(hands[clip.id] ?? [])
            expect(off.isEmpty, "random sequence \(seed): \(off.sorted().joined(separator: ", ")) not back. \(describe(clip)), was \(describe(start[clip.id]))")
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
        await newClips()
        await lengthened()
        await handsOnPieces()
        await olderRecord()
        await evenedLines()
        await keyframedByHand()
        await echoPieces()
        await stoppedEcho()
        await echoMessages()
        await echoUnheard()
        await edits()
        await messages()
        await announced()
        for seed in 1...120 as ClosedRange<UInt64> { await random(seed, trace: false) }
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
