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
        for (name, samples) in [("near.wav", phrases(seconds: 24, tail: 0.6, scale: 1)), ("far.wav", phrases(seconds: 24, tail: 0.6, scale: 0.3)), ("music.wav", hum)] {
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
        do { return try await run() } catch { return error is CancellationError ? "Stopped." : error.localizedDescription }
    }
    @MainActor @discardableResult static func balance(_ scope: BalanceScope = .voices) async -> String {
        var balance = AudioBalance()
        balance.scope = scope
        return await said { try await balance.run() }
    }
    @MainActor @discardableResult static func undo() async -> String { await said { try await AudioBalance().undo() } }
    @MainActor @discardableResult static func echo(_ amount: Int) async -> String {
        var echo = EchoReduction()
        echo.amount = amount
        return await said { try await echo.run() }
    }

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
        reads()
        await plain()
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
