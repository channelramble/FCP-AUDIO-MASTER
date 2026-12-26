import AppKit
import IOKit.pwr_mgt
import os

/// Checks for whole edits: from what was heard to the project file (`AIEdit.make`), the handing over, the library on disk, and the
/// commands that come in while an edit runs (`CaptionService` in Main.swift).
///
/// The footage is made up here: small sound files, and what was heard in them, put where the helper keeps it, so that nothing
/// is listened to. Shell scripts answer in the place of Claude Code and Codex, StandIn.swift stands in for Final Cut, and the
/// library is a folder. Nothing is shown and nobody's clipboard is touched. Where Final Cut Pro is installed the project files
/// are held against its own description of them too. Elsewhere, FCPXML_DTD can name a copy of its FCPXMLv1_11.dtd.
///
/// Much of it is waiting, for what comes a few seconds later or must not come. So the program starts itself once for each part,
/// side by side, and takes as long as the longest: about twelve seconds. With the name of a part it runs that one alone.
/// Run: tests/run.zsh edit
@MainActor final class Notice {
    static var said = [String]()
    /// Whether the last message goes by itself.
    static var passing = false
    /// The real one stays on the screen for that long too.
    private var ends = Date.distantPast
    var isShowing: Bool { Date() < ends }
    func show(_ message: String, lasting seconds: TimeInterval? = nil) {
        Self.said.append(message)
        (Self.passing, ends) = (seconds != nil, seconds.map { Date().addingTimeInterval($0) } ?? .distantFuture)
    }
    func hide() { ends = .distantPast }
}

@MainActor struct CaptionWorkflow {
    static var work: () async throws -> String = { "Added" }
    var status: (String) -> Void = { _ in }
    var rehearsal: URL?
    var again = false
    var onlyProject: String?
    var limit = CaptionLimit()
    var limited: (CaptionLimit) -> Void = { _ in }
    func run() async throws -> String { try await Self.work() }
}

/// What the helper asks of Final Cut beyond what the balance does.
extension FinalCut {
    nonisolated(unsafe) static var looks = 0
    static var running: NSRunningApplication? { looks += 1; return nil }
    var blockingWindow: String? { StandIn.blocking }
}
extension EditReviews.Last.Found {
    var word: String { "\(self)" }
}
extension FinalCut.Process {
    var bundleURL: URL? { EditFlowTests.application }
    var bundleIdentifier: String? { nil }
}

/// The helper quits when it has nothing to do. That would end the checks, and look as if all had passed. Here it is counted.
final class Host: NSObject, NSApplicationDelegate {
    static var quits = 0
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { Self.quits += 1; return .terminateCancel }
}

@main struct EditFlowTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    /// What an attempt ends with: its error in words, or nothing.
    static func fault(_ work: () async throws -> Void) async -> String {
        do { try await work(); return "" } catch { return error is CancellationError ? "stopped" : error.localizedDescription }
    }

    static func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    /// Waits for something to come true, and complains when it has not within the time.
    @MainActor static func comes(_ message: @autoclosure () -> String, within seconds: Double = 20, line: Int = #line, _ condition: () -> Bool) async {
        let ends = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < ends else { return expect(false, message(), line: line) }
            await sleep(0.02)
        }
    }

    /// A window of the helper that is open for a while. The run loop is in a mode of its own then, inside a turn of the main queue
    /// that does not end, and nothing that waits for the main thread gets on.
    @MainActor static func window(while isOpen: @escaping () -> Bool) async {
        _ = NSApplication.shared
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                while isOpen() { RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.02)) }
                continuation.resume()
            }
        }
    }

    // MARK: Footage

    /// A line that is said in a recording.
    struct Line {
        var text: String, start: Double, end: Double, level: Float
        init(_ text: String, _ start: Double, _ end: Double, _ level: Float = -20) { (self.text, self.start, self.end, self.level) = (text, start, end, level) }
    }

    static let footage = [
        [Line("So this is the new lamp and it is-", 1, 3.5), Line("So this is the new lamp and it is really bright.", 6, 10), Line("It has three levels and a clip.", 12, 15), Line("Call me on five five five oh one two three.", 18, 21)],
        [Line("The price is forty dollars.", 1, 4), Line("I would not buy it again, honestly.", 8, 12), Line("Can you pass me the cable?", 16, 18, -44), Line("That is it, see you next time.", 22, 25)],
    ]
    static let seconds = 30.0
    /// Everything of this run is in here, and says so: other checks may be running beside this one.
    static let room = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("flow", isDirectory: true)
    static let mark = "LAMP-\(UUID().uuidString.prefix(8))"

    static func hearing(_ lines: [Line], seconds: Double = seconds) -> EditHearing {
        var levels = [Float](repeating: -60, count: Int(seconds * 100)), words = [SpokenWord]()
        for line in lines {
            for index in Int(line.start * 100)..<Int(line.end * 100) { levels[index] = line.level }
            let said = line.text.split(separator: " ").map(String.init), each = (line.end - line.start) / Double(said.count)
            words += said.enumerated().map { SpokenWord(text: $1, start: line.start + Double($0) * each, end: line.start + Double($0 + 1) * each) }
        }
        return EditHearing(levels: levels, words: words, by: "whisper", parts: [EditStretch(start: 0, end: seconds)])
    }

    /// A sound file that is loud where something is said, and rises and falls there as speech does.
    static func write(_ lines: [Line], to file: URL) throws {
        let rate = 16000, count = Int(seconds) * rate
        var samples = [Int16](repeating: 0, count: count), state: UInt32 = 7
        for index in samples.indices {
            state = state &* 1664525 &+ 1013904223
            let time = Double(index) / Double(rate), level = lines.first { $0.start <= time && time < $0.end }.map { $0.level - (Int(time * 8) % 2 == 0 ? 0 : 14) } ?? -60
            samples[index] = Int16((Double(Int32(bitPattern: state)) / 2147483648 * 1.7 * pow(10, Double(level) / 20) * 32767).rounded())
        }
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var data = Data("RIFF".utf8) + little(UInt32(36 + count * 2)) + Data("WAVEfmt ".utf8) + little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1))
        data += little(UInt32(rate)) + little(UInt32(rate * 2)) + little(UInt16(2)) + little(UInt16(16)) + Data("data".utf8) + little(UInt32(count * 2))
        data += samples.withUnsafeBytes { Data($0) }
        try data.write(to: file)
    }

    /// Puts down what was heard in a file, as if somebody had listened to it.
    static func remember(_ hearing: EditHearing, _ identifier: String, _ file: URL, line: Int = #line) {
        guard let key = AIEdit.key(identifier, file) else { return expect(false, "\(file.lastPathComponent) cannot be looked at", line: line) }
        EditListener.remember(hearing, as: key)
    }

    /// The recordings' files. They lie in the library.
    static func files() -> [URL] { footage.indices.map { event.appendingPathComponent("Original Media/lamp-\($0 + 1).wav") } }

    /// Those lines as an edit gets them.
    static func shoot() -> (shoot: EditShoot, files: [URL]) {
        var shoot = EditShoot(frame: RationalTime(1, 30), width: 1920, height: 1080)
        for index in footage.indices {
            var asset = EditAsset(identifier: "media-\(index + 1)", name: "IMG_\(index + 1) & \(mark)", start: RationalTime(3600, 1), length: RationalTime(Int64(seconds), 1))
            (asset.format, asset.frame, asset.width, asset.height, asset.channels, asset.rate) = ("FFVideoFormat1080p30", RationalTime(100, 3000), 1920, 1080, 1, 16000)
            var media = MediaReference()
            (media.identifier, media.relativePath) = (asset.identifier, "Original Media/lamp-\(index + 1).wav")
            shoot.recordings.append(.init(name: asset.name, asset: asset, media: media, parts: [EditStretch(start: 0, end: seconds)], role: "dialogue"))
            shoot.seconds += seconds
        }
        return (shoot, files())
    }

    /// The number a line has in the transcript.
    static func number(_ start: String) -> Int {
        var phrases = [EditPhrase]()
        for (index, lines) in footage.enumerated() {
            let heard = hearing(lines)
            phrases += EditPhrase.phrases(of: heard.sound, words: heard.spoken, recording: index, within: [EditStretch(start: 0, end: seconds)], from: phrases.count + 1)
        }
        return phrases.last { $0.text.hasPrefix(start) }?.id ?? -1
    }

    // MARK: The library

    static let library = room.appendingPathComponent("Home.fcpbundle", isDirectory: true)
    /// The event has a colon in its name, which the Finder shows as a slash. Final Cut shows the colon, and refuses a slash.
    static let event = library.appendingPathComponent("Day 1:2", isDirectory: true)

    /// A folder as Final Cut keeps an event or a project.
    static func store(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: folder.appendingPathComponent("CurrentVersion.fcpevent"))
    }

    static func make(library: URL, called id: String) throws {
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["libraryID": id], format: .binary, options: 0).write(to: library.appendingPathComponent("Settings.plist"))
        try Data("db".utf8).write(to: library.appendingPathComponent("CurrentVersion.flexolibrary"))
    }

    /// Final Cut taking a project file in: where the file says there is a new project after a moment.
    static func takeIn(_ file: URL, after seconds: Double) async throws {
        let document = try XMLDocument(contentsOf: file)
        func said(_ path: String) -> String { (try? document.nodes(forXPath: path))?.first?.stringValue ?? "" }
        guard let library = URL(string: said("//option[@key='library location']/@value")) else { return }
        await sleep(seconds)
        // "You may not use ‘/’ or the return key in names. The file name is invalid."
        guard ![said("//event/@name"), said("//project/@name")].contains(where: { $0.contains("/") || $0.contains("\n") }) else { return }
        try store(library.appendingPathComponent(said("//event/@name")).appendingPathComponent(said("//project/@name")))
    }

    // MARK: Claude Code

    /// The folder with the scripts. What they say and do is in files beside them.
    static let desk = room.appendingPathComponent("desk", isDirectory: true)

    static func put(_ text: String?, _ name: String) {
        let file = desk.appendingPathComponent(name)
        if let text { try? text.write(to: file, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: file) }
    }
    static func got(_ name: String) -> String { (try? String(contentsOf: desk.appendingPathComponent(name), encoding: .utf8)) ?? "" }

    static func writeTools() throws {
        try FileManager.default.createDirectory(at: desk, withIntermediateDirectories: true)
        let claude = """
        #!/bin/sh
        here="$(dirname "$0")"
        [ "$1" = "--version" ] && { echo "$(cat "$here/version") (Claude Code)"; exit 0; }
        [ "$1 $2" = "auth status" ] && { cat "$here/signed.json"; sleep "$(cat "$here/slow")"; exit 0; }
        # Whether signing in and updating work is a matter of whether there is something to become.
        [ "$1 $2" = "auth login" ] && { echo in >> "$here/errands"; [ -f "$here/hang" ] && { echo $$ > "$here/pid"; exec sleep 600; }; sleep 0.3; [ -f "$here/approved" ] && { cat "$here/approved" > "$here/signed.json"; echo "The lamp is lit"; exit 0; }; echo "Login failed: nobody lit the lamp" >&2; exit 1; }
        [ "$1" = "update" ] && { echo update >> "$here/errands"; [ -f "$here/away" ] && mv "$0" "$0.old"; sleep "$(cat "$here/takes")"; [ -f "$here/away" ] && mv "$0.old" "$0"; [ -f "$here/newer" ] && cat "$here/newer" > "$here/version"; [ -f "$here/breaks" ] && : > "$0"; echo "Ask whoever brought the lamp"; exit 0; }
        kind=cut last= rules=
        for word in "$@"; do
            case "$word" in *'"fixes"'*) kind=fixes ;; esac
            [ "$last" = "--system-prompt-file" ] && rules="$word"
            last="$word"
        done
        printf x >> "$here/$kind.calls"
        { printf '%s\\n' "$@"; [ -f "$rules" ] && cat "$rules"; } > "$here/$kind.told"
        cat > "$here/$kind.asked"
        echo $$ > "$here/pid"
        [ -f "$here/hang" ] && exec sleep 600
        [ -f "$here/stubborn" ] && { trap '' TERM; exec sleep 600; }
        sleep "$(cat "$here/thinks")"
        cat "$here/$kind.json"
        """
        let codex = """
        #!/bin/sh
        here="$(dirname "$0")"
        [ "$1" = "--version" ] && { echo "codex-cli 0.900.0"; exit 0; }
        [ "$1 $2" = "login status" ] && { cat "$here/signed.txt"; exit 0; }
        while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
        cat > "$here/codex.asked"
        cat "$here/codex.json" > "$out"
        """
        for (name, text) in [("claude", claude), ("codex", codex)] {
            put(text, name)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desk.appendingPathComponent(name).path)
        }
    }

    /// Claude Code when something is wrong.
    static func complain(_ words: String) { put("{\"type\": \"result\", \"is_error\": true, \"result\": \"\(words)\"}", "cut.json") }

    /// The answer: which lines stay, which goes though it was said only once, and what opens the video.
    static func answer(keep: [String]) -> String {
        """
        {"keep": "\(keep.map { String(number($0)) }.joined(separator: ","))", "once": [{"ids": "\(number("I would not"))", "why": "an opinion that is not needed"}], "hold": [],
         "cold_open": "\(number("The price"))", "cold_open_others": "\(number("That is it")), \(number("The price")), \(number("I would not")), \(number("It has three"))", "unsure": "\(number("It has three"))", "careful": [{"ids": "\(number("Call me"))", "why": "a phone number"}]}
        """
    }

    /// Everything as it is at the beginning of a check.
    static func reset() {
        let kept = answer(keep: ["So this is the new lamp and it is really", "It has three", "Call me", "The price", "Can you", "That is it"])
        put("{\"structured_output\": \(kept)}", "cut.json")
        put(kept, "codex.json")
        put("{\"structured_output\": {\"fixes\": []}}", "fixes.json")
        put("0", "slow"); put("0", "thinks")
        put("{\"loggedIn\": true, \"note\": \"\(mark)\"}", "signed.json"); put("Logged in", "signed.txt")
        put("2.9.0", "version"); put("0.3", "takes")
        UserDefaults.standard.set(nil, forKey: "edit.lack.claude")
        for name in ["errands", "approved", "newer", "breaks", "away", "hang", "stubborn", "cut.calls", "fixes.calls", "cut.asked", "fixes.asked", "codex.asked", "pid"] { put(nil, name) }
    }

    /// What of this run is in the folder for passing things, by name or by what is written in it.
    static func leftovers() -> [String] {
        let folder = FileManager.default.temporaryDirectory
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("fcp-toolkit-") }.flatMap { item -> [String] in
            let inside = FileManager.default.enumerator(at: item, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
            return inside.filter { ["txt", "json"].contains($0.pathExtension) && ((try? String(contentsOf: $0, encoding: .utf8))?.contains(mark) ?? false) }.map(\.path)
        }
    }

    // MARK: Edits

    static let form: URL? = ProcessInfo.processInfo.environment["FCPXML_DTD"].map { URL(fileURLWithPath: $0) }
        ?? finalCutIDs.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.compactMap(EditLibrary.description).first

    static func job(_ style: EditStyle, _ change: (inout EditOptions) -> Void = { _ in }) -> AIEdit.Job {
        let (shoot, files) = shoot()
        var options = EditOptions()
        (options.mind, options.balance) = (.claude, false)
        change(&options)
        return AIEdit.Job(project: "Lamps", shoot: shoot, files: files, home: EditHome(library: library, event: "Day 1:2"), name: "Lamps – \(style.title)", options: options, form: form)
    }

    /// The words of each piece of the new project, the teaser marked with > and what is switched off with -.
    static func lines(_ result: AIEdit.Result) -> [String] {
        result.project.pieces.map { piece in
            (piece.isOpening ? "> " : piece.isOn ? "" : "- ") + result.report.phrases.filter { piece.phrases.contains($0.id) }.map(\.text).joined(separator: " / ")
        }
    }

    @MainActor static var said = [String]()

    @MainActor static func run(_ style: EditStyle, _ change: (inout EditOptions) -> Void = { _ in }, line: Int = #line) async throws -> AIEdit.Result {
        said = []
        var edit = AIEdit(style: style)
        edit.status = { said.append($0) }
        let job = job(style, change), result = try await edit.make(job)
        let wrong = await fault { try EditLibrary.check(result.document, against: form) }
        expect(wrong.isEmpty, "the project file is refused: \(wrong)", line: line)
        expect(result.document.contains("<event name=\"Day 1:2\">") && result.document.contains("<project name=\"Lamps – \(style.title)\">"), "it names the event and the project", line: line)
        // With a slash at its end the address would be that of a folder, and Final Cut could make a library in there.
        expect(result.document.contains("<option key=\"library location\" value=\"file://\(library.path)\"/>"), "it names the library: \(result.document.prefix(400))", line: line)
        expect(leftovers().isEmpty, "left behind: \(leftovers())", line: line)
        return result
    }

    @MainActor static func edits() async throws {
        reset()
        let kept = ["So this is the new lamp and it is really bright.", "It has three levels and a clip.", "Call me on five five five oh one two three.", "The price is forty dollars.", "Can you pass me the cable?", "That is it, see you next time."]

        // At the desk, balanced: the teaser, then what stays, in the order it was shot.
        var result = try await run(.tech) { $0.balance = true; $0.note = "Keep the \(mark) price." }
        expect(lines(result) == ["> " + kept[3]] + kept, "the pieces: \(lines(result))")
        expect(result.project.dissolve > 0 && result.document.contains("COMING UP..."), "the teaser dissolves and says what it is")
        expect(result.project.sounds.count == result.project.pieces.count && result.document.contains("<adjust-loudness"), "every piece has its Loudness: \(result.project.sounds.count) of \(result.project.pieces.count)")
        expect(said == ["Edit Tech: Claude is reading what was said. This takes a minute or two…", "Edit Tech: measuring the voices…"], "what it said: \(said)")
        expect(got("cut.asked").contains("== clip 2, IMG_2 & \(mark), 30 s") && got("cut.asked").contains("| The price is forty dollars."), "Claude gets the transcript: \(got("cut.asked"))")
        expect(got("cut.told").contains("Keep the \(mark) price."), "and the note")
        let report = result.report.text
        // Other lines for the teaser: neither its own nor one that went.
        expect(report.contains("\n\nOTHER LINES THAT WOULD DO FOR THE TEASER, if you like one better:\n  0:07  “It has three levels and a clip.” (IMG_1 & \(mark) 0:12)\n  0:19  “That is it, see you next time.” (IMG_2 & \(mark) 0:22)\n\n"), "other teasers: \(report)")
        for text in ["“I would not buy it again, honestly.”", "an opinion that is not needed", "IMG_2 & \(mark) 0:08", "“So this is the new lamp and it is-”", "“Call me on five five five oh one two three.”", "a phone number", "“Lamps”", "“Day 1:2”", "Claude", "Voices balanced to -5.5 dB, nothing over -4 dB."] {
            expect(report.contains(text), "the report lacks “\(text)”:\n\(report)")
        }
        expect(result.project.marks.map(\.text) == ["Cut: “I would not buy it again, honestly.” – an opinion that is not needed"], "a marker where the line went: \(result.project.marks)")

        // The sound of a piece is measured where its words are in the file, and brought to the levels that were chosen.
        let louder = result.project.sounds, places = OSAllocatedUnfairLock(initialState: [(file: URL, start: Double, end: Double)]())
        var measured = AIEdit(style: .tech)
        measured.measure = { file, start, duration, tracks in
            places.withLock { $0.append((file, start, start + duration)) }
            return await LevelMeter.read(file, from: start, duration: duration, tracks: tracks)
        }
        result = try await measured.make(job(.tech) { $0.balance = true; $0.levels = BalanceLevels(speech: -12, limit: -8) })
        for (index, piece) in result.project.pieces.enumerated() {
            let words = result.report.phrases.filter { piece.phrases.contains($0.id) }.map(\.stretch), file = files()[piece.recording]
            expect(places.withLock { $0 }.contains { $0.file == file && abs($0.start - words[0].start) < 1 && (0..<EditRhythm.of(.tech).ending + 0.5).contains($0.end - words.last!.end) }, "piece \(index) is not measured where it plays: \(words) \(places.withLock { $0 })")
            let loud = louder[index]?.volume ?? 0, quiet = result.project.sounds[index]?.volume ?? 0
            expect(quiet < loud - 2, "piece \(index) is not brought to the levels that were chosen: \(loud) dB and \(quiet) dB")
        }

        // The F-word gets a tone in the teaser, and not where it stands in the video.
        let word = String(String.UnicodeScalarView("shpxvat".unicodeScalars.map { UnicodeScalar(($0.value - 97 + 13) % 26 + 97)! }))
        var rude = job(.tech)
        rude.shoot.recordings[1].asset.identifier = "rude"
        remember(hearing([Line("The \(word) price is forty dollars.", 1, 4)] + footage[1].dropFirst()), "rude", files()[1])
        result = try await AIEdit(style: .tech).make(rude)
        expect(result.project.pieces.filter(\.isBleeped).map(\.isOpening) == [true] && result.document.contains("<asset-clip ref=\"tone\""), "a word that gets a tone: \(result.project.pieces)")

        // What goes stays in the timeline, switched off.
        result = try await run(.tech) { $0.leaveCuts = true; $0.opening = false }
        expect(lines(result) == ["- So this is the new lamp and it is-", kept[0], kept[1], kept[2], kept[3], "- I would not buy it again, honestly.", kept[4], kept[5]], "with the cuts left in: \(lines(result))")
        expect(result.document.contains("name=\"CUT · I would not buy it again, honestly.\"") && result.report.text.contains("switched off"), "they are named, and the report says where they are")
        expect(!result.report.text.contains("TEASER"), "nothing about a teaser nobody wanted: \(result.report.text)")
        expect(result.project.sounds.isEmpty && !result.document.contains("<adjust-loudness"), "nothing is balanced unasked")

        // A day out with captions: the one quiet line gets one, and Claude reads it over.
        put("{\"structured_output\": {\"fixes\": [{\"n\": 1, \"text\": \"Can you pass me the table?\"}]}}", "fixes.json")
        result = try await run(.vlog) { $0.captions = true }
        expect(result.project.captions.map(\.text) == ["\"Can you pass me the table?\""], "the captions: \(result.project.captions)")
        expect(result.document.contains("Can you pass me the table?") && got("fixes.asked").contains("1. [clip 2, 15.9] Can you pass me the cable?") && got("fixes.asked").contains("== clip 1"), "it was read over with the talk in view: \(got("fixes.asked").suffix(200))")
        expect(said == ["Edit Vlog: Claude is reading what was said. This takes a minute or two…", "Edit Vlog: Claude is checking 1 caption…"], "what it said: \(said)")
        // Same saved shoot, different project output. Only the first copy needs a review.
        do {
            let edit = AIEdit(style: .vlog)
            var initial = job(.vlog) { $0.captions = true }
            let thought = try await edit.think(initial)
            let place = room.appendingPathComponent("Saved with captions")
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: place) }
            let spellings = CaptionBuilder.spellings
            defer { CaptionBuilder.spellings = spellings }
            CaptionBuilder.spellings = ["you": "you please"]
            put(#"{"structured_output":{"fixes":[{"n":1,"text":"Can you please pass me the table?"}]}}"#, "fixes.json")
            put(nil, "fixes.calls")
            let fresh = try await edit.build(initial, thought, savedIn: place)
            expect(fresh.project.captions.first?.text == "\"Can you please pass me the table?\"", "a reviewed phrase was expanded twice: \(fresh.project.captions)")
            initial.options.leaveCuts = true
            put(#"{"is_error":true,"result":"Overloaded"}"#, "fixes.json")
            let again = try await edit.build(initial, thought, savedIn: place)
            expect(got("fixes.calls") == "x" && again.project.captions.contains { $0.text.contains("table") }, "changing only the disabled clips spent another review or lost a correction")
            expect(again.project.captions.first?.text == "\"Can you please pass me the table?\"", "a cached phrase was expanded twice: \(again.project.captions)")
            // A different transcript cannot inherit a correction even if the same caption and its timing survive.
            var other = thought
            other.phrases[0].words[0].text += " More."
            let failed = try await edit.build(initial, other, savedIn: place)
            expect(got("fixes.calls") == "xx" && failed.project.captions.contains { $0.text.contains("cable") }, "reused the review of different speech")
            put(#"{"structured_output":{"fixes":[]}}"#, "fixes.json")
            _ = try await edit.build(initial, other, savedIn: place)
            _ = try await edit.build(initial, other, savedIn: place)
            expect(got("fixes.calls") == "xxx", "failed reviews retry and a valid empty answer lasts")
            // Another model or effort must not silently inherit the last one's answer.
            let line = EditJudge.Line(recording: 1, second: 15.9, text: "Can you pass me the cable?")
            let agent = initial.options.agent
            var proof = EditReviews.Proof(in: place, agent: agent, fullEffort: false, transcript: "A")
            proof.record(line, correction: "Can you pass me the table?")
            let numbered = EditJudge.Line(recording: 1, second: 19, text: "1 is the winner.")
            let answer = ["fixes": [["n": 2, "text": "1. It is the winner."] as [String: Any]]]
            let fixed = EditJudge.fixes(from: answer, for: [line.text, numbered.text])
            proof.record(numbered, correction: fixed[1])
            try proof.save(in: place)
            func reread(_ agent: EditJudge.Agent, full: Bool = false) -> EditReviews.Proof {
                EditReviews.Proof(in: place, agent: agent, fullEffort: full, transcript: "A")
            }
            expect(reread(agent).correction(line)?.contains("table") == true, "a matching review is reused")
            expect(reread(agent).correction(numbered) == "1. It is the winner.", "a spoken number must survive validation after leaving its numbered batch")
            var changed = line
            changed.second += 1
            expect(reread(agent).correction(changed) == nil, "identical words elsewhere are independent")
            expect(reread(agent, full: true).correction(line) == nil && reread(.init(mind: .codex)).correction(line) == nil, "new effort and provider need a new review")
            proof.record(line, correction: "Entirely unrelated.")
            try proof.save(in: place)
            expect(reread(agent).correction(line) == nil, "a damaged cache is not trusted")
            try Data("incomplete".utf8).write(to: place.appendingPathComponent("proofreading.json"))
            expect(reread(agent).correction(line) == nil, "malformed review files are optional")
        }
        // When that fails, the captions are as they were heard, and the edit is none the worse.
        put("{\"is_error\": true, \"result\": \"Overloaded\"}", "fixes.json")
        result = try await run(.vlog) { $0.captions = true; $0.leaveCuts = true; $0.balance = true }
        expect(result.project.captions.map(\.text) == ["\"Can you pass me the cable?\""] && result.report.notes.contains("Claude could not read the captions over, so they are as they were heard."), "captions nobody read over: \(result.project.captions) \(result.report.notes)")
        put(nil, "fixes.calls")
        result = try await run(.vlog)
        expect(result.project.captions.isEmpty && got("fixes.calls").isEmpty && !result.document.contains("Can you pass me"), "no captions unasked")

        // A teaser of two lines that nobody asked for is offered as the one it is, and not in halves.
        let price = number("The price"), cable = number("Can you"), whole = got("cut.json")
        put(whole.replacingOccurrences(of: "\"cold_open\": \"\(price)\"", with: "\"cold_open\": \"\(price), \(cable)\""), "cut.json")
        let thought = try await AIEdit(style: .tech).think(job(.tech) { $0.opening = false })
        expect(thought.decision.opening.isEmpty && thought.decision.teaser == [price, cable] && !thought.decision.openings.isEmpty && !thought.decision.openings.contains(cable), "a teaser nobody asked for: \(String(describing: thought.decision.teaser)) \(thought.decision.openings)")
        result = try await run(.tech)
        expect(result.project.pieces.filter(\.isOpening).flatMap(\.phrases) == [price, cable] && result.report.decision.teaser == nil, "and one that somebody did: \(lines(result))")
        put(whole, "cut.json")

        // The rules on this Mac ask nobody, and say that there is no teaser.
        put(nil, "cut.calls")
        result = try await run(.tech) { $0.mind = .own }
        expect(!result.project.pieces.isEmpty && got("cut.calls").isEmpty, "nobody is asked")
        expect(result.report.notes.contains("There is no teaser: the rules on this Mac cannot choose one.") && result.report.text.contains("the rules on this Mac."), "the report says who decided: \(result.report.notes)")

        // Codex takes the question another way.
        result = try await run(.tech) { $0.mind = .codex }
        expect(lines(result) == ["> " + kept[3]] + kept && got("codex.asked").contains("| The price is forty dollars.") && got("codex.asked").contains("THE TRANSCRIPT"), "decided by Codex: \(lines(result))")

        // Without the title there are no captions, and the report says how to get it.
        var bare = job(.vlog) { $0.captions = true }
        bare.hasTitle = false
        result = try await AIEdit(style: .vlog).make(bare)
        expect(result.project.captions.isEmpty && !result.document.contains("<title") && result.report.notes.contains { $0.contains("has no captions. Run the installer again") }, "without the title: \(result.report.notes)")

        // A recording without sound, or with its volume all the way down, has nothing to judge it by. It stays whole, and the report says
        // where it is.
        put("{\"structured_output\": {\"keep\": \"1\", \"once\": [], \"hold\": [], \"cold_open\": \"\", \"unsure\": \"\", \"careful\": []}}", "cut.json")
        for isTurnedDown in [false, true] {
            var mute = job(.tech)
            mute.shoot.recordings[0].isMute = true
            if isTurnedDown { mute.shoot.recordings[0].settings = [(0, EditSetting(role: "dialogue", volume: EditSetting.silence))] } else { mute.shoot.recordings[0].asset.hasAudio = false }
            result = try await AIEdit(style: .tech).make(mute)
            expect(result.project.pieces.first == EditPiece(recording: 0, first: 0, end: 900, phrases: []) && result.report.notes.contains("There is no teaser: no short moment stood out for one."), "a mute clip stays whole: \(result.project.pieces)")
            expect(result.report.text.contains("\nCLIPS WITHOUT SOUND.") && result.report.text.contains(" Trim them to what it needs:\n  0:00  IMG_1 & \(mark), 0:30 long\n"), "and is named: \(result.report.text)")
        }

        // A clip with sound in which nobody speaks. When what goes is left in the timeline, it is there under a name that says why.
        var wordless = job(.tech) { $0.leaveCuts = true }
        wordless.shoot.recordings[0].asset.identifier = "wordless"
        remember(EditHearing(levels: hearing(footage[0]).sound.levels, words: [], by: "whisper", parts: [EditStretch(start: 0, end: seconds)]), "wordless", files()[0])
        put("{\"structured_output\": {\"keep\": \"5-99\", \"once\": [], \"hold\": [], \"cold_open\": \"\", \"unsure\": \"\", \"careful\": []}}", "cut.json")
        result = try await AIEdit(style: .tech).make(wordless)
        expect(result.project.pieces.first.map { !$0.isOn && $0.recording == 0 && $0.frames == 900 } ?? false && result.project.titles[0] == "CUT · no words" && result.document.contains("name=\"CUT · no words\""), "a clip without a word: \(result.project.pieces) \(result.project.titles)")
        expect(result.project.marks.isEmpty, "a mark for what is there: \(result.project.marks)")
        // When it is taken out, it leaves a mark that calls it what the report does.
        wordless.options.leaveCuts = false
        result = try await AIEdit(style: .tech).make(wordless)
        let gone = "IMG_1 & \(mark), 0:30 long", plain = gone.replacingOccurrences(of: "&", with: "&amp;")
        expect(result.project.pieces.allSatisfy { $0.recording == 1 } && result.project.marks.map(\.text) == ["Cut: a shot in which nobody speaks – \(gone)"] && result.document.contains("value=\"Cut: a shot in which nobody speaks – \(plain)\"/>"), "a mark for a clip without a word: \(result.project.marks)")
        expect(result.report.text.contains("A marker stands where they were.") && result.report.text.contains("\n  0:00  \(gone)\n") && !result.report.text.contains("CLIPS WITHOUT SOUND"), "the report names it too: \(result.report.text)")
        reset()
    }

    /// Stands still for good, as the system's sound reader does now and then. Four reads can come here at the same moment.
    static func standStill() async { await withCheckedContinuation { read in stuck.withLock { $0.append(read) } } }
    private static let stuck = OSAllocatedUnfairLock(initialState: [CheckedContinuation<Void, Never>]())

    /// Another command begins to read, and takes every place there is for so many seconds.
    static func otherCommand(for seconds: Double) async {
        let before = SoundReader.underWay
        Task.detached {
            await SoundReader.apart(tracks: SoundReader.places) { goesOn in
                let end = Date() + seconds
                while goesOn(), Date() < end { usleep(10_000) }
            }
        }
        while SoundReader.underWay == before { await sleep(0.002) }
    }

    /// What goes wrong, and being stopped.
    @MainActor static func troubles() async throws {
        reset()
        // A tool that gives no answer is asked twice, when the second time can go better. What it says is told, and that nothing
        // that was heard is lost.
        let kept = " What was heard is kept: choose Editing Assistant again to ask once more."
        for (words, kind, calls) in [("Out of tea.\\nMore on Monday.", EditJudge.Trouble.Kind.other("Out of tea. More on Monday."), 2), ("You've hit your limit · resets 7:49am (Europe/Berlin)", .plan(until: "7:49am"), 1)] {
            complain(words)
            put(nil, "cut.calls")
            let failed = await fault { _ = try await AIEdit(style: .tech).make(job(.tech)) }
            expect(failed == EditJudge.Trouble(mind: .claude, kind: kind).localizedDescription + kept, "a failure: \(failed)")
            expect(got("cut.calls").count == calls, "after “\(words)” it was asked \(got("cut.calls").count) times")
        }
        // The second time comes only when the first one did not take long. For want of a network Claude Code tries for three minutes by
        // itself, and another three would not help.
        for (kind, most) in [(.offline, 60), (.busy, 300), (.late, 300), (.unread, 300), (.other("Out of tea."), 300), (.plan(until: nil), 0), (.sign(app: nil), 0), (.gone, 0)] as [(EditJudge.Trouble.Kind, Double)] {
            let trouble = EditJudge.Trouble(mind: .claude, kind: kind)
            expect(AIEdit.asksAgain(after: trouble, most - 1) == (most > 0) && !AIEdit.asksAgain(after: trouble, most + 1), "a second time after “\(trouble.localizedDescription)”")
        }
        // A long think is worth a second one for longer.
        for (effort, most, words) in [(EditJudge.Effort.high, 300.0, "This takes a minute or two"), (.xhigh, 600, "At extra high effort this can take 3 minutes or more"), (.max, 1200, "At max effort this can take 10 minutes or more")] {
            let busy = EditJudge.Trouble(mind: .claude, kind: .busy)
            expect(AIEdit.asksAgain(after: busy, most - 1, effort: effort) && !AIEdit.asksAgain(after: busy, most + 1, effort: effort) && AIEdit.wait(effort) == words, "at \(effort): \(AIEdit.wait(effort))")
        }
        // When it is said that it takes longer than usual, and what counts as a new step on the screen. A model has a number in its name.
        for (effort, most) in [(EditJudge.Effort.low, 170.0), (.high, 170), (.xhigh, 290), (.max, 1130)] {
            let agent = EditJudge.Agent(mind: .claude, model: "claude-opus-5-6", effort: effort)
            expect(AIEdit.reading(agent, for: most - 1) == "Claude Opus 5.6 is reading what was said. \(AIEdit.wait(effort))…" && AIEdit.reading(agent, for: most + 1) == "Claude Opus 5.6 is taking longer than usual to read what was said…", "at \(effort): \(AIEdit.reading(agent, for: most - 1)) \(AIEdit.reading(agent, for: most + 1))")
        }
        let steps = ["listening to 12 clips, 3:20 of 44:10…", "Claude Opus 5.6 is reading what was said. This takes a minute or two…", "Claude Opus 5.6 is taking longer than usual to read what was said…", "Claude Opus 5.6 is checking 12 captions…", "measuring the voices…"].map { AIEdit.step("Edit Vlog: " + $0) }
        expect(Set(steps).count == steps.count && AIEdit.step("Edit Vlog: listening to 12 clips, 9:41 of 44:10…") == steps[0], "each is a step of its own: \(steps)")
        expect(AIEdit.asksAgain(after: CaptionError("Something else."), 299) && !AIEdit.asksAgain(after: CaptionError("Something else."), 301), "a second time after something else")
        expect(AIEdit.brief(String(repeating: "word ", count: 60)).count <= 91 && AIEdit.brief("No network\n") == "No network.", "an error is a line at most")

        // Stopped while the tool thinks: the edit ends at once, and the tool with it.
        reset()
        put("", "hang")
        let edit = Task { try await AIEdit(style: .tech).make(job(.tech)) }
        await comes("the tool was started") { !got("pid").isEmpty }
        let pid = pid_t(got("pid").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, began = Date()
        edit.cancel()
        let stopped = await fault { _ = try await edit.value }
        expect(stopped == "stopped" && Date().timeIntervalSince(began) < 3, "stopping it: \(stopped), \(Date().timeIntervalSince(began)) s")
        await comes("the tool runs on", within: 3) { kill(pid, 0) != 0 }
        expect(leftovers().isEmpty, "left behind: \(leftovers())")

        // The system's reader stands still for good after three pieces. The cut is not lost over it, and the helper hears of it.
        reset()
        var still = AIEdit(style: .tech), isTold = false
        let begun = OSAllocatedUnfairLock(initialState: 0)
        still.standstill = 0.5
        still.stands = { isTold = true }
        still.measure = { url, start, duration, tracks in
            if begun.withLock({ $0 += 1; return $0 }) > 3 { await standStill() }
            return await LevelMeter.read(url, from: start, duration: duration, tracks: tracks)
        }
        let cut = try await still.make(job(.tech) { $0.balance = true })
        await comes("nobody hears of it", within: 2) { isTold }
        expect(cut.project.sounds.count == 3 && cut.project.pieces.count == 7 && cut.report.notes.contains("The sound of 4 pieces could not be measured, so the volume there is as it was. Balance Project Audio can try again."), "a reader that stands still: \(cut.project.sounds.count) of \(cut.project.pieces.count), \(cut.report.notes)")

        // Its reads wait behind those of another command, for longer than a piece may take. That is no standstill.
        reset()
        var second = AIEdit(style: .tech), isWrong = false
        let turn = OSAllocatedUnfairLock(initialState: 0)
        second.standstill = 0.3
        second.stands = { isWrong = true }
        second.measure = { url, start, duration, tracks in
            if turn.withLock({ $0 += 1; return $0 }) == 1 { await otherCommand(for: 1.2) }
            return await LevelMeter.read(url, from: start, duration: duration, tracks: tracks)
        }
        let patient = try await second.make(job(.tech) { $0.balance = true })
        expect(patient.project.sounds.count == 7 && !isWrong, "behind another command's reads: \(patient.project.sounds.count) of 7 pieces measured, and the helper \(isWrong ? "hears" : "does not hear") of a standstill")

        // A drive that has gone, with a clip on it that was not heard yet.
        reset()
        var away = job(.tech)
        away.shoot.recordings[1].asset.identifier = "media-3"
        away.files[1] = room.appendingPathComponent("Away/lamp-2.wav")
        let gone = await fault { _ = try await AIEdit(style: .tech).make(away) }
        expect(gone.hasPrefix("“IMG_2 & \(mark)” is not there any more. Connect the drive with the footage and choose Editing Assistant again"), "a drive that has gone: \(gone)")

        // Nothing said, and nothing kept.
        var silent = job(.tech)
        for (index, id) in ["silent-1", "silent-2"].enumerated() {
            remember(hearing([]), id, files()[index])
            silent.shoot.recordings[index].asset.identifier = id
        }
        let nothing = await fault { _ = try await AIEdit(style: .tech).make(silent) }
        expect(nothing.hasPrefix("No speech was found"), "footage without a word: \(nothing)")
        expect(AIEdit.listed(["IMG_1"]) == "the file of IMG_1" && AIEdit.listed(["IMG_1", "IMG_2", "IMG_1"]) == "the files of IMG_1 and IMG_2" && AIEdit.listed((1...7).map { "IMG_\($0)" }) == "the files of IMG_1, IMG_2, IMG_3 and 4 more clips", "clips by name: \(AIEdit.listed((1...7).map { "IMG_\($0)" }))")
    }

    /// The longest part: hearing files nobody has heard yet. What hears them is made up here.
    @MainActor static func listening() async throws {
        reset()
        /// An edit of the two recordings under names nothing is known of yet. `hear` gets the number of the file.
        func fresh(_ name: String, _ change: (inout AIEdit) -> Void = { _ in }, _ hear: @escaping @Sendable (Int) async throws -> EditHearing) -> (edit: AIEdit, job: AIEdit.Job) {
            said = []
            var edit = AIEdit(style: .tech), job = job(.tech)
            for index in job.files.indices { job.shoot.recordings[index].asset.identifier = "\(name)-\(index + 1)" }
            edit.status = { said.append($0) }
            edit.ears.open = { _, _ in }
            edit.ears.hear = { [files = job.files] file, _, _, _, _ in try await hear(files.firstIndex(of: file) ?? -1) }
            change(&edit)
            return (edit, job)
        }
        let whole = try await AIEdit(style: .tech).make(job(.tech)).project.pieces

        // At the most effort the answer takes eight minutes longer, and the time to go says so from the beginning.
        var thorough = fresh("thorough") { index in await sleep(0.3); return hearing(footage[index]) }
        thorough.job.options.effort = .max
        _ = try await thorough.edit.make(thorough.job)
        expect(said.first == "Edit Tech: listening to clip 1 of 2, about 10 minutes to go…", "at max effort: \(said)")

        // Every file is heard once, and what was heard is there for the next time.
        let heard = OSAllocatedUnfairLock(initialState: [Int]()), last = EditListener.cache.appendingPathComponent("last-month.json")
        for times in 1...2 {
            // It takes a moment, or there would be nothing to say about it.
            let (edit, job) = fresh("new") { index in await sleep(0.3); heard.withLock { $0.append(index) }; return hearing(footage[index]) }
            // What was heard long ago goes, also when there is nothing new to hear.
            try Data("{}".utf8).write(to: last)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-31 * 86400)], ofItemAtPath: last.path)
            expect((AIEdit.estimate(job.shoot, files: job.files) > 150) == (times == 1), "try \(times): it is to take \(AIEdit.estimate(job.shoot, files: job.files)) s")
            let result = try await edit.make(job)
            expect(!FileManager.default.fileExists(atPath: last.path), "try \(times): what was heard last month is still there")
            expect(result.project.pieces == whole && heard.withLock { $0 } == [0, 1], "try \(times): heard \(heard.withLock { $0 }), \(lines(result))")
            expect(said == (times == 1 ? [1, 2].map { "Edit Tech: listening to clip \($0) of 2, about 2 minutes to go…" } : []) + ["Edit Tech: Claude is reading what was said. This takes a minute or two…"], "what it said: \(said)")
        }

        // A file that was put in the place of another, such as a better export, can have the same identifier. It is heard again, and only it.
        // In a library there is often only a link to the footage: what counts is the file it leads to.
        let lamp = files()[0], home = room.appendingPathComponent("Footage"), real = home.appendingPathComponent("lamp-1.wav")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: lamp, to: real)
        try FileManager.default.createSymbolicLink(at: lamp, withDestinationURL: real)
        let sound = try Data(contentsOf: real), date = try FileManager.default.attributesOfItem(atPath: real.path)[.modificationDate] as? Date ?? Date()
        for (what, data, date, wanted) in [("a link to the same file", sound, date, []), ("another size", sound + Data(count: 2), date, [0]), ("another day", sound, date.addingTimeInterval(86400), [0]), ("the first one again", sound, date, [])] {
            try data.write(to: real)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: real.path)
            heard.withLock { $0 = [] }
            let (edit, job) = fresh("new") { index in heard.withLock { $0.append(index) }; return hearing(footage[index]) }
            _ = try await edit.make(job)
            expect(heard.withLock { $0 } == wanted, "\(what): heard \(heard.withLock { $0 })")
        }
        expect(AIEdit.key("A/B: \(String(repeating: "x", count: 200))", lamp).map { $0.hasPrefix("A_B__xx") && $0.count < 120 } ?? false, "a name for any identifier: \(AIEdit.key("A/B: x", lamp) ?? "none")")
        try FileManager.default.removeItem(at: lamp)
        expect(AIEdit.key("new-1", lamp) == nil, "a name for a file that is not there")
        try FileManager.default.moveItem(at: real, to: lamp)

        // What was heard of a part of a file will not do when more of it is in the project. Neither will what Apple heard alone, once
        // there is a Whisper.
        let whisper = room.appendingPathComponent("whisper"), known = fresh("known") { _ in hearing([]) }.job
        try FileManager.default.createDirectory(at: whisper, withIntermediateDirectories: true)
        for name in ["whisper-cli", "whisper-server", "ggml.bin"] { FileManager.default.createFile(atPath: whisper.appendingPathComponent(name).path, contents: nil, attributes: [.posixPermissions: 0o755]) }
        for (by, end, hasWhisper, isEnough) in [("whisper", 30.0, true, true), ("whisper", 20, true, false), ("apple", 30, true, false), ("apple", 30, false, true), ("apple", 20, false, false)] {
            UserDefaults.standard.register(defaults: ["whisperTool": whisper.appendingPathComponent("whisper-cli").path, "whisperModel": whisper.appendingPathComponent(hasWhisper ? "ggml.bin" : "none").path])
            for index in known.files.indices { remember(EditHearing(levels: hearing(footage[index]).sound.levels, words: [], by: by, parts: [EditStretch(start: 0, end: end)]), "known-\(index + 1)", known.files[index]) }
            expect((AIEdit.estimate(known.shoot, files: known.files) == 150) == isEnough, "heard by \(by) up to \(end) s, \(hasWhisper ? "with" : "without") a Whisper: it is to take \(AIEdit.estimate(known.shoot, files: known.files)) s")
        }

        // Whisper takes breaks while somebody is at the Mac, so that Final Cut plays smoothly, and none when nobody is.
        for (idle, rest) in [(1.0, 5.0), (60.0, 0.0)] {
            let rests = OSAllocatedUnfairLock(initialState: [Double]())
            let (edit, job) = fresh("breaks-\(Int(idle))", { edit in
                edit.idle = { idle }
                edit.ears.hear = { _, _, _, _, pause in rests.withLock { $0.append(pause(10)) }; return hearing(footage[0]) }
            }) { _ in hearing([]) }
            _ = try await edit.make(job)
            expect(rests.withLock { $0 } == [rest, rest], "breaks after ten seconds of work, \(idle) s after a key was pressed: \(rests.withLock { $0 })")
        }

        // A file that cannot be read stays whole, and one the recognizer is never done with does too. The report says so.
        for (name, isStuck) in [("damaged", false), ("endless", true)] {
            var isTold = false
            put("{\"structured_output\": {\"keep\": \"1-9\", \"once\": [], \"hold\": [], \"cold_open\": \"\", \"unsure\": \"\", \"careful\": []}}", "cut.json")
            let (edit, job) = fresh(name, { $0.standstill = 0.2; $0.stands = { isTold = true } }) { index in
                if index == 0, isStuck { await standStill() }
                if index == 0 { throw CaptionError("It is damaged.") }
                return hearing(footage[index])
            }
            let result = try await edit.make(job)
            expect(result.project.pieces.first == EditPiece(recording: 0, first: 0, end: 900, phrases: []) && result.report.notes.contains("“IMG_1 & \(mark)” could not be listened to and is in the video whole."), "\(name): \(result.project.pieces) \(result.report.notes)")
            // It has sound all the same.
            expect(!result.report.text.contains("CLIPS WITHOUT SOUND") && result.project.marks.isEmpty, "\(name): \(result.report.text)")
            await sleep(0.1)
            expect(isTold == isStuck, "\(name): the helper \(isTold ? "hears" : "does not hear") of it")
        }
        reset()
        // One with nothing at all on its sound track was heard, and nobody speaks in it. It goes as any other shot of that kind does, and is
        // not listened to again.
        let empties = OSAllocatedUnfairLock(initialState: 0)
        for times in 1...2 {
            put("{\"structured_output\": {\"keep\": \"1-9\", \"once\": [], \"hold\": [], \"cold_open\": \"\", \"unsure\": \"\", \"careful\": []}}", "cut.json")
            let (edit, job) = fresh("empty") { index in
                guard index == 0 else { return hearing(footage[index]) }
                empties.withLock { $0 += 1 }
                return EditHearing(levels: [Float](repeating: -100, count: Int(seconds * 100)), words: [], by: "nobody", parts: [EditStretch(start: 0, end: seconds)])
            }
            let result = try await edit.make(job), text = result.report.text
            expect(result.project.pieces.allSatisfy { $0.recording == 1 } && result.project.marks.map(\.text) == ["Cut: a shot in which nobody speaks – IMG_1 & \(mark), 0:30 long"], "an empty sound track, try \(times): \(result.project.pieces) \(result.project.marks)")
            expect(text.contains("SHOTS IN WHICH NOBODY SPEAKS") && !text.contains("CLIPS WITHOUT SOUND") && !text.contains("in the video whole") && empties.withLock { $0 } == 1, "an empty sound track, try \(times): \(text)")
        }
        reset()
        // Whoever takes a clip out that could not be listened to reads that, and not that it is in the video whole.
        let (taken, takenJob) = fresh("taken") { index in
            if index == 0 { throw CaptionError("It is damaged.") }
            return hearing(footage[index])
        }
        put("{\"structured_output\": {\"keep\": \"1-9\", \"once\": [], \"hold\": [], \"cold_open\": \"\", \"unsure\": \"\", \"careful\": []}}", "cut.json")
        let thought = try await taken.think(takenJob)
        var looked = EditReview(thought.shoot, phrases: thought.phrases, decided: thought.decision, style: .tech)
        looked.set(looked.rows.indices.filter { looked.rows[$0].kind == .mute }, isOn: false)
        let without = try await taken.build(takenJob, thought, looked: looked)
        expect(without.project.pieces.allSatisfy { $0.recording == 1 } && without.report.notes.contains("“IMG_1 & \(mark)” could not be listened to, and you took it out.") && !without.report.text.contains("in the video whole"), "one that was taken out: \(without.report.notes)")
        expect(without.project.marks.isEmpty && !without.report.text.contains("SHOTS IN WHICH") && without.report.text.contains("  0:00  Out: IMG_1 & \(mark), 0:30 long\n"), "and it is no shot that went by itself: \(without.project.marks) \(without.report.text)")
        reset()
        // Once is an accident. After the second one nothing would be heard any more.
        let (still, stillJob) = fresh("still", { $0.standstill = 0.2 }) { _ in await standStill(); throw CancellationError() }
        let stands = await fault { _ = try await still.make(stillJob) }
        expect(stands == "Listening came to a standstill at “IMG_2 & \(mark)”. Choose Editing Assistant again: what was heard so far is kept.", "nothing is heard any more: \(stands)")
        // Another command reads for longer than a file may take, and this one's sound waits for that.
        var isWrong = false
        let (behind, behindJob) = fresh("behind", { $0.standstill = 0.1; $0.stands = { isWrong = true } }) { index in
            if index == 0 { await otherCommand(for: 1.5); _ = await SoundReader.apart { _ in true } }
            return hearing(footage[index])
        }
        let late = await fault { _ = try await behind.make(behindJob) }
        expect(late == "" && !isWrong, "behind another command's reads: \(late)")
        reset()
        // The system's reader says so by itself when it hands out nothing more. Then nobody waits for a second file.
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let (mute, muteJob) = fresh("mute") { _ in asked.withLock { $0 += 1 }; SoundReader.isStuck = true; throw SoundReader.Standstill() }
        let silence = await fault { _ = try await mute.make(muteJob) }
        SoundReader.isStuck = false
        expect(silence == "Listening came to a standstill at “IMG_1 & \(mark)”. Choose Editing Assistant again: what was heard so far is kept." && asked.withLock { $0 } == 1, "nothing can be read any more: \(silence), \(asked.withLock { $0 }) files asked for")
        let (deaf, deafJob) = fresh("deaf") { _ in throw CaptionError("It is damaged.") }
        let nothing = await fault { _ = try await deaf.make(deafJob) }
        expect(nothing == "Could not listen to any of the clips. It is damaged.", "no file can be read: \(nothing)")

        // Should hearing a file need the main thread, it does not get it while a window of the helper is open. Somebody who goes to lunch
        // over the window of a balance finds the footage heard afterwards.
        let (open, openJob) = fresh("open", { $0.standstill = 0.2 }) { index in await MainActor.run {}; return hearing(footage[index]) }
        let lunch = Task.detached { try await open.make(openJob).project.pieces }, noon = Date()
        await window { Date().timeIntervalSince(noon) < 3 }
        var pieces = [EditPiece]()
        let interrupted = await fault { pieces = try await lunch.value }
        expect(pieces == whole, "a window is open longer than a file may take: \(interrupted) \(pieces)")
        reset()

        // The drive is unplugged in the middle. Nothing more is tried, and the first clip is not heard again.
        let place = files()[1], away = room.appendingPathComponent("away.wav")
        let (unplugged, unpluggedJob) = fresh("gone") { index in
            if index == 1 { try FileManager.default.moveItem(at: place, to: away); throw CaptionError("Could not open it.") }
            return hearing(footage[index])
        }
        let gone = await fault { _ = try await unplugged.make(unpluggedJob) }
        try FileManager.default.moveItem(at: away, to: place)
        expect(gone == "“IMG_2 & \(mark)” is not there any more. Connect the drive with the footage and choose Editing Assistant again: what was heard so far is kept." && AIEdit.key("gone-1", files()[0]).flatMap { EditListener.remembered($0) } != nil && got("cut.calls").isEmpty, "unplugged: \(gone)")

        // Apple's recognizer cannot be stopped halfway. The edit can.
        let (long, longJob) = fresh("long") { _ in await standStill(); throw CancellationError() }
        let run = Task { try await long.make(longJob) }
        await comes("it listens: \(said)") { !said.isEmpty }
        let began = Date()
        run.cancel()
        let stopped = await fault { _ = try await run.value }
        expect(stopped == "stopped" && Date().timeIntervalSince(began) < 1, "stopped while it listens: \(stopped) after \(Date().timeIntervalSince(began)) s")
        reset()
    }

    /// The long part leaves the main thread to the captions and balances made meanwhile, and does not wait for it either: with one of
    /// the helper's windows open, that thread has no time for anybody.
    @MainActor static func manners() async throws {
        reset()
        var shoot = EditShoot(frame: RationalTime(1, 30), width: 1920, height: 1080), files = [URL]()
        for index in 0..<12 {
            let lines = (0..<100).map { Line("Line \(index * 100 + $0) is about the lamp, the cable and number \($0 % 9).", Double($0) * 4 + 1, Double($0) * 4 + 3.4, $0 % 5 == 0 ? -44 : -20) }
            var asset = EditAsset(identifier: "long-\(index)", name: "IMG_\(index)", start: RationalTime(0, 1), length: RationalTime(410, 1))
            asset.frame = RationalTime(1, 30)
            remember(hearing(lines, seconds: 410), asset.identifier, Self.shoot().files[0])
            shoot.recordings.append(.init(name: asset.name, asset: asset, media: MediaReference(), parts: [EditStretch(start: 0, end: 410)]))
            files.append(Self.shoot().files[0])
        }
        put("{\"structured_output\": {\"keep\": \"1-700,720-1200\", \"once\": [], \"hold\": [], \"cold_open\": \"\", \"unsure\": \"\", \"careful\": []}}", "cut.json")
        var options = EditOptions()
        (options.mind, options.balance, options.captions, options.leaveCuts) = (.claude, false, true, true)
        let job = AIEdit.Job(project: "Lamps", shoot: shoot, files: files, home: EditHome(library: library, event: "Day 1:2"), name: "Lamps – Edit Vlog", options: options, form: form)

        // The main thread is asked for every hundredth of a second, and how long that takes is written down.
        var last = Date(), longest = 0.0, beats = 0
        let beat = Timer(timeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { longest = max(longest, Date().timeIntervalSince(last)); last = Date(); beats += 1 } }
        RunLoop.main.add(beat, forMode: .common)
        var began = Date()
        let result = try await AIEdit(style: .vlog).make(job)
        let whole = Date().timeIntervalSince(began)
        beat.invalidate()
        expect(result.project.pieces.count > 20 && result.project.captions.count > 200, "a long edit: \(result.project.pieces.count) pieces, \(result.project.captions.count) captions")
        expect(beats > 10 && longest < max(0.3, whole / 4), String(format: "the main thread was held for %.2f of %.2f s, %d beats", longest, whole, beats))

        // The same with a window open.
        let done = OSAllocatedUnfairLock(initialState: false)
        began = Date()
        let edit = Task.detached { _ = try await AIEdit(style: .vlog).make(job); done.withLock { $0 = true } }
        await window { !done.withLock { $0 } && Date().timeIntervalSince(began) < 30 }
        expect(done.withLock { $0 }, "the edit stands still while a window is open")
        try await edit.value
        reset()
    }

    // MARK: The library on disk

    @MainActor static func libraries() async throws {
        // Two open libraries have a project of the same name. The clips say which it is, and else the one saved last.
        let other = room.appendingPathComponent("Other.fcpbundle", isDirectory: true), first = room.appendingPathComponent("First.fcpbundle", isDirectory: true)
        for (folder, id) in [(first, "library-8"), (other, "library-9")] { try make(library: folder, called: id) }
        for folder in ["Spring", "Spring/Walk", "Autumn", "Autumn/Walk"].map({ first.appendingPathComponent($0) }) + ["May", "May/Walk"].map({ other.appendingPathComponent($0) }) { try store(folder) }
        func saved(_ folder: URL, _ ago: Double, _ name: String = "CurrentVersion.fcpevent") throws {
            let file = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: file.path) { try Data("log".utf8).write(to: file) }
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: file.path)
        }
        try saved(first.appendingPathComponent("Spring/Walk"), 500)
        try saved(first.appendingPathComponent("Autumn/Walk"), 900)
        try saved(other.appendingPathComponent("May/Walk"), 100)
        func home(_ project: String, _ footage: [String] = [], _ ids: Set<String> = []) -> String? {
            EditLibrary.home(of: project, footage: footage, ids: ids, in: [first, other]).map { "\($0.library.deletingPathExtension().lastPathComponent)/\($0.event)" }
        }
        expect(home("Walk", [], ["library-8"]) == "First/Spring", "the library the clips name: \(home("Walk", [], ["library-8"]) ?? "-")")
        expect(home("Walk") == "Other/May" && home("Walk", [], ["library-7"]) == "Other/May", "without a name the one saved last: \(home("Walk") ?? "-")")
        try saved(first.appendingPathComponent("Autumn/Walk"), 10, "CurrentVersion.fcpevent-wal")
        expect(home("Walk", [], ["library-8"]) == "First/Autumn", "what is written beside the database counts as saved: \(home("Walk", [], ["library-8"]) ?? "-")")
        // A project that is on disk under another name: the event with most of the footage, in the right library, and links count.
        for (event, name) in [(other.appendingPathComponent("May"), "a.mov"), (other.appendingPathComponent("May"), "b.mov"), (first.appendingPathComponent("Spring"), "a.mov")] {
            try FileManager.default.createDirectory(at: event.appendingPathComponent("Original Media"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: event.appendingPathComponent("Original Media/\(name)").path, withDestinationPath: "/nowhere/\(name)")
        }
        let both = ["Original Media/a.mov", "Original Media/b.mov"]
        expect(home("Renamed", both) == "Other/May" && home("Renamed", both, ["library-8"]) == "First/Spring", "by its footage: \(home("Renamed", both) ?? "-"), \(home("Renamed", both, ["library-8"]) ?? "-")")
        expect(home("New", [], ["library-9"]) == "Other/AI Edits" && EditLibrary.home(of: "Walk", footage: [], in: []) == nil, "an event of its own when nothing is known")
        // Final Cut compares the names of events letter by letter, and spells them as the drive does: "e" and its accent one after the
        // other. Put together, "Café" would get a second event "Café 2" beside it.
        let accent = first.appendingPathComponent("Caf\u{65}\u{301}"), spelled = Array("Caf\u{65}\u{301}".unicodeScalars)
        for folder in [accent, accent.appendingPathComponent("Lake")] { try store(folder) }
        let named = EditLibrary.home(of: "Lake", footage: [], ids: ["library-8"], in: [first, other])?.event ?? "-"
        expect(Array(named.unicodeScalars) == spelled, "the event keeps the spelling of its folder: \(named.unicodeScalars.map { String($0.value, radix: 16) })")
        // A colon is not taken for a slash, as the Finder has it: Final Cut would refuse the file.
        expect(EditLibrary.home(of: "Lamps", footage: [], in: [library]) == EditHome(library: library, event: "Day 1:2") && EditHome(library: library, event: "Day 1:2").folder.path == event.path, "an event with a colon in its name")

        for (project, taken, name) in [
            ("Lamps", [], "Lamps – Edit Tech"), ("Lamps", ["Lamps – Edit Tech"], "Lamps – Edit Tech 2"), ("Lamps", ["lamps – edit tech", "Lamps – Edit Tech 2"], "Lamps – Edit Tech 3"),
            ("Lamps – Edit Tech 2", ["Lamps – Edit Tech", "Lamps – Edit Tech 2"], "Lamps – Edit Tech 3"), ("Lamps – Edit Vlog – Edit Tech", [], "Lamps – Edit Tech"), ("My – Edit Tech tips", [], "My – Edit Tech tips – Edit Tech"),
            (" – Edit Tech", [], "– Edit Tech – Edit Tech"), ("  ", [], "Project – Edit Tech"), ("A/B: 50 %", ["A:B: 50 % – Edit Tech"], "A:B: 50 % – Edit Tech 2"), ("Caf\u{65}\u{301}", ["Caf\u{e9} – Edit Tech"], "Caf\u{e9} – Edit Tech 2"),
        ] as [(String, [String], String)] {
            expect(EditLibrary.freeName(project, .tech, taken: taken) == name, "“\(project)” becomes “\(EditLibrary.freeName(project, .tech, taken: taken))”, not “\(name)”")
        }
        let long = EditLibrary.freeName(String(repeating: "Lampe für Zürich ", count: 30), .vlog, taken: [])
        expect(long.utf8.count < 200 && long.hasSuffix("Zürich Lampe fü – Edit Vlog"), "a long name is shortened: \(long)")

        // Final Cut's description is looked for where it is, elsewhere in the app when it has moved, and not made up.
        let app = room.appendingPathComponent("Final Cut.app")
        expect(EditLibrary.description(in: app) == nil && EditLibrary.description(in: nil) == nil, "no description")
        for place in ["Zebra.framework/Versions/A/Resources", "Interchange.framework/Versions/A/Resources"] {
            let folder = app.resolvingSymlinksInPath().appendingPathComponent("Contents/Frameworks/\(place)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("FCPXMLv1_11.dtd"))
            expect(EditLibrary.description(in: app)?.resolvingSymlinksInPath().path == folder.appendingPathComponent("FCPXMLv1_11.dtd").path, "the description in \(place): \(EditLibrary.description(in: app)?.path ?? "-")")
        }
    }

    /// Project files with a mistake in them. Without Final Cut's description they have to be caught as well.
    @MainActor static func mistakes() async throws {
        reset()
        let good = try await run(.vlog) { $0.captions = true; $0.leaveCuts = true }.document
        func refused(_ old: String, _ new: String) async -> String {
            let bad = good.replacingOccurrences(of: old, with: new, options: .regularExpression, range: good.range(of: old, options: .regularExpression))
            return bad == good ? "nothing was changed" : await fault { try EditLibrary.check(bad, against: nil) }
        }
        for (what, old, new, said) in [
            ("not closed", "</spine>", "", "mismatch"), ("a clip without its file", "ref=\"a1\"", "ref=\"a7\"", "asset-clip points to a7"), ("a clip that points to a format", "ref=\"a1\"", "ref=\"r1\"", "asset-clip points to r1"),
            ("a format that is missing", "sequence format=\"r1\"", "sequence format=\"r9\"", "sequence points to r9"), ("two of a name", "asset id=\"a2\"", "asset id=\"a1\"", "a1 is there twice"),
            ("a time that is none", "duration=\"[0-9]+/[0-9]+s\" (enabled|tcFormat)", "duration=\"12/0s\" $1", "“12/0s”"), ("a clip of no length", "duration=\"[0-9]+/[0-9]+s\" (enabled|tcFormat)", "duration=\"0s\" $1", "without a length"),
            ("a hole in the storyline", "<asset-clip ref=\"a2\" offset=\"[^\"]*\"", "<asset-clip ref=\"a2\" offset=\"999s\"", "a clip at 999.000 s"), ("no clips", "(?s)<spine>.*</spine>", "<spine/>", "no clips in it"),
            ("an event with a slash", "event name=\"Day 1:2\"", "event name=\"Day 1/2\"", "“Day 1/2”"), ("a project with a slash", "project name=\"Lamps", "project name=\"Lamps 5/6", "does not allow"),
            ("a project with a return", "project name=\"Lamps", "project name=\"La&#10;mps", "does not allow"),
        ] {
            let fault = await refused(old, new)
            expect(fault.contains(said), "\(what): \(fault)")
        }
        let other = await fault { try EditLibrary.check("<html/>", against: nil) }, wild = await fault { try EditLibrary.check(good.replacingOccurrences(of: "Lamps", with: "La\u{1}mps"), against: nil) }
        expect(other.contains("not a project file") && !wild.isEmpty, "something else altogether: \(other) \(wild)")
        if let form {
            let odd = await fault { try EditLibrary.check(good.replacingOccurrences(of: "tcFormat=", with: "tcFormmat="), against: form) }
            expect(odd.contains("tcFormmat") && odd.count <= 100, "a word the description does not know: \(odd)")
        }
        let homeless = AIEdit.homeless(good), wrong = await fault { try EditLibrary.check(homeless, against: form) }
        expect(good.contains("library location") && !homeless.contains("library location") && homeless.contains("<option key=\"suppress warnings\"") && wrong.isEmpty, "a file without its library: \(wrong) \(homeless.prefix(400))")
    }

    /// Handing a file over, with everything Final Cut can do about it.
    @MainActor static func handing() async throws {
        let home = EditHome(library: library, event: "Day 1:2"), file = room.appendingPathComponent("any.fcpxml")
        try Data().write(to: file)
        func arrive(_ name: String, after seconds: Double) { Task { await sleep(seconds); try? store(home.folder.appendingPathComponent(name)) } }
        @Sendable func hand(_ name: String, within seconds: Double = 1.5, _ editor: EditLibrary.Editor) async -> EditLibrary.Handover { await EditLibrary.hand(file, name, to: home, through: editor, within: seconds) }
        let start = Date()
        async let closed = hand("H1", .init(isRunning: { false }, blocking: { nil }, take: { _ in expect(false, "a closed Final Cut was given a file") }))
        async let taken = hand("H:2", .init(isRunning: { true }, blocking: { nil }, take: { _ in arrive("H:2", after: 0.6) }))
        // Should no answer come at all, the wait still ends.
        async let stuck = hand("H3", .init(isRunning: { true }, blocking: { "its “Media Import” window" }, take: { _ in await sleep(60) }))
        // It said no, because it was busy, and took the project in all the same.
        async let late = hand("H4", within: 8, .init(isRunning: { true }, blocking: { nil }, take: { _ in arrive("H4", after: 1.2); throw CaptionError("timed out") }))
        async let refused = hand("H5", .init(isRunning: { true }, blocking: { nil }, take: { _ in throw CaptionError("no") }))
        async let quit = hand("H6", within: 5, .init(isRunning: { Date().timeIntervalSince(start) < 1 }, blocking: { nil }, take: { _ in }))
        let ends = await [closed, taken, stuck, late, refused, quit]
        expect(ends == [.closed, .arrived, .waiting("its “Media Import” window"), .arrived, .refused, .closed], "closed, taken in, a window open, a refusal that was none, refused, closed over it: \(ends)")
        // What the editor reads then. A window about the file itself is no reason to wait for it to be closed.
        let told = (ends + [.waiting("its “Import XML” window"), .waiting(nil)]).map { AIEdit.kept($0, "Movies").map { "\($0.why) \($0.what)" } ?? "it is there" }
        let open = "Open the project file in Movies to import it."
        expect(told == ["Final Cut is closed. \(open)", "it is there", "Final Cut has its “Media Import” window open. Close that, and the project comes in.", "it is there", "Final Cut did not take it. \(open)", "Final Cut is closed. \(open)",
                        "Final Cut did not take it. Its “Import XML” window says why. \(open)", "Final Cut has not taken it in yet. If it does not come, open the project file in Movies."], "what each end is told as: \(told)")

        // The files of an edit: a second one in the same minute gets names of its own, and where Movies is closed there is another place.
        reset()
        var result = try await run(.tech)
        result.project.name = "Lamps 5/6: new"
        let movies = room.appendingPathComponent("Movies/AI Edits"), date = Date(timeIntervalSince1970: 1_800_000_000)
        let one = try await AIEdit.keep(result, in: [movies], date: date), two = try await AIEdit.keep(result, in: [movies], date: date)
        expect(one.lastPathComponent.hasPrefix("Lamps 5-6- new 20") && two.lastPathComponent == one.lastPathComponent + " 2" && one.deletingLastPathComponent().path == movies.path, "two edits in a minute: \(one.lastPathComponent), \(two.lastPathComponent)")
        expect((try? String(contentsOf: two.appendingPathExtension("fcpxml"), encoding: .utf8)) == result.document && (try? String(contentsOf: two.appendingPathExtension("txt"), encoding: .utf8)) == result.report.text, "both files are there")
        let shut = room.appendingPathComponent("Shut")
        try FileManager.default.createDirectory(at: shut, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        let spare = try await AIEdit.keep(result, in: [shut.appendingPathComponent("AI Edits"), movies], date: date)
        expect(spare.lastPathComponent == one.lastPathComponent + " 3", "kept in the other place: \(spare.path)")
        let nowhere = await fault { _ = try await AIEdit.keep(result, in: [shut.appendingPathComponent("AI Edits")], date: date) }
        expect(nowhere.hasPrefix("The cut is done, but its files could not be saved."), "no place at all: \(nowhere)")

        // Copying a selection: what comes is taken, and what was there before never is.
        let board = NSPasteboard.withUniqueName(), type = NSPasteboard.PasteboardType(finalCutClipboardType)
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Data(repeating: 1, count: 2000), forType: type)
        let nothing = try await AIEdit.taken(from: board, within: 1) {}
        expect(nothing == nil, "an old copy was taken for the new one")
        let copied = try await AIEdit.taken(from: board) {
            board.clearContents()
            Task { @MainActor in await sleep(0.3); board.setData(Data(repeating: 2, count: 3000), forType: type) }
        }
        expect(copied == Data(repeating: 2, count: 3000), "a copy that takes a moment: \(copied?.count ?? 0) bytes")
    }

    /// Somebody has to sign in, or a tool to be brought up to date. That begins in the window, which goes away for it and comes back.
    @MainActor static func errands() async throws {
        let timeline = try open()
        defer { try? timeline.close() }
        /// What is chosen, one window after the other, and who could be asked in each.
        var answers = [EditOptions?](), minds = [[EditJudge.Mind]]()
        var lacks = [EditJudge.Errand?](), versions = [String?]()
        let helper = Helper { edit in
            edit.ask = { _, subject, can in
                subjects.append(subject)
                minds.append(can)
                lacks.append(EditJudge.standings[.claude]?.lacked)
                versions.append(EditJudge.standings[.claude]?.version)
                return answers.isEmpty ? nil : answers.removeFirst()
            }
        }
        let updating = "Edit Tech: updating Claude Code. This takes a minute or two, and then the window comes by itself…"
        let opus = EditJudge.Agent(mind: .claude, model: "claude-opus-5-6", effort: .max)
        func start(_ given: [EditOptions?], _ style: String = "tech", signedIn: Bool = false, version: String = "2.1.329", prepare: () -> Void = {}) {
            begin()
            put(version, "version")
            if !signedIn { put("{\"loggedIn\": false}", "signed.json") }
            (answers, minds, subjects, lacks) = (given, [], [], [])
            prepare()
            helper.edit(style)
        }
        func done() -> String { got("errands").replacingOccurrences(of: "\n", with: " ") }
        func chosen(_ agent: EditJudge.Agent, _ errand: EditJudge.Errand? = nil) -> EditOptions { EditOptions(mind: agent.mind, model: agent.model, effort: agent.effort, balance: false, review: false, note: "Keep the test", errand: errand) }
        let approved = { put("{\"loggedIn\": true}", "approved") }

        // Signed out, and too old for the model of the last time: one choice in the window does both, the sign-in first. The window comes back
        // with everything as it was, and the edit goes its way with that model.
        start([chosen(opus, .signIn), chosen(opus)]) { approved(); put("2.1.358", "newer") }
        await comes("both, and then the edit: \(Notice.said)") { has("is ready") }
        expect(done() == "in update " && minds == [[.codex, .own], [.claude, .codex, .own]] && subjects.count == 2, "both, one after the other: \(done()) \(minds)")
        expect(subjects.first?.before == nil && subjects.last?.before == chosen(opus, .signIn) && subjects.last?.remark == nil && subjects.last?.editor == getpid(), "the window knows how it was left: \(String(describing: subjects.last))")
        expect(Notice.said.prefix(5) == ["Edit Tech: reading “Lamps”…", "Edit Tech: approve the sign-in to Claude in your browser. The window comes back by itself…", updating,
                                         "Edit Tech: Claude Opus 5.6 is reading what was said. At max effort this can take 10 minutes or more…", "Edit Tech: handing “Lamps – Edit Tech” to Final Cut…"], "what was on the screen: \(Notice.said)")
        let told = got("cut.told").components(separatedBy: "\n")
        expect(told.contains("claude-opus-5-6") && told.firstIndex(of: "--effort").map { told[$0 + 1] } == "max" && report().contains("Claude Opus 5.6 at max effort"), "it was that model, and the report says so: \(report().prefix(400))")

        // The safeguards of that model flag something that was said, and Claude Code has another one decide. It only says so among its
        // figures. The cut is there, and everything that names who made it names that one.
        func by(_ writers: String) { put(got("cut.json").replacingOccurrences(of: "{\"structured_output\"", with: "{\"modelUsage\": {\(writers)}, \"structured_output\""), "cut.json") }
        start([chosen(opus)], signedIn: true, version: "2.1.358") { by("\"claude-opus-5-6\": {\"outputTokens\": 0}, \"claude-opus-4-8\": {\"outputTokens\": 812}") }
        await comes("another model decides: \(Notice.said)") { has("is ready") }
        expect(last() == "“Lamps – Edit Tech” is ready: x from 1:00. It is in the event “Day 1:2”. Claude Code switched from Claude Opus 5.6 to Claude Opus 4.8 for this one.", "another model has decided: \(last())")
        expect(report().contains("Claude Opus 4.8 at max effort") && report().contains("Claude Code switched from Claude Opus 5.6 to Claude Opus 4.8 for this one."), "and the report says so: \(report().prefix(900))")
        // Nobody has chosen a model. The report names the one it was, and there is nothing to be said about it.
        start([chosen(.init(mind: .claude))], signedIn: true, version: "2.1.358") { by("\"claude-sonnet-5-6\": {\"outputTokens\": 812}") }
        await comes("its own model: \(Notice.said)") { has("is ready") }
        expect(last() == "“Lamps – Edit Tech” is ready: x from 1:00. It is in the event “Day 1:2”." && report().contains("Claude Sonnet 5.6") && !report().contains("switched"), "its own model: \(last()) \(report().prefix(900))")

        // Nobody approves it. The window says so, and somebody else is chosen.
        start([chosen(.init(mind: .claude), .signIn), chosen(.init(mind: .codex))])
        await comes("nobody signs in: \(Notice.said)") { has("is ready") }
        expect(done() == "in " && minds == [[.codex, .own], [.codex, .own]] && subjects.last?.remark == "Claude Code is still not signed in. It says: “Login failed: nobody lit the lamp.”" && !got("codex.asked").isEmpty, "not signed in: \(done()) \(String(describing: subjects.last?.remark))")

        // The update does nothing, as where another program looks after it. Its last words may say who. The sign-in is asked for all the same:
        // Claude Code can still be asked, with the model it takes by itself.
        start([chosen(opus, .signIn), nil]) { approved() }
        await comes("no update: \(Notice.said)") { has("Cancelled. Nothing was changed.") }
        expect(done() == "in update " && minds.last == [.claude, .codex, .own] && subjects.last?.remark == "Claude Code is still too old for Claude Opus 5.6. It says: “Ask whoever brought the lamp.”", "no update: \(done()) \(String(describing: subjects.last?.remark))")
        // Too old altogether, and then not signed in: it can only sign in when it is new enough.
        start([chosen(.init(mind: .claude), .update), nil], version: "2.0.30") { approved(); put("2.1.358", "newer") }
        await comes("too old altogether: \(Notice.said)") { has("Cancelled.") }
        expect(done() == "update in " && minds.last == [.claude, .codex, .own] && subjects.last?.remark == nil, "too old altogether: \(done()) \(minds) \(String(describing: subjects.last?.remark))")
        // What there is to get is still too old for the model. The reason is what the update has said, and not the sign-in after it.
        start([chosen(opus, .update), nil], version: "2.0.30") { approved(); put("2.1.329", "newer") }
        await comes("still too old for the model: \(Notice.said)") { has("Cancelled.") }
        expect(done() == "update in " && minds.last == [.claude, .codex, .own] && subjects.last?.remark == "Claude Code is still too old for Claude Opus 5.6. It says: “Ask whoever brought the lamp.”", "still too old for the model: \(done()) \(String(describing: subjects.last?.remark))")
        // The other way round: signed in, and only the update is wanted.
        start([chosen(opus, .update), nil], signedIn: true) { put("2.1.358", "newer") }
        await comes("only an update: \(Notice.said)") { has("Cancelled.") }
        expect(done() == "update " && subjects.last?.remark == nil, "only an update: \(done())")

        // It leaves a tool behind that does not run. The window says so, and does not only stop naming it.
        start([chosen(opus, .update), nil], signedIn: true) { put("", "breaks") }
        await comes("a broken update: \(Notice.said)") { has("Cancelled.") }
        expect(minds.last == [.codex, .own] && subjects.last?.remark == "Claude Code could not be started. Install it again.", "a broken update: \(minds) \(String(describing: subjects.last?.remark))")
        try writeTools()

        // It takes itself to be signed in, and finds out at the question that it is not. The next window knows, and goes on knowing it for as
        // long as nobody has signed in.
        start([chosen(.init(mind: .claude))], signedIn: true) { complain("Failed to authenticate: OAuth session expired and could not be refreshed") }
        await comes("a sign-in that has run out: \(Notice.said)") { has("Claude Code is not signed in. What was heard is kept: choose Editing Assistant again to ask once more.") }
        (answers, minds, subjects) = ([chosen(.init(mind: .claude), .signIn), chosen(.init(mind: .claude), .signIn), nil], [], [])
        put(nil, "errands")
        helper.edit()
        await comes("two tries: \(Notice.said)") { subjects.count == 2 }
        put("{\"loggedIn\": true}", "approved")
        await comes("two tries: \(Notice.said)") { has("Cancelled.") }
        expect(done() == "in in " && lacks == [nil, .signIn, .signIn, nil] && minds == Array(repeating: [.claude, .codex, .own], count: 3), "nobody has signed in, and then somebody has: \(done()) \(lacks) \(minds)")
        expect(subjects.count == 3 && subjects[1].remark == "Claude Code is still not signed in. It says: “Login failed: nobody lit the lamp.”" && subjects[2].remark == nil, "and the window says so: \(subjects.map(\.remark))")

        // An Edit Vlog with nobody to ask: the window is the way to somebody. The rules on this Mac are never among them.
        start([chosen(.init(mind: .claude), .signIn), chosen(.init(mind: .claude))], "vlog") { approved(); put("Not logged in", "signed.txt") }
        await comes("a day out: \(Notice.said)") { has("“Lamps – Edit Vlog” is ready") }
        expect(minds == [[], [.claude]], "a day out: \(minds)")
        // Without a window there is no such way, and the rules on this Mac do not step in.
        let quiet = Helper { edit in edit.ask = { style, _, minds in .remembered(style, minds: minds, in: UserDefaults()) } }
        for (version, words) in [("2.1.358", "Claude Code is not signed in."), ("2.0.30", "Claude Code is too old for this.")] {
            begin()
            put(version, "version"); put("{\"loggedIn\": false}", "signed.json"); put("Not logged in", "signed.txt")
            quiet.edit("vlog")
            await comes("a day out without a window: \(Notice.said)") { has("Edit Vlog goes by what was said, and needs Claude Code or Codex to judge that. " + words) }
            expect(projects().isEmpty && !has("is ready"), "nothing is made of it: \(projects())")
        }
        // With a model that has a number in its name, reading the captions over is still a step of its own on the screen.
        try installTitle()
        start([chosen(.init(mind: .claude, model: opus.model)).with { $0.captions = true }], "vlog", signedIn: true, version: "2.1.358")
        await comes("captions: \(Notice.said)") { has("is ready") }
        expect(has("Edit Vlog: Claude Opus 5.6 is checking 1 caption…"), "every step: \(Notice.said)")
        expect(got("fixes.told").components(separatedBy: "\n").contains("claude-opus-5-6"), "the captions were read over by another model: \(got("fixes.told").prefix(300))")

        // Somebody goes on typing while it is updated. The window takes the keyboard, so it waits for a pause.
        start([chosen(opus, .update), nil], signedIn: true) { put("2.1.358", "newer"); idle = 0.1 }
        await comes("the update is done: \(Notice.said)") { got("version") == "2.1.358" }
        await comes("it says why there is no window: \(Notice.said)") { Notice.said.last == "Edit Tech: Claude Code is ready. The window comes back when you pause for a moment…" }
        await sleep(1)
        expect(subjects.count == 1, "a window in the middle of a word: \(Notice.said)")
        idle = 3
        await comes("the window after the pause: \(Notice.said)", within: 5) { subjects.count == 2 }
        await comes("the window after the pause: \(Notice.said)") { has("Cancelled.") }

        // A hand on the mouse alone holds nothing back: whoever has just approved it in the browser is on the way to the window.
        start([chosen(opus, .update), nil], signedIn: true) { put("2.1.358", "newer"); (idle, still) = (0.1, 3) }
        await comes("the update is done: \(Notice.said)") { got("version") == "2.1.358" }
        await comes("the window beside a hand on the mouse: \(Notice.said)", within: 5) { subjects.count == 2 }
        still = nil
        await comes("the window beside a hand on the mouse: \(Notice.said)") { has("Cancelled.") }
        expect(!has("when you pause"), "nothing has to be explained: \(Notice.said)")

        // Nobody comes to the browser. Other commands say why they wait, and the edit can be stopped, which ends the sign-in too.
        start([chosen(.init(mind: .claude), .signIn), nil]) { put("", "hang") }
        await comes("it waits: \(Notice.said)") { !got("pid").isEmpty }
        expect(!Notice.passing && Notice.said.last?.contains("approve the sign-in") == true, "what to do stays on the screen: \(Notice.said)")
        helper.caption()
        expect(Notice.said.last == "Edit Tech is waiting for a sign-in or an update. Choose Editing Assistant twice to stop it." && Notice.passing, "another command: \(Notice.said)")
        await comes("what to do comes back after it: \(Notice.said)", within: 6) { Notice.said.last == "Edit Tech: approve the sign-in to Claude in your browser. The window comes back by itself…" }
        expect(!Notice.passing, "and stays")
        let approve = "Edit Tech: approve the sign-in to Claude in your browser. The window comes back by itself…"
        helper.edit("vlog")
        expect(Notice.said.last == approve + " Choose Editing Assistant when that is done." && Notice.passing, "the other edit meanwhile: \(Notice.said)")
        await comes("what to do comes back after that: \(Notice.said)", within: 12) { Notice.said.last == approve && !Notice.passing }
        helper.edit()
        expect(Notice.said.last == approve + " Choose Editing Assistant once more to stop it." && Notice.passing, "asked how far it is: \(Notice.said)")
        await comes("what to do comes back after the question too: \(Notice.said)", within: 12) { Notice.said.last == approve && !Notice.passing }
        // On a slow Mac the time to choose it once more may be over by now. Then the first one asks again.
        helper.edit()
        helper.edit()
        await comes("stopped: \(Notice.said)", within: 5) { Notice.said.last == "Edit Tech stopped. Nothing was changed." }
        expect(subjects.count == 1 && kill(pid_t(got("pid").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, 0) != 0, "nothing goes on, and no window comes: \(subjects.count)")
        helper.caption()
        await comes("and everything else can go on: \(Notice.said)") { Notice.said.last == "Added" }
        // Stopped in the middle of an update: the edit is over at once, and the update goes on. Cut off it could leave no tool at all.
        start([chosen(opus, .update), nil], signedIn: true) { put("3", "takes"); put("2.1.358", "newer") }
        await comes("it updates: \(Notice.said)") { !done().isEmpty }
        helper.edit(); helper.edit()
        await comes("stopped: \(Notice.said)", within: 2) { Notice.said.last == "Edit Tech stopped. The update of Claude Code goes on by itself." }
        expect(EditJudge.updating == .claude && got("version") == "2.1.329", "it was cut off: \(got("version"))")
        // The next edit waits for that one. Until it is done there may be no tool there.
        (answers, minds, subjects, Notice.said, versions) = ([nil], [], [], [], [])
        helper.edit()
        await comes("it waits for the update: \(Notice.said)") { Notice.said.last == updating }
        helper.caption()
        expect(subjects.isEmpty && Notice.said.last == "Edit Tech is waiting for a sign-in or an update. Choose Editing Assistant twice to stop it.", "no window yet: \(Notice.said)")
        await comes("and then the window: \(Notice.said)") { has("Cancelled.") }
        expect(done() == "update " && got("version") == "2.1.358" && minds == [[.claude, .codex, .own]] && subjects.last?.remark == nil && EditJudge.updating == nil, "one update, to its end: \(done()) \(minds)")
        expect(versions == ["2.1.358"], "the window goes by what was there before the update: \(versions)")
    }

    /// An update that an edit before did not wait for ends while the next one copies and reads the timeline.
    @MainActor static func overlap() async throws {
        let timeline = try open()
        defer { try? timeline.close() }
        var answers = [EditOptions?](), windows = [(minds: [EditJudge.Mind], version: String?, needs: EditJudge.Errand?)]()
        let opus = EditJudge.Agent(mind: .claude, model: "claude-opus-5-6", effort: .max)
        let helper = Helper { edit in
            edit.ask = { _, _, can in
                windows.append((can, EditJudge.standings[.claude]?.version, EditJudge.errand(for: opus, EditJudge.standings)))
                return answers.isEmpty ? nil : answers.removeFirst()
            }
        }
        // Too old for the model that was chosen, and too old altogether.
        for old in ["2.1.329", "2.0.30"] {
            begin()
            put(old, "version"); put("1.5", "takes"); put("2.1.358", "newer")
            (answers, windows) = ([EditOptions(mind: .claude, model: opus.model, effort: opus.effort, balance: false, review: false, errand: .update)], [])
            helper.edit()
            await comes("it updates: \(Notice.said)") { got("errands") == "update\n" }
            helper.edit(); helper.edit()
            await comes("stopped: \(Notice.said)", within: 2) { Notice.said.last == "Edit Tech stopped. The update of Claude Code goes on by itself." }
            (answers, windows, Notice.said) = ([nil], [], [])
            // A long timeline: copying and reading it takes two seconds.
            StandIn.afterReading = (StandIn.readings + 1, { Thread.sleep(forTimeInterval: 2) })
            helper.edit()
            await comes("the window: \(Notice.said)") { has("Cancelled.") }
            StandIn.afterReading = nil
            expect(windows.count == 1 && windows[0].minds == [.claude, .codex, .own] && windows[0].version == "2.1.358" && windows[0].needs == nil, "an update of \(old) that ended while the timeline was read: \(windows)")
        }
    }

    /// On a slow line an update takes a quarter of an hour. It goes on by itself, and so does everything else. A second is a minute here.
    @MainActor static func slowly() async throws {
        let timeline = try open()
        defer { try? timeline.close() }
        EditJudge.pace = 1.0 / 60
        defer { EditJudge.pace = 1 }
        var answers = [EditOptions?](), minds = [[EditJudge.Mind]]()
        let helper = Helper { edit in
            edit.ask = { _, subject, can in
                subjects.append(subject)
                minds.append(can)
                return answers.isEmpty ? nil : answers.removeFirst()
            }
        }
        let still = "Claude Code is still being updated, and that goes on by itself. Choose somebody else for this one, or choose Editing Assistant again in a few minutes."
        begin()
        // npm puts the old version away first. Until the new one is there, there is none at all.
        put("2.1.329", "version"); put("16", "takes"); put("2.1.358", "newer"); put("", "away")
        (answers, minds, subjects) = ([EditOptions(mind: .claude, model: "claude-opus-5-6", effort: .max, balance: false, review: false, errand: .update), nil], [], [])
        let began = Date()
        helper.edit()
        await comes("it updates: \(Notice.said)") { has("Edit Tech: updating Claude Code. This takes a minute or two, and then the window comes by itself…") }
        await comes("it takes longer: \(Notice.said)", within: 6) { Notice.said.last == "Edit Tech: still updating Claude Code. The window comes by itself when that is done, and after ten minutes in any case…" }
        await comes("the window after ten minutes: \(Notice.said)", within: 12) { has("Cancelled.") }
        expect(EditJudge.updating == .claude && minds == [[.claude, .codex, .own], [.codex, .own]] && subjects.last?.remark == still && Date().timeIntervalSince(began) > 9.9, "the window after ten minutes: \(minds) \(String(describing: subjects.last?.remark))")
        // The next edit does not wait for so long.
        (answers, minds, subjects, Notice.said) = ([nil], [], [], [])
        helper.edit()
        await comes("the window after two minutes: \(Notice.said)", within: 5) { has("Cancelled.") }
        expect(Notice.said.first { $0.contains("updating") } == "Edit Tech: updating Claude Code. This takes a minute or two, and then the window comes by itself…" && EditJudge.updating == .claude && minds == [[.codex, .own]] && subjects.map(\.remark) == [still], "the window after two minutes: \(minds) \(subjects.map(\.remark)) \(Notice.said)")
        // With nobody else to ask there is no window, and it says what the matter is.
        put("", "codex")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desk.appendingPathComponent("codex").path)
        (answers, minds, subjects, Notice.said) = ([nil], [], [], [])
        helper.edit("vlog")
        await comes("a day out: \(Notice.said)", within: 5) { Notice.said.last == still }
        expect(minds.isEmpty, "a window with nobody in it: \(minds)")
        // Once it is done, everything is as if nothing had been.
        await comes("the update ends") { EditJudge.updating == nil }
        try writeTools()
        (answers, minds, subjects, Notice.said) = ([nil], [], [], [])
        helper.edit()
        await comes("after it: \(Notice.said)") { has("Cancelled.") }
        expect(minds == [[.claude, .codex, .own]] && subjects.last?.remark == nil && EditJudge.standings[.claude]?.version == "2.1.358" && got("errands") == "update\n", "after it: \(minds) \(String(describing: subjects.last?.remark)) \(got("errands"))")

        // One that was no use says why, also to an edit that only waited for it.
        begin()
        put("2.0.30", "version"); put("1", "takes")
        (answers, minds, subjects) = ([EditOptions(mind: .claude, balance: false, review: false, errand: .update)], [], [])
        helper.edit()
        await comes("it updates: \(Notice.said)") { got("errands") == "update\n" }
        helper.edit(); helper.edit()
        await comes("stopped: \(Notice.said)", within: 2) { Notice.said.last == "Edit Tech stopped. The update of Claude Code goes on by itself." }
        (answers, minds, subjects, Notice.said) = ([nil], [], [], [])
        helper.edit()
        await comes("no use: \(Notice.said)") { has("Cancelled.") }
        expect(minds == [[.codex, .own]] && subjects.last?.remark == "Claude Code is still too old. It says: “Ask whoever brought the lamp.”" && got("errands") == "update\n", "no use: \(minds) \(String(describing: subjects.last?.remark)) \(got("errands"))")
    }

    // MARK: Commands

    /// For how long nobody has touched the keyboard, which is asked from other threads too.
    static var idle: Double { get { untouched.withLock { $0 } } set { untouched.withLock { $0 = newValue } } }
    private static let untouched = OSAllocatedUnfairLock(initialState: 3.0)
    /// And for how long no key and no button was pressed, when that is something else.
    static var still: Double? { get { unpressed.withLock { $0 } } set { unpressed.withLock { $0 = newValue } } }
    private static let unpressed = OSAllocatedUnfairLock(initialState: Double?.none)
    /// Whether Final Cut is open, and how long it takes over an import.
    @MainActor static var isOpen = true
    @MainActor static var takes = 0.2
    /// What is chosen when it is asked what kind of video it is, how often that was asked, and what happens while the question is up.
    @MainActor static var kind: EditStyle?
    @MainActor static var questions = 0
    @MainActor static var meanwhile: () -> Void = {}
    /// What is chosen in the window, and what the window was told. With a number it is one of the picks that are there already.
    @MainActor static var chosen: EditOptions?
    @MainActor static var opens: Int?
    @MainActor static var subjects = [EditDialog.Subject]()
    /// Whether the Mac was kept awake while the window was up.
    @MainActor static var wasAwake = false
    /// How often a report was opened.
    @MainActor static var reports = 0
    /// Final Cut as an app, where its description of project files is looked for.
    nonisolated(unsafe) static var application: URL?
    @MainActor static let pasteboard = NSPasteboard.withUniqueName()
    /// In place of the Mac's clipboard.
    @MainActor static let board = NSPasteboard.withUniqueName()

    /// The helper, with its commands as Final Cut's Services menu gives them.
    @MainActor struct Helper {
        let service = CaptionService()
        private let error = AutoreleasingUnsafeMutablePointer<NSString?>(UnsafeMutablePointer<NSString?>.allocate(capacity: 1))

        init(_ change: @escaping (inout AIEdit) -> Void = { _ in }) {
            service.askStyle = {
                questions += 1
                meanwhile()
                return kind
            }
            service.newEdit = { style in
                var edit = AIEdit(style: style)
                (edit.idle, edit.still) = ({ idle }, { still ?? idle })
                edit.ask = { _, subject, _ in
                    subjects.append(subject)
                    wasAwake = wasAwake || keepsAwake()
                    var options = chosen
                    options?.opens = opens.flatMap { subject.picks.indices.contains($0) ? subject.picks[$0].id : nil }
                    return options
                }
                edit.board = board
                edit.shows = { _ in reports += 1 }
                edit.editor = .init(isRunning: { isOpen }, blocking: { nil }, take: { try await takeIn($0, after: takes) })
                change(&edit)
                return edit
            }
        }

        /// The command as it is in the menu, which asks what kind of video it is. And the one that names the kind, as scripts do and as each
        /// kind had it once: it begins at once, and most of these checks are about what comes after that.
        func choose() { service.aiEdit(pasteboard, userData: "ask", error: error) }
        func edit(_ style: String = "tech") { service.aiEdit(pasteboard, userData: style, error: error) }
        func caption() { service.quoteCaptions(pasteboard, userData: nil, error: error) }
        func balance() { service.balanceAudio(pasteboard, userData: "music", error: error) }
        func customize() { service.customizeCaptions(pasteboard, userData: "style", error: error) }
    }

    /// Whether this program keeps the Mac from going to sleep.
    static func keepsAwake() -> Bool {
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess, let all = found?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return all[NSNumber(value: getpid())]?.contains { ($0[kIOPMAssertionTypeKey] as? String)?.contains("Idle") == true } ?? false
    }

    @MainActor static func has(_ text: String) -> Bool { Notice.said.contains { $0.contains(text) } }
    /// The last message. How long the cut came out is for other checks to say.
    @MainActor static func last() -> String { (Notice.said.last ?? "").replacingOccurrences(of: "0:[0-9][0-9] from 1:00", with: "x from 1:00", options: .regularExpression) }
    /// The files of the edits, and the new projects in the event.
    static func kept() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: EditReport.folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
    static func projects() -> [String] { EditLibrary.projects(in: event).filter { $0 != "Lamps" }.sorted() }
    static func report() -> String { kept().last { $0.hasSuffix(".txt") }.flatMap { try? String(contentsOf: EditReport.folder.appendingPathComponent($0), encoding: .utf8) } ?? "" }

    /// The title the captions are made with, where the installer puts it. An edit without it has something to tell.
    static func installTitle() throws {
        let place = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Motion Templates.localized" + TitleArchive.effectID.dropFirst())
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: place)
    }

    /// Everything as it is before a command, and nothing of the edits before.
    @MainActor static func begin() {
        reset()
        (Notice.said, idle, isOpen, takes, application) = ([], 3, true, 0.2, nil)
        (opens, reports, StandIn.selection, StandIn.playhead) = (nil, 0, nil, nil)
        (kind, questions, meanwhile) = (nil, 0, {})
        (StandIn.refuses, StandIn.blocking, StandIn.hides, StandIn.log) = (0, nil, 0, [])
        chosen = EditOptions(mind: .claude, balance: false, review: false)
        for name in projects() { try? FileManager.default.removeItem(at: event.appendingPathComponent(name)) }
        try? FileManager.default.removeItem(at: EditReport.folder)
    }

    /// Final Cut with the two recordings end to end in its timeline. Their files are inside the library, which it has open for as
    /// long as what this gives back is kept.
    static func open() throws -> FileHandle {
        StandIn.project = "Lamps"
        StandIn.clips = footage.indices.map { index in
            var clip = MixClip(id: "clip-\(index + 1)", name: "IMG_\(index + 1)", row: .main, start: index * 900, frames: 900)
            let path = "Original Media/lamp-\(index + 1).wav"
            var media = MediaReference()
            (media.identifier, media.relativePath) = ("media-\(index + 1)", path)
            media.fileSize = (try? FileManager.default.attributesOfItem(atPath: event.appendingPathComponent(path).path)[.size] as? NSNumber)?.int64Value
            clip.media = media
            return clip
        }
        return try FileHandle(forReadingFrom: library.appendingPathComponent("CurrentVersion.flexolibrary"))
    }

    /// An edit from the menu to the new project, and the other commands meanwhile.
    @MainActor static func commands() async throws {
        let timeline = try open(), helper = Helper()
        defer { try? timeline.close() }

        // From the command to the new project.
        begin()
        kind = .tech
        helper.choose()
        await comes("an edit from beginning to end: \(Notice.said)") { has("is ready") }
        expect(Notice.said.dropLast() == ["Edit Tech: reading “Lamps”…", "Edit Tech: Claude is reading what was said. This takes a minute or two…", "Edit Tech: handing “Lamps – Edit Tech” to Final Cut…"]
            && last() == "“Lamps – Edit Tech” is ready: x from 1:00. It is in the event “Day 1:2”.", "what was on the screen: \(Notice.said)")
        expect(projects() == ["Lamps – Edit Tech"] && kept().count == 2 && kept().allSatisfy { $0.hasPrefix("Lamps – Edit Tech 20") }, "the project and its files: \(projects()) \(kept())")
        expect(subjects.last.map { $0.clips == 2 && $0.seconds == 60 && $0.isWhole && $0.name == "Lamps – Edit Tech" && $0.takes == 150 } ?? false, "what the window says: \(subjects)")
        expect(Notice.passing, "the last message goes by itself")

        // While the timeline is read, everything else waits. That it is, is there to be read all the time.
        begin()
        put("0.8", "slow")
        helper.edit()
        helper.caption(); helper.balance(); helper.customize()
        expect(Notice.said == Array(repeating: "Edit Tech is reading the timeline. Try again in a moment.", count: 3), "other commands while it reads: \(Notice.said)")
        // A command that was let through opens its window as soon as this turn is over. No check shows one.
        if Notice.said.count != 3 { print("Stopped, or a window would open."); exit(1) }
        await comes("it says that it reads: \(Notice.said)") { has("reading “Lamps”") }
        expect(!Notice.passing, "it says that it reads: \(Notice.said)")
        // From then on captions and balances are made as always, and the edit says how far it is when it is asked.
        put("1", "thinks")
        await comes("it goes on: \(Notice.said)") { has("Claude is reading") }
        expect(!wasAwake && keepsAwake(), "the Mac may sleep over the start window, and not over the edit: \(wasAwake) \(keepsAwake())")
        Notice.said = []
        helper.caption()
        await comes("a caption while Claude reads: \(Notice.said)", within: 3) { has("Added") }
        helper.edit("vlog"); helper.edit()
        expect(Notice.said.suffix(2) == ["Edit Tech: Claude is reading what was said. This takes a minute or two… Choose Editing Assistant when that is done.", "Edit Tech: Claude is reading what was said. This takes a minute or two… Choose Editing Assistant once more to stop it."], "asked how far it is: \(Notice.said)")
        // A caption that is being made when the cut is done comes first.
        CaptionWorkflow.work = { await sleep(1.6); return "Added late" }
        helper.caption()
        await comes("the new project waits for a caption: \(Notice.said) \(projects())") { has("Added late") }
        expect(!has("handing") && projects().isEmpty, "the new project waits for a caption: \(Notice.said) \(projects())")
        // Nor is the caption's own message wiped off at once. It stays for two and a half seconds.
        let made = Date()
        await comes("and comes after it: \(Notice.said)") { has("handing") }
        expect(Date().timeIntervalSince(made) > 2.2 && Notice.said.suffix(2).first == "Added late", "the caption's message was there for \(Date().timeIntervalSince(made)) s: \(Notice.said)")
        await comes("and comes after it: \(Notice.said)") { has("is ready") }
        CaptionWorkflow.work = { "Added" }

        // Chosen twice more, it stops. Nothing is left running and nothing is left behind, and the next edit can begin.
        begin()
        put("", "hang")
        helper.edit()
        await comes("it runs: \(Notice.said)") { !got("pid").isEmpty && has("Claude is reading") }
        Notice.said = []
        helper.edit(); helper.edit()
        expect(Notice.said.last == "Stopping Edit Tech…", "it is told to stop: \(Notice.said)")
        helper.edit()
        expect(Notice.said.last == "Edit Tech is stopping. One moment.", "and asked again meanwhile: \(Notice.said)")
        await comes("it stopped: \(Notice.said)", within: 5) { has("Edit Tech stopped. Nothing was changed, and what was heard so far is kept.") }
        expect(kill(pid_t(got("pid").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, 0) != 0 && projects().isEmpty && kept().isEmpty && leftovers().isEmpty, "nothing is left of it: \(projects()) \(kept()) \(leftovers())")

        // Stopped while the result of a caption is still on the screen: each of the two messages waited for the other one to go.
        begin()
        put("", "hang")
        helper.edit()
        await comes("it runs: \(Notice.said)") { !got("pid").isEmpty && has("Claude is reading") }
        helper.caption()
        await comes("a caption: \(Notice.said)") { has("Added") }
        Notice.said = []
        helper.edit(); helper.edit()
        await comes("stopped beside another result: \(Notice.said)", within: 5) { has("Edit Tech stopped. Nothing was changed, and what was heard so far is kept.") }
        expect(Notice.passing, "and that goes by itself")

        // Stopped while it reads: no window comes up any more.
        begin()
        put("5", "slow")
        let asked = subjects.count
        helper.edit("vlog")
        await comes("it reads: \(Notice.said)") { has("reading “Lamps”") }
        helper.edit("vlog"); helper.edit("vlog")
        await comes("stopped while it reads: \(Notice.said)", within: 3) { Notice.said.last == "Edit Vlog stopped. Nothing was changed." }
        expect(subjects.count == asked, "a window after the end")

        // A hand on the keyboard or the mouse: the import waits for it, says so, and can still be stopped.
        begin()
        idle = 0.5
        helper.edit()
        await comes("it waits: \(Notice.said)") { has("the cut is done and goes to Final Cut in a moment…") }
        await sleep(0.7)
        expect(!has("handing") && projects().isEmpty, "it did not wait: \(Notice.said)")
        helper.edit(); helper.edit()
        await comes("stopped at the last moment: \(Notice.said)", within: 3) { Notice.said.last == "Edit Tech stopped. Nothing was changed." }
        expect(projects().isEmpty && kept().isEmpty, "it was not stopped: \(projects()) \(kept())")

        // Cancelled in the window: nobody is asked anything.
        begin()
        chosen = nil
        helper.edit()
        await comes("cancelled: \(Notice.said)") { has("Cancelled. Nothing was changed.") }
        expect(got("cut.calls").isEmpty, "cancelled: \(Notice.said)")

        // Once Final Cut has the file there is nothing to stop, and the other commands wait.
        begin()
        takes = 1.5
        helper.edit()
        await comes("it hands the project over: \(Notice.said)") { has("handing") }
        Notice.said = []
        helper.caption(); helper.edit(); helper.edit(); helper.edit()
        expect(Notice.said == ["Edit Tech is handing its project to Final Cut. Try again in a moment."] + Array(repeating: "Edit Tech: handing “Lamps – Edit Tech” to Final Cut…", count: 3), "commands during that: \(Notice.said)")
        await comes("it was not stopped: \(Notice.said)") { has("is ready") }
        expect(projects() == ["Lamps – Edit Tech"], "it was not stopped: \(Notice.said)")
    }

    /// What kind of video it is: Editing Assistant asks that before anything else, unless there is something else to say.
    @MainActor static func question() async throws {
        let timeline = try open(), helper = Helper()
        defer { try? timeline.close() }

        // Each of the two. Final Cut waits until the command returns, so the window does not come before that.
        for style in EditStyle.allCases {
            begin()
            kind = style
            let count = subjects.count
            helper.choose()
            expect(questions == 0, "the question holds Final Cut up")
            await comes("\(style.name): \(Notice.said)") { has("is ready") }
            expect(questions == 1 && subjects.count == count + 1 && Notice.said.first == "\(style.title): reading “Lamps”…" && projects() == ["Lamps – \(style.title)"], "\(style.name): asked \(questions) times, \(Notice.said) \(projects())")
        }

        // Neither. Final Cut is left alone, nobody is asked anything, and the next command works.
        begin()
        let count = subjects.count
        helper.choose()
        await comes("cancelled: \(Notice.said)") { !Notice.said.isEmpty }
        await sleep(0.4)
        expect(Notice.said == ["Cancelled. Nothing was changed."] && Notice.passing && questions == 1 && subjects.count == count && StandIn.log.isEmpty && got("cut.calls").isEmpty, "cancelled: \(Notice.said) \(StandIn.log)")
        helper.caption()
        await comes("a caption after that: \(Notice.said)") { has("Added") }
        kind = .tech
        helper.choose()
        await comes("and an edit: \(Notice.said)") { has("is ready") }
        expect(questions == 2, "it asks every time: \(questions)")

        // Any command that is chosen while it is up leads to the window. None begins, and there is no second one. It may stay up for as long as
        // it likes: the helper does not go.
        begin()
        let other = Helper()
        (CaptionService.linger, Host.quits) = (0.2, 0)
        other.caption()
        await comes("a caption before it: \(Notice.said)") { has("Added") }
        meanwhile = {
            // A real one, which nobody sees.
            let alert = NSAlert()
            (alert.window.alphaValue, alert.window.ignoresMouseEvents) = (0, true)
            Notice.said = []
            for (after, act) in [(0.2, { other.choose(); other.edit(); other.edit("vlog"); other.caption(); other.balance(); other.customize() }), (0.9, { NSApp.stopModal() })] as [(Double, () -> Void)] {
                RunLoop.main.add(Timer(timeInterval: after, repeats: false) { _ in act() }, forMode: .modalPanel)
            }
            _ = alert.answer()
        }
        other.choose()
        await comes("cancelled after that: \(Notice.said)") { Notice.said.last?.hasPrefix("Cancelled") == true }
        expect(Notice.said == Array(repeating: "Close the FCP Toolkit window first.", count: 6) + ["Cancelled. Nothing was changed."] && questions == 1 && Host.quits == 0, "commands while it is up: \(Notice.said), asked \(questions) times, gone \(Host.quits) times")
        await comes("it stays", within: 5) { Host.quits == 1 }
        CaptionService.linger = 900

        // An edit is running: whoever chooses the command wants to know how far it is, or to stop it. Nothing is asked.
        begin()
        put("", "hang")
        kind = .vlog
        helper.choose()
        await comes("it runs: \(Notice.said)") { !got("pid").isEmpty && has("Claude is reading") }
        (kind, Notice.said) = (.tech, [])
        helper.choose(); helper.choose()
        expect(Notice.said == ["Edit Vlog: Claude is reading what was said. This takes a minute or two… Choose Editing Assistant once more to stop it.", "Stopping Edit Vlog…"], "during an edit: \(Notice.said)")
        await comes("it stopped: \(Notice.said)", within: 5) { has("Edit Vlog stopped. Nothing was changed, and what was heard so far is kept.") }
        expect(questions == 1, "during an edit it was asked \(questions) times")

        // So is a caption or a balance, which has Final Cut in use.
        begin()
        kind = .tech
        CaptionWorkflow.work = { await sleep(0.4); return "Added" }
        helper.caption(); helper.choose()
        await comes("the caption is made: \(Notice.said)") { has("Added") }
        CaptionWorkflow.work = { "Added" }
        expect(Notice.said == ["A caption is being made. Choose the command again in a moment.", "Added"], "during a caption: \(Notice.said)")
        helper.balance(); helper.choose()
        expect(has("A balance is running. Choose Editing Assistant when it has finished."), "during a balance: \(Notice.said)")
        Notice.passing = false
        await comes("the balance ends: \(Notice.said)") { Notice.passing }
        await sleep(0.3)
        expect(questions == 0 && !has("Edit Tech"), "during another command it was asked \(questions) times: \(Notice.said)")

        // The picks of the last edit are still open.
        begin()
        helper.service.newReview = { place, ends in windows.append(Window(place, ends)); return windows.last }
        chosen?.review = true
        kind = .vlog
        helper.choose()
        await comes("the window with the picks: \(Notice.said)") { has("picked. Look it over, or press Make Project.") }
        helper.choose()
        await sleep(0.3)
        expect(questions == 1 && windows.last?.shown == 1 && Notice.said.last == "These are the picks of your last Edit Vlog. Make the project or close the window, then choose Editing Assistant again.", "beside the picks: \(Notice.said), asked \(questions) times")
        windows.last?.ends(.later)
        expect(Notice.said.last == "Your picks are kept. Choose Editing Assistant, then Vlog, on the same clips to go on.", "how to come back to them: \(Notice.said)")

        // An entry from before there was one for both, and a script: they name the kind, and are not asked.
        for style in EditStyle.allCases {
            begin()
            chosen = nil
            kind = style == .tech ? .vlog : .tech
            helper.edit(style.rawValue)
            await comes("cancelled in the next window: \(Notice.said)") { has("Cancelled. Nothing was changed.") }
            expect(questions == 0 && Notice.said.first == "\(style.title): reading “Lamps”…", "one that names the kind: \(Notice.said), asked \(questions) times")
        }
    }

    /// Final Cut comes back from the question. For a moment macOS may still be on the way to its window, and its commands are dimmed.
    @MainActor static func back() async throws {
        let timeline = try open(), helper = Helper()
        defer { try? timeline.close() }
        /// How often it was asked to copy something.
        func copies() -> Int { StandIn.log.filter { $0 == "menu Edit > Copy" }.count }

        begin()
        (kind, StandIn.hides) = (.tech, 4)
        var looks = FinalCut.looks
        meanwhile = { looks = FinalCut.looks - looks }
        helper.choose()
        await comes("its window is a moment late: \(Notice.said)") { has("is ready") }
        expect(looks == 1, "which Final Cut it is was looked at \(looks) times before the question")
        expect(StandIn.hides == 0 && Notice.said.first == "Edit Tech: reading “Lamps”…", "its window is a moment late: \(Notice.said)")
        // One that is on another desktop stays there.
        begin()
        (kind, StandIn.hides) = (.tech, 9999)
        helper.choose()
        let asked = Date()
        await comes("its window does not come: \(Notice.said)", within: 12) { last() == "Final Cut's window is on another desktop. Bring it onto this one and try again." }
        // It has a few seconds for it, and says that it waits.
        expect(!has("reading") && Notice.said.first == "Edit Tech: waiting for Final Cut's window…" && Date().timeIntervalSince(asked) > 4, "its window does not come, after \(Date().timeIntervalSince(asked)) s: \(Notice.said)")

        // One of its clips is selected, and it does not copy it at once.
        for refuses in [0, 2] {
            begin()
            (kind, StandIn.refuses, StandIn.selection) = (.tech, refuses, (["clip-2"], board))
            helper.choose()
            await comes("it refuses \(refuses) times: \(Notice.said)") { has("is ready") }
            expect(copies() == refuses + 1 && subjects.last.map { $0.clips == 1 && !$0.isWhole } == true, "it refuses \(refuses) times: \(StandIn.log) \(String(describing: subjects.last))")
        }
        // It never does. Or something is in the way, and waiting does not help.
        for (blocking, tries) in [(String?.none, 3), ("its “Media Import” window", 1)] {
            begin()
            (kind, StandIn.refuses, StandIn.blocking, StandIn.selection) = (.tech, 9999, blocking, (["clip-2"], board))
            helper.choose()
            await comes("it never copies: \(Notice.said)") { last() == "Final Cut would not run “Copy”. Select the clips in the timeline and try again." }
            expect(copies() == tries, "tried \(copies()) times with \(blocking ?? "nothing") in the way")
        }
        // Stopped meanwhile.
        begin()
        (kind, StandIn.refuses, StandIn.selection) = (.tech, 9999, (["clip-2"], board))
        helper.choose()
        await comes("it is asked to copy: \(StandIn.log)") { copies() == 1 }
        helper.choose(); helper.choose()
        await comes("stopped: \(Notice.said)", within: 5) { Notice.said.last == "Edit Tech stopped. Nothing was changed." }
        let tries = copies()
        await sleep(1.5)
        expect(copies() == tries && questions == 1, "it goes on: \(StandIn.log)")
        begin()
    }

    /// An edit that ends in another way than planned, and what is said about it.
    @MainActor static func endings() async throws {
        let timeline = try open(), helper = Helper()
        defer { try? timeline.close() }

        // A project of that name turns up while Claude reads: the new one gets another name, in its file and in its report too.
        begin()
        put("0.6", "thinks")
        helper.edit()
        await comes("it runs: \(Notice.said)") { has("Claude is reading") }
        try store(event.appendingPathComponent("Lamps – Edit Tech"))
        await comes("a name that was taken meanwhile: \(Notice.said) \(projects())") { has("“Lamps – Edit Tech 2” is ready") }
        expect(projects() == ["Lamps – Edit Tech", "Lamps – Edit Tech 2"], "a name that was taken meanwhile: \(Notice.said) \(projects())")
        expect(kept().allSatisfy { $0.hasPrefix("Lamps – Edit Tech 2 20") } && report().contains("Lamps – Edit Tech 2"), "its files: \(kept())")

        // Final Cut was closed meanwhile. The cut is not lost, and both the message and the report say where it is.
        begin()
        isOpen = false
        helper.edit()
        await comes("Final Cut is closed: \(Notice.said)") { has("The cut is done") }
        expect(last() == "The cut is done (x from 1:00), but Final Cut is closed. Open the project file in Movies › AI Edits to import it." && !has("handing"), "Final Cut is closed: \(Notice.said)")
        expect(report().hasPrefix("NOT IN FINAL CUT YET: Final Cut is closed.") && report().contains(EditReport.folder.path) && report().contains("“I would not buy it again, honestly.”"), "the report says so first: \(report().prefix(300))")

        // The project file has a mistake in it, here because Final Cut's description allows nothing. It never gets to Final Cut,
        // and still nothing is lost.
        begin()
        let strict = room.appendingPathComponent("Strict.app"), rules = strict.appendingPathComponent("Contents/Frameworks/Interchange.framework/Versions/A/Resources")
        try FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        try Data("<!ELEMENT html EMPTY>".utf8).write(to: rules.appendingPathComponent("FCPXMLv1_11.dtd"))
        application = strict
        helper.edit()
        await comes("a project file with a mistake: \(Notice.said)") { has("The cut is done") }
        expect(last() == "The cut is done (x from 1:00), but its project file has a mistake in it, so Final Cut did not get it. The report lists every cut." && !has("handing") && projects().isEmpty, "a project file with a mistake: \(Notice.said)")
        expect(kept().count == 2 && report().hasPrefix("NOT IN FINAL CUT YET: its project file has a mistake in it") && report().contains("\nThe mistake: ") && report().contains("“I would not buy it again, honestly.”"), "the report is there all the same: \(kept()) \(report().prefix(300))")

        // The drive with the library was unplugged, or the one with the footage.
        for (there, said) in [(library, "the library “Home” is not where it was. Open the project file in Movies › AI Edits to import it."), (files()[1].deletingLastPathComponent(), "the drive with the footage is not connected. Connect it, then open the project file in Movies › AI Edits."),
                              (files()[1], "the file of IMG_2 could not be found. Connect the drive, then open the project file in Movies › AI Edits.")] {
            begin()
            put("0.6", "thinks")
            helper.edit()
            await comes("it runs: \(Notice.said)") { has("Claude is reading") }
            let away = room.appendingPathComponent("Away")
            try FileManager.default.moveItem(at: there, to: away)
            await comes("a drive is away: \(Notice.said)") { has("The cut is done") }
            expect(last() == "The cut is done (x from 1:00), but \(said)" && !has("handing"), "a drive is away: \(Notice.said)")
            expect(!FileManager.default.fileExists(atPath: there.path), "something is made in its place")
            try FileManager.default.moveItem(at: away, to: there)
        }

        // A tool that fails: one message, with what to do.
        begin()
        complain("Not logged in · Please run /login")
        let failed = EditJudge.Trouble(mind: .claude, kind: .sign(app: nil)).localizedDescription
        helper.edit()
        await comes("a tool that fails: \(Notice.said)") { has(failed + " What was heard is kept: choose Editing Assistant again to ask once more.") }

        // It fails just after a caption was made. What the caption has to say is read first.
        begin()
        complain("Not logged in · Please run /login")
        put("0.6", "thinks")
        helper.edit()
        await comes("it runs: \(Notice.said)") { has("Claude is reading") }
        helper.caption()
        await comes("a caption shortly before the end: \(Notice.said)") { Notice.said.last == "Added" }
        let added = Date()
        await comes("and then the end: \(Notice.said)") { has("What was heard is kept") }
        expect(Date().timeIntervalSince(added) > 2.2 && Notice.said.suffix(2).first == "Added", "the caption's message was there for \(Date().timeIntervalSince(added)) s: \(Notice.said)")

        // A day out is not cut without somebody to judge what was said, and the message says what is missing. (Where a sign-in or an update
        // helps, the window comes up instead: `errands`.)
        begin()
        for name in ["claude", "codex"] { put("nonsense", name) }
        helper.edit("vlog")
        await comes("nobody to ask: \(Notice.said)") { has("Edit Vlog goes by what was said, and needs Claude Code or Codex to judge that. Claude Code could not be started. Install it again.") }
        try writeTools()
        expect(AIEdit.nobody([:]) == "Edit Vlog goes by what was said, and needs Claude Code or Codex to judge that. Neither is on this Mac: install one and sign in.", "neither is there: \(AIEdit.nobody([:]))")

        // Files that are not there before anything is heard, and a folder that macOS does not let the helper look into. The two look the
        // same from here, so the message names both.
        let footage = files(), folder = footage[1].deletingLastPathComponent(), aside = room.appendingPathComponent("Aside.wav")
        begin()
        try FileManager.default.moveItem(at: footage[1], to: aside)
        helper.edit()
        await comes("a file that is not there: \(Notice.said)") { last() == "Could not find the file of IMG_2. Connect its drive, or allow its folder in System Settings › Privacy & Security › Files & Folders." }
        try FileManager.default.moveItem(at: aside, to: footage[1])
        begin()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        helper.edit()
        await comes("a folder that may not be looked into: \(Notice.said)") { last() == "Could not find the files of IMG_1 and IMG_2. Connect their drive, or allow their folder in System Settings › Privacy & Security › Files & Folders." }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        // No edit begins while a balance or a caption runs.
        begin()
        CaptionWorkflow.work = { await sleep(0.4); return "Added" }
        helper.caption(); helper.edit()
        expect(Notice.said == ["A caption is being made. Choose the command again in a moment."], "an edit during a caption: \(Notice.said)")
        await comes("the caption is made: \(Notice.said)") { has("Added") }
        expect(!has("reading"), "the caption is made: \(Notice.said)")
        helper.balance(); helper.edit("vlog")
        expect(has("A balance is running. Choose Editing Assistant when it has finished."), "an edit during a balance: \(Notice.said)")
        Notice.passing = false
        await comes("the balance ends: \(Notice.said)") { Notice.passing }

        // Stopped at the very last moment before the import: Final Cut gets nothing any more. A moment later it is too late, and
        // what is said is still true.
        for isLate in [false, true] {
            begin()
            var ending = helper.service.newEdit(.tech), run: Task<String, Error>?, told = "", looks = 0
            ending.isBusy = { if !isLate { run?.cancel() }; return false }
            ending.borrows = { if isLate, $0 == .importing { run?.cancel() } }
            ending.editor.isRunning = { looks += 1; return true }
            run = Task { [ending] in try await ending.run() }
            let stopped = await fault { told = try await run?.value ?? "" }
            expect(isLate ? told.contains("is ready") && projects().count == 1 && looks < 5 : stopped == "stopped" && projects().isEmpty && kept().isEmpty, "stopped \(isLate ? "too late" : "at the last moment"): \(stopped)\(told) \(projects()) \(kept()), \(looks) looks at Final Cut")
        }

        // A rehearsal works everything out and writes it down. Final Cut gets nothing.
        begin()
        var rehearsal = helper.service.newEdit(.tech)
        rehearsal.rehearsal = room.appendingPathComponent("Rehearsal")
        rehearsal.editor.take = { _ in expect(false, "Final Cut got a rehearsal") }
        let told = try await rehearsal.run(), files = try FileManager.default.contentsOfDirectory(atPath: rehearsal.rehearsal!.path).sorted()
        expect(told.hasPrefix("Rehearsed: 0:") && told.hasSuffix(" of 1:00 would stay") && files == ["edit.fcpxml", "edit.txt", "timeline.archive"] && kept().isEmpty, "a rehearsal: \(told) \(files) \(kept())")

        // Somebody opens another project while the timeline is copied. A balance would have changed something by then.
        begin()
        var early = helper.service.newEdit(.tech)
        let open = StandIn.project
        early.status = { _ in StandIn.project = "Another one" }
        let changed = await fault { _ = try await early.run() }
        StandIn.project = open
        expect(changed == "The open project changed, so the run stopped. Nothing was changed.", "another project at the start: \(changed)")

        // A tool that will not end is left behind after a while, and the next command is for a new helper. Whatever the old one
        // still does is ignored.
        begin()
        put("", "stubborn")
        helper.service.stopsWithin = 1
        helper.edit()
        await comes("it runs: \(Notice.said)") { !got("pid").isEmpty && has("Claude is reading") }
        helper.edit(); helper.edit()
        await comes("it is given up on: \(Notice.said)", within: 5) { has("Edit Tech stopped. Nothing was changed, and what was heard so far is kept.") }
        await makesWay(helper)
        kill(pid_t(got("pid").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, SIGKILL)
        await sleep(0.7)
        expect(!has("stopped") && !has("handing") && projects().isEmpty && kept().isEmpty, "the one left behind goes on: \(Notice.said) \(projects())")
    }

    /// When the helper goes, and when it must not.
    @MainActor static func leaving() async throws {
        let timeline = try open(), helper = Helper()
        defer { try? timeline.close() }

        // An update of a tool goes on when nobody waits for it any more. The helper stays for as long as it does: another one would not know
        // why the tool is not there.
        begin()
        CaptionService.linger = 0.2
        put("2.1.329", "version"); put("3", "takes"); put("2.1.358", "newer")
        Host.quits = 0
        let update = Task { try await EditJudge.run(.update, .claude) }
        await comes("it updates") { got("errands") == "update\n" }
        helper.caption()
        await comes("a caption meanwhile: \(Notice.said)") { has("Added") }
        await sleep(1)
        expect(EditJudge.updating == .claude && Host.quits == 0, "the helper left in the middle of an update")
        _ = try await update.value
        helper.caption()
        await comes("it goes when there is nothing to do", within: 5) { Host.quits == 1 }

        // It goes a while after the last command. An edit can take longer than that, and is not left in the middle. Nor is the
        // message at its end, which stays on the screen until somebody is at the Mac.
        begin()
        Host.quits = 0
        CaptionService.linger = 0.3
        put("1", "thinks")
        idle = 100
        helper.edit()
        await comes("it runs: \(Notice.said)") { has("Claude is reading") }
        helper.caption()
        await comes("a caption meanwhile: \(Notice.said)") { has("Added") }
        await comes("an edit nobody sees: \(Notice.said)") { has("is ready") }
        expect(Host.quits == 0, "the helper went in the middle of an edit")
        await sleep(1)
        expect(Host.quits == 0 && !Notice.passing, "it went before anybody could read the end: \(Notice.said)")
        idle = 0
        await comes("somebody is back: \(Notice.said)", within: 3) { Notice.passing }
        expect(has("is ready"), "somebody is back: \(Notice.said)")
        CaptionService.linger = 900

        // The system's sound reader stands still. The edit comes to its end without it, and the next command is for a new helper.
        // A caption that began before that end would not come back, and the cut would wait for it.
        begin()
        chosen = EditOptions(mind: .claude, balance: true, review: false)
        idle = 0
        let deaf = Helper { $0.standstill = 0.3; $0.measure = { _, _, _, _ in await standStill(); return .nothing } }
        deaf.edit()
        await comes("a reader that stands still: \(Notice.said)") { has("goes to Final Cut in a moment") }
        deaf.caption()
        expect(Notice.said.last == "Edit Tech is running. Choose the command again when it has finished.", "a caption after that: \(Notice.said)")
        idle = 3
        await comes("the edit after that: \(Notice.said)") { has("is ready") }
        await makesWay(deaf)
    }

    /// After something that does not come back no command begins in this helper. It says so, and goes.
    @MainActor static func makesWay(_ helper: Helper, line: Int = #line) async {
        (Notice.said, Host.quits, questions) = ([], 0, 0)
        helper.choose(); helper.edit(); helper.caption(); helper.balance(); helper.customize()
        expect(Notice.said == Array(repeating: "FCP Toolkit has to restart. Choose the command again in a few seconds.", count: 5), "commands after that: \(Notice.said)", line: line)
        // A command that was let through opens its window as soon as this turn is over. No check shows one.
        if Notice.said.count != 5 { print("Stopped, or a window would open."); exit(1) }
        await comes("the helper stays", within: 5, line: line) { Host.quits == 1 }
        expect(questions == 0, "it asked what kind of video it is, and could not go on", line: line)
    }

    // MARK: Looking over the picks

    /// The window in which the picks are looked over, as the helper sees it.
    @MainActor final class Window: ReviewHandle {
        let place: URL, ends: @MainActor (ReviewRun.End) -> Void
        var shown = 0, isStopped = false, spot: EditReview.Spot?
        init(_ place: URL, _ ends: @escaping @MainActor (ReviewRun.End) -> Void) { (self.place, self.ends) = (place, ends) }
        func show(at spot: EditReview.Spot?) { shown += 1; self.spot = spot }
        func stop() { isStopped = true }
        /// What the editor makes of the picks.
        func change(_ work: (inout EditReview) -> Void) throws {
            var review = try EditReviews().open(place).review
            work(&review)
            try EditReviews().save(review, looked: [0], in: place)
        }
    }
    @MainActor static var windows = [Window]()

    /// Chooses the command, and waits for the window with the picks. `opening` is the number of those that are there already.
    @MainActor static func picks(_ helper: Helper, _ style: String = "tech", opening: Int? = nil, line: Int = #line) async -> Window {
        let before = windows.count
        opens = opening
        chosen?.review = true
        helper.edit(style)
        await comes("the window with the picks: \(Notice.said)", line: line) { windows.count > before && has("picked. Look it over, or press Make Project.") }
        return windows.last ?? Window(room) { _ in }
    }

    /// From the picks to the project: the window, what goes on meanwhile, and every way it can end.
    @MainActor static func reviews() async throws {
        let timeline = try open(), helper = Helper(), clips = StandIn.clips
        defer { try? timeline.close() }
        helper.service.newReview = { place, ends in windows.append(Window(place, ends)); return windows.last }
        try installTitle()
        let price = "“I would not buy it again, honestly.”"
        func count() -> Int { got("cut.calls").count }
        func edit(again: Bool = false, line: Int = #line) async -> Window { await picks(helper, opening: again ? 0 : nil, line: line) }

        // The edit is over when the window is there. No project is made, and other commands work as always.
        begin()
        CaptionService.linger = 0.3
        chosen?.leaveCuts = true
        let first = await edit()
        expect(first.shown == 0 && projects().isEmpty && kept().isEmpty && count() == 1, "it comes up and takes nothing away: \(first.shown) \(projects())")
        expect(Notice.said.last?.hasSuffix("No window in sight? Choose Editing Assistant again.") == true, "and says how to find it: \(Notice.said)")
        helper.caption()
        await comes("a caption meanwhile: \(Notice.said)") { has("Added") }
        Host.quits = 0
        await sleep(1)
        expect(Host.quits == 0 && !first.isStopped, "the helper stays for as long as it is open")
        CaptionService.linger = 900
        helper.edit()
        expect(first.shown == 1 && windows.count == 1 && Notice.said.last == "These are the picks of your last Edit Tech. Make the project or close the window, then choose Editing Assistant again.", "choosing the command shows it: \(Notice.said)")
        helper.edit("vlog")
        expect(first.shown == 2 && windows.count == 1 && Notice.said.last?.hasSuffix("then choose Editing Assistant again.") == true, "and so does the other one: \(Notice.said)")

        // The project is made of what the editor has made of the picks. Nobody is asked and nothing is heard once more.
        try first.change { review in review.set(review.rows.indices.filter { review.words($0).hasPrefix("I would not") || review.words($0).hasPrefix("It has three") }.reduce(into: [:]) { $0[$1] = !review.isOn($1) }) }
        // A balance is at work. The project waits for it.
        CaptionWorkflow.work = { await sleep(0.8); return "Added late" }
        helper.caption()
        Notice.said = []
        first.ends(.make(leaveCuts: false))
        await comes("the project from the picks: \(Notice.said)") { has("is ready") }
        CaptionWorkflow.work = { "Added" }
        expect(Notice.said.firstIndex(of: "Added late") ?? 99 < Notice.said.firstIndex { $0.contains("handing") } ?? 0, "after the other command: \(Notice.said)")
        expect(first.isStopped && projects() == ["Lamps – Edit Tech"] && count() == 1 && last() == "“Lamps – Edit Tech” is ready: x from 1:00. It is in the event “Day 1:2”. To change a pick, stop at it there and choose Editing Assistant, then Tech.", "from the picks: \(Notice.said) \(count())")
        func documentHasDisabledClips() -> Bool {
            let file = kept().first { $0.hasSuffix(".fcpxml") }
            let data = file.flatMap { try? String(contentsOf: EditReport.folder.appendingPathComponent($0), encoding: .utf8) }
            expect(data != nil, "there is a project file")
            return data?.contains("enabled=\"0\"") == true
        }
        let original = try EditReviews().open(first.place)
        expect(original.job.options.leaveCuts && !documentHasDisabledClips() && !report().contains("Its timeline is"), "a continuous project from a review with disabled clips initially on")
        let told = report()
        expect(told.contains("Decided by Claude, looked over by you: 2 changes.") && told.contains("Back in: \(price)") && told.contains("Out: “It has three levels and a clip.”") && told.contains("It had gone with the reason: an opinion that is not needed"), "the report says what was changed:\n\(told)")
        expect(!told.contains("  \(price) an opinion"), "and does not list it as gone")

        expect(reports == 0, "nobody needs the list of what they have just been through")

        // The same footage again: the picks are there with the changes, and open at once, in front of everything.
        begin()
        let second = await edit(again: true)
        expect(subjects.last?.picks.first.map { $0.found == .footage && $0.changes == 2 && $0.folder.lastPathComponent == first.place.lastPathComponent } == true, "the last picks: \(String(describing: subjects.last?.picks))")
        expect(second.place.path == first.place.path && second.shown == 1 && count() == 0 && Notice.said.last?.contains("No window in sight?") == false, "opened again: \(Notice.said)")
        let opened = try EditReviews().open(second.place)
        expect(opened.review.changes == 2 && opened.changes?.looked == [0] && opened.job.name == "Lamps – Edit Tech", "as they were left: \(opened.review.changes)")
        second.ends(.later)
        await comes("closed: \(Notice.said)") { Notice.said.last == "Your picks are kept. Choose Editing Assistant, then Tech, on the same clips to go on." }
        expect(second.isStopped && projects().isEmpty, "nothing is made")

        // The disk is full, and somebody has closed the window all the same. Nobody promises them their changes.
        begin()
        let lost = await edit(again: true)
        Notice.said = []
        lost.ends(.unsaved)
        await comes("closed without saving: \(Notice.said)") { Notice.said.last == "The last changes to your picks could not be saved." }

        // In the project that was made of them they are found too, although its clips are others. That one stays as it is.
        begin()
        try store(event.appendingPathComponent("Lamps – Edit Tech"))
        StandIn.project = "Lamps – Edit Tech"
        StandIn.clips[1].frames = 600
        let third = await edit(again: true)
        expect(subjects.last?.picks.first?.found == .made && third.place.path == first.place.path, "from the finished project: \(String(describing: subjects.last?.picks))")
        third.ends(.make(leaveCuts: true))
        await comes("made once more: \(Notice.said)") { has("“Lamps – Edit Tech 2” is ready") }
        let reopened = try EditReviews().open(third.place)
        expect(!reopened.job.options.leaveCuts && documentHasDisabledClips() && report().contains("Its timeline is") && count() == 0, "an extended timeline from a continuous cut without asking the model again")
        let archive = library.appendingPathComponent("Finished")
        for folder in [archive, archive.appendingPathComponent("Lamps – Edit Tech 3")] { try store(folder) }
        expect(EditLibrary.names(in: library).contains("Lamps – Edit Tech 3") && EditLibrary.freeName("Lamps", .tech, taken: EditLibrary.names(in: library)) == "Lamps – Edit Tech 4", "a name that is taken in another event: \(EditLibrary.names(in: library))")
        try FileManager.default.removeItem(at: archive)
        expect(projects() == ["Lamps – Edit Tech", "Lamps – Edit Tech 2"] && report().contains("Made from “Lamps”") && report().contains(price), "from the picks of the raw clips: \(projects())\n\(report().prefix(400))")
        // A part of the clips, and the project under another name.
        for name in ["Lamps", "Lamps, the good ones"] {
            begin()
            StandIn.project = name
            chosen = nil
            helper.edit()
            await comes("cancelled: \(Notice.said)") { has("Cancelled") }
            expect(subjects.last.map { Set($0.picks.map(\.found.word)) == ["clips"] } == true, "of a part of the shoot in “\(name)”: \(String(describing: subjects.last?.picks))")
        }
        (StandIn.project, StandIn.clips) = ("Lamps", clips)

        // A window that crashes comes back once. The second time, or when it does not even begin, the helper says so.
        begin()
        let fourth = await edit(again: true)
        fourth.ends(.lost(atOnce: false))
        await comes("it is opened once more") { windows.count == 6 && windows.last?.place.path == fourth.place.path }
        expect(fourth.isStopped && !has("closed by itself"), "without a word: \(Notice.said)")
        windows.last?.ends(.lost(atOnce: false))
        await comes("and then no more: \(Notice.said)") { Notice.said.last == "The window with the picks closed by itself. Your picks are kept. Choose Editing Assistant, then Tech, on the same clips to go on." }
        // What an old window has to say does not count any more.
        fourth.ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        await sleep(0.3)
        expect(windows.count == 6 && !has("making the project"), "an old one: \(Notice.said)")
        // After two of those there would be no window for it any more, which has checks of its own.
        EditReviews().closed(fourth.place, byItself: false)
        for (end, said) in [(ReviewRun.End.lost(atOnce: true), "The window with the picks closed by itself."), (.unreadable, "The picks could not be opened. Choose Editing Assistant again.")] {
            begin()
            let window = await edit(again: true)
            window.ends(end)
            await comes("\(end): \(Notice.said)") { Notice.said.last?.hasPrefix(said) == true }
        }

        // Changes that cannot be read are no reason to lose the picks. And picks that cannot be read are not offered.
        begin()
        try Data("{".utf8).write(to: first.place.appendingPathComponent("changes.json"))
        let hurt = try EditReviews().open(first.place)
        expect(hurt.isDamaged && hurt.review.changes == 0 && hurt.changes == nil, "changes that cannot be read")
        EditReviews().setAside(first.place)
        let mended = try EditReviews().open(first.place)
        expect(!mended.isDamaged && FileManager.default.fileExists(atPath: first.place.appendingPathComponent("changes-unread.json").path), "they are put aside")
        try FileManager.default.removeItem(at: first.place.appendingPathComponent("heard.json"))
        chosen = nil
        helper.edit()
        await comes("cancelled: \(Notice.said)") { has("Cancelled") }
        expect(subjects.last?.picks.isEmpty == true, "picks that cannot be opened: \(String(describing: subjects.last?.picks))")

        // Whoever does not want the window gets the project at once, and finds the picks later all the same.
        begin()
        let before = windows.count
        helper.edit()
        await comes("without the window: \(Notice.said)") { has("is ready") }
        expect(windows.count == before && !has("To change a pick"), "no window: \(Notice.said)")
        begin()
        let fifth = await edit(again: true)
        expect(subjects.last?.picks.first.map { $0.found == .footage && $0.changes == 0 } == true, "and the picks are there: \(String(describing: subjects.last?.picks))")

        // Something in the helper does not come back while the window is open. A new helper has to come, and it would stay as long as the
        // window does.
        SoundReader.isStuck = true
        Notice.said = []
        fifth.ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        await comes("the project has to wait: \(Notice.said)", within: 3) { Notice.said.last?.hasPrefix("FCP Toolkit has to restart first. Your picks are kept") == true }
        expect(projects().isEmpty, "and is not made")
        SoundReader.isStuck = false
        begin()
        let sixth = await edit(again: true)
        SoundReader.isStuck = true
        (Host.quits, Notice.said) = (0, [])
        helper.caption()
        expect(sixth.isStopped && Notice.said.last == "FCP Toolkit has to restart. Choose the command again in a few seconds. Your picks are kept: choose Editing Assistant, then Tech, on the same clips to open them again.", "another command: \(Notice.said)")
        await comes("the helper stays", within: 9) { Host.quits == 1 }
        SoundReader.isStuck = false
    }

    /// The same where there is something in the way of the window.
    @MainActor static func reviewsAnyway() async throws {
        let timeline = try open(), helper = Helper()
        defer { try? timeline.close() }
        helper.service.newReview = { place, ends in windows.append(Window(place, ends)); return windows.last }

        // It cannot be opened: the project is made at once, and its report says why nobody was asked. From the picks nothing is made then.
        begin()
        chosen?.review = true
        helper.service.newReview = { _, _ in nil }
        helper.edit()
        await comes("no window: \(Notice.said)") { has("is ready") }
        expect(report().contains("The window to look over the picks could not be opened. Choose Editing Assistant, then Tech, on the same clips to try again."), "the report says so: \(report().prefix(600))")
        begin()
        opens = 0
        helper.edit()
        await comes("no window for the last picks: \(Notice.said)") { has("The window with the picks could not be opened. They are kept: choose Editing Assistant, then Tech, to try again.") }
        expect(projects().isEmpty, "and nothing is made")
        helper.service.newReview = { place, ends in windows.append(Window(place, ends)); return windows.last }

        // Nothing can be written where the picks are kept: a cut is not lost over that.
        let folder = EditReviews().folder
        try? FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        begin()
        chosen?.review = true
        helper.edit()
        await comes("no room for the picks: \(Notice.said)") { has("is ready") }
        expect(windows.isEmpty && report().contains("The picks could not be saved, so there was no window to look them over: "), "the report says so: \(report().prefix(600))")
        try FileManager.default.removeItem(at: folder)

        // A day out: with nobody to ask there is no new cut, but the last picks can still be opened.
        begin()
        chosen?.review = true
        helper.edit("vlog")
        await comes("the picks of a day out: \(Notice.said)") { windows.count == 1 }
        windows[0].ends(.later)
        begin()
        put("{\"loggedIn\": false}", "signed.json"); put("Not logged in", "signed.txt")
        opens = 0
        helper.edit("vlog")
        await comes("with nobody to ask: \(Notice.said)") { windows.count == 2 && windows[1].shown == 1 }
        windows[1].ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        await comes("and the project of it: \(Notice.said)") { has("“Lamps – Edit Vlog” is ready") }

        // Stopped before the window is there, because somebody types on: nothing opens any more, and the picks are kept.
        begin()
        idle = 0.5
        chosen?.review = true
        helper.edit()
        await comes("the picks are there: \(Notice.said)") { !EditReviews().last(EditReviews.key(.tech, (try? EditShoot(clipboard: StandIn.copied())) ?? shoot().shoot, files: files(), language: EditListener.language), .tech, project: "Lamps", home: EditHome(library: library, event: "Day 1:2"), media: []).isEmpty }
        helper.edit(); helper.edit()
        await comes("stopped: \(Notice.said)", within: 4) { Notice.said.last == "Edit Tech stopped. Nothing was changed, and the picks are kept: choose Editing Assistant, then Tech, on the same clips to look them over." }
        idle = 3
        await sleep(0.8)
        expect(windows.count == 2, "a window after the end")

        // A run from the command line that must show nothing makes the project at once.
        begin()
        let given = CommandLine.arguments, status = room.appendingPathComponent("status.txt")
        CommandLine.arguments = [given[0], "--status", status.path, "--no-window", "--edit-tech"]
        let quiet = Helper()
        quiet.service.newReview = { place, ends in windows.append(Window(place, ends)); return windows.last }
        quiet.service.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        CommandLine.arguments = given
        await comes("from the command line: \(Notice.said)") { has("is ready") }
        expect(windows.count == 2, "a window nobody wanted")

        // A picture of the window for the picks in a folder.
        let picks = EditReviews().last(nil, .vlog, project: "Lamps", home: EditHome(library: library, event: "Day 1:2"), media: []).first
        expect(picks?.found == .project, "the picks of the day out: \(String(describing: picks))")
        for (place, answer) in [(picks?.folder ?? room, "Saved a picture of the window."), (room, "Could not draw the window.")] {
            let picture = room.appendingPathComponent("picks.png")
            try? FileManager.default.removeItem(at: picture)
            CommandLine.arguments = [given[0], "--status", status.path, "--ask-review", place.path, picture.path]
            CaptionService().applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            CommandLine.arguments = given
            let said = (try? String(contentsOf: status, encoding: .utf8)) ?? "nothing"
            expect(said == answer && (NSImage(contentsOf: picture) != nil) == answer.hasPrefix("Saved"), "a picture of the picks in \(place.lastPathComponent): \(said)")
        }
    }

    /// Which of the cuts that are kept are offered, in which order, and what is brought up to date when one is opened.
    @MainActor static func keeping() async throws {
        let timeline = try open(), reviews = EditReviews(), here = EditHome(library: library, event: "Day 1:2")
        defer { try? timeline.close() }
        reset()
        let made = job(.tech), copied = StandIn.copied(), thought = try await AIEdit(style: .tech).think(made)
        let review = EditReview(thought.shoot, phrases: thought.phrases, decided: thought.decision, style: .tech), key = EditReviews.key(.tech, made.shoot, files: made.files, language: "en") ?? "?"
        func ago(_ hours: Double) -> Date { Date().addingTimeInterval(-hours * 3600) }
        /// Keeps a cut, so many hours ago, and changes something in it later. `media` are other names for its two files.
        func keep(_ hours: Double, changed: Double? = nil, key: String? = nil, project: String = "Lamps", event: String = "Day 1:2", media: (String, String)? = nil) throws -> URL {
            var job = made, copied = copied
            (job.project, job.home.event) = (project, event)
            for (index, name) in (media.map { [$0.0, $0.1] } ?? []).enumerated() {
                job.shoot.recordings[index].asset.identifier = name
                copied = copied.replacing(Data("media-\(index + 1)".utf8), with: Data(name.utf8))
            }
            var thought = thought
            thought.shoot = job.shoot
            let place = try reviews.keep(job, thought, review, style: .tech, timeline: copied, key: key, date: ago(hours))
            if let changed { try touch(place, changed) }
            return place
        }
        func touch(_ place: URL, _ hours: Double) throws {
            var other = try reviews.open(place).review
            other.set([0], isOn: !other.isOn(0))
            try reviews.save(other, in: place, date: ago(hours))
        }
        func last(_ project: String, _ media: Set<String> = ["media-1", "media-2"], key: String? = nil, home: EditHome = here) -> [EditReviews.Last] { reviews.last(key, .tech, project: project, home: home, media: media) }
        func names(_ found: [EditReviews.Last]) -> [String] { found.map(\.folder.lastPathComponent) }
        func clear() { try? FileManager.default.removeItem(at: reviews.folder) }

        // Expire our own old files, leaving any other material and linked folders alone.
        do {
            let files = FileManager.default
            let expired = try keep(800, key: key), fresh = try keep(799, key: key), mixed = try keep(798)
            let loose = reviews.folder.appendingPathComponent("notes.txt")
            let extra = mixed.appendingPathComponent("my translation.txt")
            let other = reviews.folder.appendingPathComponent("tech-examples")
            try files.createDirectory(at: other, withIntermediateDirectories: true)
            for item in [loose, extra, other.appendingPathComponent("cut.json")] {
                try Data("mine".utf8).write(to: item)
            }
            for dir in [expired, fresh, mixed, other] {
                for item in try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) + [dir] {
                    try files.setAttributes([.modificationDate: ago(800)], ofItemAtPath: item.path)
                }
            }
            try files.setAttributes([.modificationDate: ago(800)], ofItemAtPath: loose.path)
            try touch(fresh, 2)
            let linked = reviews.folder.appendingPathComponent("tech-\(UUID().uuidString)-20200101-000000-000")
            try files.createSymbolicLink(at: linked, withDestinationURL: other)
            reviews.tidy()
            expect(!files.fileExists(atPath: expired.path) && !files.fileExists(atPath: mixed.appendingPathComponent("timeline.archive").path), "stale picks and their timeline copies expire")
            expect(files.fileExists(atPath: fresh.appendingPathComponent("changes.json").path), "a recent change keeps old picks")
            expect([extra, loose, other.appendingPathComponent("cut.json"), linked].allSatisfy { files.fileExists(atPath: $0.path) },
                   "cleanup leaves notes, unrelated folders and links alone")
            clear()
        }

        // A cut has the same name for the same stretches that can be heard, whatever else was done to them.
        var other = made
        other.shoot.recordings[0].settings = [(0, EditSetting(volume: -6))]
        expect(EditReviews.key(.tech, other.shoot, files: other.files, language: "en") == key, "a clip that is less loud")
        other.shoot.recordings[0].isMute = true
        expect(EditReviews.key(.tech, other.shoot, files: other.files, language: "en") != key, "a clip that was turned all the way down: its lines are not in that cut")

        // Of the same footage: what somebody has worked on last comes first, and the others are there as well.
        let old = try keep(9, changed: 5, key: key), new = try keep(3, key: key), foreign = try keep(1, key: "tech-other")
        var found = last("Lamps", key: key)
        expect(names(found) == [new, old].map(\.lastPathComponent) && found.allSatisfy { $0.found == .footage } && found.map(\.changes) == [0, 1], "a new cut before an older one with changes: \(found)")
        expect(found[0].levels == made.options.levels && found[1].levels == nil, "with its levels: \(String(describing: found[0].levels))")
        try touch(old, 0.5)
        expect(names(last("Lamps", key: key)) == [old, new].map(\.lastPathComponent), "and the older one again when somebody went back to it: \(last("Lamps", key: key))")
        // A window that was only looked at counts too: what is opened and closed is what comes up again.
        try reviews.save(try reviews.open(new).review, in: new)
        expect(names(last("Lamps", key: key)) == [new, old].map(\.lastPathComponent), "opened last: \(last("Lamps", key: key))")
        // The first one is known to open, or it is not the first.
        try FileManager.default.removeItem(at: new.appendingPathComponent("heard.json"))
        expect(names(last("Lamps", key: key)) == [old.lastPathComponent], "one that is broken: \(last("Lamps", key: key))")
        try FileManager.default.removeItem(at: old.appendingPathComponent("about.json"))
        expect(names(last("Lamps", key: key)) == [foreign.lastPathComponent] && last("Lamps", key: key).first?.found == .clips, "of these clips in another selection: \(last("Lamps", key: key))")
        clear()
        for hours in 1...10 { _ = try keep(Double(hours), key: key) }
        expect(last("Lamps", key: key).count == 8, "no longer list than anybody reads: \(last("Lamps", key: key).count)")

        // The project that was made of a cut. Its name may be used again when it is gone, and leads to the new one alone.
        clear()
        let first = try keep(9, changed: 1), second = try keep(8)
        reviews.made("Lamps – Edit Tech", in: first)
        expect(reviews.hasMade("Lamps – Edit Tech", .tech) && !reviews.hasMade("Lamps – Edit Tech", .vlog) && !reviews.hasMade("Lamps", .tech), "which names there are")
        expect(names(last("Lamps – Edit Tech")) == [first.lastPathComponent], "made of the first: \(last("Lamps – Edit Tech"))")
        reviews.made("Lamps – Edit Tech", in: second)
        found = last("Lamps – Edit Tech")
        expect(names(found) == [second.lastPathComponent] && found[0].found == .made, "the name was used again: \(found)")
        // With a clip of something else put into it by hand, and without any of its own, it still is that project.
        expect(last("Lamps – Edit Tech", ["media-9", "media-2"]).first?.found == .made && last("Lamps – Edit Tech", ["media-9"]).first?.found == .made, "with other clips in it")

        // Two events with a project of the same name each. The files say which one is open.
        let far = try keep(2, event: "Day 2", media: ("media-7", "media-8"))
        reviews.made("Lamps – Edit Tech", in: far)
        expect(names(last("Lamps – Edit Tech")) == [second.lastPathComponent] && names(last("Lamps – Edit Tech", ["media-7"])) == [far.lastPathComponent], "in two events: \(last("Lamps – Edit Tech")) \(last("Lamps – Edit Tech", ["media-7"]))")
        expect(names(last("Lamps – Edit Tech", ["media-9"], home: EditHome(library: library, event: "Day 2"))) == [far.lastPathComponent], "without any of their clips the event does")
        // The library was renamed. The footage in it is the same.
        let elsewhere = EditHome(library: room.appendingPathComponent("Other.fcpbundle"), event: "Day 1:2")
        expect(names(last("Lamps – Edit Tech", home: elsewhere)) == [second.lastPathComponent] && last("Lamps – Edit Tech", home: elsewhere)[0].found == .made && last("Lamps, renamed", home: elsewhere).map(\.found) == [.clips, .clips], "in a library with another name: \(last("Lamps – Edit Tech", home: elsewhere))")
        expect(last("Lamps – Edit Tech", ["media-9"], home: elsewhere).isEmpty && last("Lamps", ["media-9"], home: elsewhere).isEmpty, "but not by the name of a project alone")
        // A copy of the library, worked on in both: the picks of the one that is open.
        try reviews.renew(first, for: { var it = made; it.home = elsewhere; return it }(), timeline: nil)
        reviews.made("Lamps – Edit Tech", in: first)
        expect(names(last("Lamps – Edit Tech", home: elsewhere)) == [first.lastPathComponent] && names(last("Lamps – Edit Tech")) == [second.lastPathComponent], "each library has its own: \(last("Lamps – Edit Tech", home: elsewhere)) \(last("Lamps – Edit Tech"))")
        try reviews.renew(first, for: made, timeline: nil)

        // Without such a project it goes by the clips, more than half of them, and then by the name of the raw project.
        expect(last("Lamps, renamed").map(\.found) == [.clips, .clips] && last("Lamps, renamed", ["media-1", "media-9", "media-5"]).isEmpty && last("Lamps, renamed", ["media-1", "media-9"]).isEmpty, "a project with another name: \(last("Lamps, renamed"))")
        expect(last("Lamps", ["media-5"]).map(\.found) == [.project, .project] && last("Lamps", ["media-5"], home: EditHome(library: library, event: "Day 3")).isEmpty, "other clips of the raw project: \(last("Lamps", ["media-5"]))")
        expect(last("Somebody else's", ["media-5"]).isEmpty, "none")

        // A project was made of the picks, and then they were changed for another one. The first project leads to them as they are in it, and
        // what became of them is there as well.
        clear()
        let picks = try keep(6, changed: 5, key: key)
        reviews.made("Lamps – Edit Tech", in: picks)
        expect(last("Lamps – Edit Tech").map(\.state) == [nil], "nothing was changed since")
        try touch(picks, 2)
        reviews.made("Lamps – Edit Tech 2", in: picks)
        found = last("Lamps – Edit Tech")
        expect(found.map(\.changes) == [1, 0] && found[0].state != nil && found[1].state == nil && found[0].folder == found[1].folder && found[0].id != found[1].id && found[0].date < found[1].date, "both versions: \(found)")
        expect(last("Lamps – Edit Tech 2").map(\.changes) == [0], "and the second project has the second one: \(last("Lamps – Edit Tech 2"))")
        let parted = try reviews.part(found[0], of: "Lamps – Edit Tech"), whole = try reviews.part(found[1], of: "Lamps – Edit Tech")
        expect(whole.path == picks.path && parted.path != picks.path && parted.lastPathComponent.hasPrefix((key ?? "?") + "-"), "the first one becomes a cut of its own: \(parted.lastPathComponent)")
        let (one, two) = (try reviews.open(parted), try reviews.open(picks))
        expect(one.review.changes == 1 && two.review.changes == 0, "and neither is lost: \(one.review.changes) \(two.review.changes)")
        expect(names(last("Lamps – Edit Tech")) == [parted.lastPathComponent] && last("Lamps – Edit Tech")[0].state == nil && names(last("Lamps – Edit Tech 2")) == [picks.lastPathComponent], "each project has its own: \(last("Lamps – Edit Tech"))")
        expect(last("Lamps", key: key).count == 2, "from the raw footage both are there")
        // One that was made as it was picked, and nobody had looked at it before. Then somebody came back to it from that project, changed
        // something and closed the window: they go on with that, for as long as it is not another project.
        let plain = try keep(4)
        reviews.made("Lamps – Edit Tech 3", in: plain)
        try reviews.renew(plain, for: { var it = made; it.project = "Lamps – Edit Tech 3"; return it }(), timeline: nil)
        try touch(plain, 1)
        found = last("Lamps – Edit Tech 3")
        expect(found.map(\.changes) == [1, 0] && found.map(\.isAhead) == [true, false] && found[0].state == nil && found[1].state != nil, "with the change, and as it was picked: \(found)")
        expect(EditDialog.describe(found[0]).hasPrefix("You changed the picks of this project on ") && EditDialog.named(found[1]).hasPrefix("As in this project, "), "in words: \(EditDialog.describe(found[0]))")
        let before = try reviews.part(found[1], of: "Lamps – Edit Tech 3"), untouched = try reviews.open(before)
        expect(untouched.changes == nil && untouched.review.changes == 0 && !untouched.isDamaged, "as it was picked")
        try reviews.save(untouched.review, in: before)
        found = last("Lamps – Edit Tech 3")
        expect(names(found) == [before, plain].map(\.lastPathComponent) && found.map(\.changes) == [0, 1] && found.allSatisfy { $0.state == nil && !$0.isAhead }, "both versions are this project's: \(found)")
        reviews.made("Lamps – Edit Tech 4", in: plain)
        expect(names(last("Lamps – Edit Tech 3")) == [before.lastPathComponent] && names(last("Lamps – Edit Tech 4")) == [plain.lastPathComponent], "until the change becomes another one: \(last("Lamps – Edit Tech 3"))")

        // They were changed from the raw footage, for another version. This project has them as it was made, and what was changed is there too.
        clear()
        let raw = try keep(6, key: key)
        reviews.made("Lamps – Edit Tech", in: raw)
        try reviews.renew(raw, for: made, timeline: nil)
        try touch(raw, 1)
        found = last("Lamps – Edit Tech")
        expect(found.map(\.changes) == [0, 1] && found[0].state != nil && !found.contains(where: \.isAhead) && last("Lamps", key: key).map(\.changes) == [1], "changed in another project: \(found)")
        let mine = try reviews.part(found[0], of: "Lamps – Edit Tech")
        expect(names(last("Lamps – Edit Tech")) == [mine.lastPathComponent] && Set(names(last("Lamps", key: key))) == [mine.lastPathComponent, raw.lastPathComponent], "each has its own from then on: \(last("Lamps – Edit Tech"))")

        // The project was given another name. Its clips lead to the picks, and to every version a project was made of, also when the first
        // name was used again.
        clear()
        let named = try keep(8, changed: 7)
        reviews.made("Lamps – Edit Tech", in: named)
        try touch(named, 5)
        reviews.made("Lamps – Edit Tech 2", in: named)
        var further = try reviews.open(named).review
        for row in [0, 1] { further.set([row], isOn: !further.isOn(row)) }
        try reviews.save(further, in: named, date: ago(4))
        found = last("The lamp, final")
        expect(found.map(\.found.word) == ["clips", "clips", "clips"] && found.map(\.changes) == [2, 0, 1] && found.map(\.made) == [nil, "Lamps – Edit Tech 2", "Lamps – Edit Tech"], "all three versions: \(found)")
        expect(EditDialog.named(found[1]).hasPrefix("As in “Lamps – Edit Tech 2”, "), "in words: \(EditDialog.named(found[1]))")
        let another = try keep(3)
        reviews.made("Lamps – Edit Tech", in: another)
        found = last("The lamp, final").filter { $0.folder.lastPathComponent == named.lastPathComponent }
        expect(found.map(\.changes) == [2, 0, 1] && found.last?.made == nil && EditDialog.named(found[2]).hasPrefix("As of ") && names(last("Lamps – Edit Tech")) == [another.lastPathComponent], "its name is another project's now: \(found)")
        let taken = try reviews.part(found[2], of: "The lamp, final")
        let known = try reviews.open(taken).review.changes
        expect(known == 1 && names(last("The lamp, final")).first == taken.lastPathComponent && last("The lamp, final")[0].found == .made, "chosen once, it is known: \(last("The lamp, final"))")

        // Two weeks begin with the same clip, and both have a project of the same name.
        clear()
        let weeks = [try keep(9, event: "Week 1", media: ("media-5", "media-6")), try keep(2, event: "Week 2", media: ("media-5", "media-7"))]
        for week in weeks { reviews.made("Lamps – Edit Tech", in: week) }
        for (index, media) in ["media-6", "media-7"].enumerated() {
            let home = EditHome(library: library, event: "Week \(index + 1)")
            expect(names(last("Lamps – Edit Tech", ["media-5", media], home: home)) == [weeks[index].lastPathComponent] && names(last("Lamps – Edit Tech", ["media-5"], home: home)) == [weeks[index].lastPathComponent], "week \(index + 1): \(last("Lamps – Edit Tech", ["media-5", media], home: home))")
        }

        // Its drive has another name today, and one of two cuts was opened since. Both are still there, under this name and under that. A copy
        // of the library that is there as well has its own.
        clear()
        let (cutOne, cutTwo) = (try keep(5, key: key), try keep(3, key: key)), today = EditHome(library: room.appendingPathComponent("T7 1/Home.fcpbundle"), event: "Day 1:2")
        try reviews.renew(cutOne, for: { var it = made; it.home = today; return it }(), timeline: nil)
        expect(names(last("Lamps", key: key)).count == 2 && names(last("Lamps", key: key, home: today)).count == 1, "before it has that name: \(last("Lamps", key: key, home: today))")
        try FileManager.default.createDirectory(at: today.library, withIntermediateDirectories: true)
        expect(names(last("Lamps", key: key)) == [cutTwo.lastPathComponent] && names(last("Lamps", key: key, home: today)) == [cutOne.lastPathComponent], "two copies of a library: \(last("Lamps", key: key))")
        try FileManager.default.removeItem(at: today.library)

        // Somebody has cut the finished project once more. What it was made of still comes first.
        clear()
        let source = try keep(5), cutAgain = try keep(1, key: key, project: "Lamps – Edit Tech")
        reviews.made("Lamps – Edit Tech", in: source)
        found = last("Lamps – Edit Tech", key: key)
        expect(names(found) == [source, cutAgain].map(\.lastPathComponent) && found.map(\.found.word) == ["made", "footage"], "a cut of a cut: \(found)")
        expect(EditDialog.named(found[1], isCut: true).hasSuffix(", a cut of this cut"), "in words: \(EditDialog.named(found[1], isCut: true))")

        // A window that closes by itself is not opened a third time. One that closes as it should is as good as any.
        clear()
        let shaky = try keep(1, key: key)
        for (byItself, isStuck) in [(true, false), (true, true), (true, true), (false, false), (true, false)] {
            reviews.closed(shaky, byItself: byItself)
            expect(last("Lamps", key: key).map(\.isStuck) == [isStuck], "closed \(byItself ? "by itself" : "as it should")")
        }
        reviews.closed(shaky, byItself: true)
        reviews.made("Lamps – Edit Tech", in: shaky)
        expect(last("Lamps", key: key).map(\.isStuck) == [false], "with a project made of it, it is tried again")

        // The footage was moved. Final Cut knows where it is, also of a clip that is not in the project any more.
        clear()
        let moved = try keep(4), place = room.appendingPathComponent("Moved"), now = [place.appendingPathComponent("one.wav"), place.appendingPathComponent("two.wav")]
        var part = made
        (part.project, part.name, part.home.event, part.options.opens, part.options.captions) = ("Lamps – Edit Tech", "Lamps – Edit Tech 2", "Day 2", moved, true)
        (part.shoot.recordings, part.files) = ([made.shoot.recordings[1]], [now[1]])
        try reviews.renew(moved, for: part, timeline: nil) { $0.identifier == "media-1" ? now[0] : nil }
        var cut = try reviews.open(moved)
        expect(cut.job.files == now, "where the files are now: \(cut.job.files)")
        expect(cut.job.project == "Lamps" && cut.job.name == "Lamps – Edit Tech 2" && cut.job.home.event == "Day 2" && cut.job.options.captions && cut.job.options.opens == nil && cut.job.shoot.recordings.count == 2, "and what else is new: \(cut.job.name) \(cut.job.home.event)")
        expect(last("Lamps", ["media-5"], home: EditHome(library: library, event: "Day 2")).map(\.found) == [.project], "it is found where the project is now")
        try reviews.renew(moved, for: part, timeline: nil)
        cut = try reviews.open(moved)
        expect(cut.job.files == now, "nobody knows better: \(cut.job.files)")
    }

    /// Picks that are opened from the project that was made of them, and what is said when something else is going on.
    @MainActor static func again() async throws {
        let timeline = try open(), helper = Helper(), clips = StandIn.clips
        defer { try? timeline.close() }
        helper.service.newReview = { place, ends in windows.append(Window(place, ends)); return windows.last }
        try installTitle()
        begin()
        let first = await picks(helper)
        first.ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        await comes("the project: \(Notice.said)") { has("is ready") }

        // Now it is open. Its clips are pieces of the footage, one of them is switched off.
        func finished() {
            begin()
            try? store(event.appendingPathComponent("Lamps – Edit Tech"))
            StandIn.project = "Lamps – Edit Tech"
            let pieces: [(file: Int, from: Double, seconds: Double, isOn: Bool)] = [(0, 5.8, 4.4, true), (1, 0.8, 3.4, true), (1, 7.8, 4.4, false), (1, 21.8, 3.4, true)]
            StandIn.clips = pieces.enumerated().map { index, piece in
                var clip = clips[piece.file]
                (clip.id, clip.sourceStart, clip.frames, clip.enabled) = ("piece-\(index)", piece.from, Int(piece.seconds * 30), piece.isOn)
                return clip
            }
            StandIn.layOut()
        }
        func spot(_ window: Window) -> String { window.spot.map { "\($0.media) \(String(format: "%.1f", $0.second))" } ?? "none" }
        func line(_ window: Window) -> String { (try? EditReviews().open(window.place).review).flatMap { review in window.spot.flatMap(review.row).map { review.words($0) } } ?? "none" }

        // Nothing is selected: the window comes up at the line under the playhead. The third clip begins at 7.8 s and is out of the way.
        finished()
        StandIn.playhead = "00:00:05:15"
        var window = await picks(helper, opening: 0)
        expect(subjects.last?.picks.first?.found == .made && window.place.path == first.place.path && spot(window) == "media-2 1.9" && line(window) == "The price is forty dollars.", "at the playhead: \(spot(window)), \(line(window))")
        window.ends(.later)
        // A clip is selected: at that one, wherever the playhead is.
        finished()
        (StandIn.playhead, StandIn.selection) = ("00:00:05:15", (["piece-3"], board))
        window = await picks(helper, opening: 0)
        expect(spot(window) == "media-2 22.2" && line(window) == "That is it, see you next time.", "at a clip: \(spot(window)), \(line(window))")
        window.ends(.later)
        // One that is switched off. There is nothing to cut in it, and somebody who clicks it wants that line back.
        finished()
        StandIn.selection = (["piece-2"], board)
        window = await picks(helper, opening: 0)
        expect(subjects.last.map { $0.isWhole && $0.clips == 2 } == true && spot(window) == "media-2 8.2" && line(window) == "I would not buy it again, honestly.", "at a line that went: \(spot(window)), \(line(window))")
        window.ends(.later)
        // In any other project there is only something to say about it.
        finished()
        (StandIn.project, StandIn.selection) = ("Lamps, by hand", (["piece-2"], board))
        helper.edit()
        await comes("nothing to cut: \(Notice.said)") { has("There is nothing to cut in the selection, only 1 clip that is switched off.") }
        // The project was given another name. Its clips are known, and the window comes up at the line all the same.
        finished()
        (StandIn.project, StandIn.playhead) = ("The lamp, final", "00:00:05:15")
        window = await picks(helper, opening: 0)
        expect(subjects.last?.picks.first?.found == .clips && spot(window) == "media-2 1.9", "under another name: \(spot(window))")
        window.ends(.later)
        // A clip was put into it whose file is gone since, or a bad take was thrown away. A new cut would need the file. The picks do not.
        for (name, isFinished) in [("Lamps – Edit Tech", true), ("Lamps", false)] {
            finished()
            if !isFinished { (StandIn.project, StandIn.clips) = (name, clips); StandIn.layOut() }
            let bad = files()[0], bin = room.appendingPathComponent("Bin.wav")
            try FileManager.default.moveItem(at: bad, to: bin)
            window = await picks(helper, opening: 0)
            expect(subjects.last?.missing == "the file of IMG_1" && window.place.path == first.place.path && window.shown == 1, "without a file in “\(name)”: \(String(describing: subjects.last?.missing))")
            let known = try EditReviews().open(window.place).job.files
            expect(known.map(\.path) == files().map(\.path), "where it was stays known: \(known)")
            window.ends(.later)
            try FileManager.default.moveItem(at: bin, to: bad)
        }
        // The raw clips are no such project: the window comes up at its beginning.
        begin()
        (StandIn.project, StandIn.clips, StandIn.playhead) = ("Lamps", clips, "00:00:05:15")
        window = await picks(helper, opening: 0)
        expect(window.shown == 1 && window.spot == nil, "from the raw footage: \(spot(window))")

        // Nobody is at the Mac when the window goes by itself. The message about it waits.
        idle = 100
        window.ends(.lost(atOnce: true))
        await comes("the window is gone: \(Notice.said)") { has("The window with the picks closed by itself.") }
        await sleep(0.7)
        expect(!Notice.passing, "it waits for somebody: \(Notice.said)")
        idle = 1
        await comes("somebody is back: \(Notice.said)", within: 3) { Notice.passing }

        // The picks are there while a balance is at work. Whoever asks how far the edit is hears that, and not that somebody still reads.
        begin()
        chosen?.review = true
        put("0.6", "thinks")
        CaptionWorkflow.work = { await sleep(2.5); return "Added late" }
        let before = windows.count
        helper.edit()
        await comes("it runs: \(Notice.said)") { has("Claude is reading") }
        helper.caption()
        await sleep(1.5)
        helper.edit()
        expect(Notice.said.last == "Edit Tech: the picks are ready. Their window opens as soon as the other command has finished… Choose Editing Assistant once more to stop it." && windows.count == before, "asked meanwhile: \(Notice.said)")
        await comes("and then it is there: \(Notice.said)") { windows.count > before && Notice.said.last?.contains("picked. Look it over") == true }
        CaptionWorkflow.work = { "Added" }

        // Everything of a clip is out, and its file is gone. The project does without what is switched off of it, and its report opens to
        // say so, though somebody has been through every line.
        window = windows.last ?? window
        try window.change { review in review.set(review.rows.indices.filter { review.rows[$0].recording == 0 }, isOn: false) }
        let gone = files()[0], aside = room.appendingPathComponent("Aside.wav")
        try FileManager.default.moveItem(at: gone, to: aside)
        Notice.said = []
        window.ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        await comes("without a file nobody needs: \(Notice.said)") { has("is ready") }
        expect(!projects().isEmpty && reports == 0 && !report().contains("is not in the timeline"), "nothing of it was to be there: \(report().prefix(700))")
        // With what goes left in the timeline.
        begin()
        try FileManager.default.moveItem(at: aside, to: gone)
        chosen?.leaveCuts = true
        window = await picks(helper, opening: 0)
        try FileManager.default.moveItem(at: gone, to: aside)
        window.ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        await comes("and without what is switched off of it: \(Notice.said)") { has("is ready") }
        let document = (try? FileManager.default.contentsOfDirectory(at: EditReport.folder, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "fcpxml" }.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        expect(reports == 1 && report().contains("What went of IMG_1 is not in the timeline, because its file is not there any more.") && document.contains("lamp-2.wav") && !document.contains("lamp-1.wav"), "it says so: \(reports) \(report().prefix(900))")
        // One that is needed is missed.
        begin()
        try FileManager.default.moveItem(at: aside, to: gone)
        window = await picks(helper, opening: 0)
        try window.change { $0.startOver() }
        try FileManager.default.moveItem(at: gone, to: aside)
        window.ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        await comes("a file that is needed: \(Notice.said)") { has("but the file of IMG_1 could not be found. Connect the drive, then open the project file in Movies › AI Edits.") }
        expect(reports == 1 && projects().isEmpty, "and its report opens: \(reports)")
        try FileManager.default.moveItem(at: aside, to: gone)
        // They connect the drive and open the project file by hand. That project leads to its picks like any other.
        let byHand = window.place.path
        finished()
        StandIn.playhead = "00:00:05:15"
        window = await picks(helper, opening: 0)
        expect(subjects.last?.picks.first?.found == .made && window.place.path == byHand && spot(window) == "media-2 1.9", "a project that was opened by hand: \(String(describing: subjects.last?.picks.first))")
        window.ends(.later)
        (StandIn.project, StandIn.clips, StandIn.playhead) = ("Lamps", clips, nil)
        StandIn.layOut()

        // Make Project is pressed while a caption is at work. The window is gone, so something else has to say that it was understood.
        begin()
        window = await picks(helper, opening: 0)
        CaptionWorkflow.work = { await sleep(1.2); return "Added late" }
        helper.caption()
        Notice.said = []
        window.ends(.make(leaveCuts: chosen?.leaveCuts ?? false))
        expect(Notice.said.last == "The project is being made. It goes to Final Cut as soon as the other command has finished.", "at once: \(Notice.said)")
        await comes("and it is made: \(Notice.said)") { has("is ready") }
        CaptionWorkflow.work = { "Added" }

        // The window closes by itself, and again when it is opened once more. The next time there is a project without it, with everything
        // that was changed.
        begin()
        window = await picks(helper, opening: 0)
        try window.change { review in
            review.startOver()
            review.set(review.rows.indices.filter { review.words($0).hasPrefix("It has three") }, isOn: false)
        }
        var count = windows.count
        window.ends(.lost(atOnce: false))
        expect(windows.count == count + 1, "opened once more")
        count = windows.count
        windows[count - 1].ends(.lost(atOnce: false))
        await comes("and closed again: \(Notice.said)") { has("The window with the picks closed by itself. Your picks are kept.") }
        begin()
        opens = 0
        helper.edit()
        await comes("without the window: \(Notice.said)") { has("is ready") }
        expect(subjects.last?.picks.first?.isStuck == true && windows.count == count && projects().count == 1 && report().contains("looked over by you: 1 change."), "the project has the changes: \(projects()) \(report().prefix(300))")
        begin()
        window = await picks(helper, opening: 0)
        expect(windows.count == count + 1 && subjects.last?.picks.first?.isStuck == false, "and then it is tried again")
        window.ends(.later)
    }

    // MARK: Around the edits

    /// What is said about an edit elsewhere: when no timeline is open, at the end of the installation, and to somebody who asks for a
    /// picture of one of the windows from the command line.
    @MainActor static func words() async throws {
        // Final Cut's side of the helper asks for a click in the timeline. Before an edit that would leave out every clip but one.
        for (file, said, wanted) in [("FinalCut", "Open a project and click in its timeline.", "Open a project with your footage, then try again."), ("FinalCut", "”. Click in the timeline and try again.", "”. Select the clips in the timeline and try again."),
                                     ("MixDriver", "Final Cut would not copy the timeline. Click in the timeline and try again.", "Final Cut would not copy the timeline. Select the clips in the timeline and try again."),
                                     ("MixDriver", "The open project changed, so the run stopped. Changes made so far are kept.", "The open project changed, so the run stopped. Nothing was changed."), ("FinalCut", "Final Cut Pro is not open.", "Final Cut Pro is not open.")] {
            let source = try String(contentsOf: URL(fileURLWithPath: "Helper/Sources/\(file).swift"), encoding: .utf8)
            expect(source.contains(said + "\")") && AIEdit.adapted(said) == wanted, "\(file).swift says “\(said)”, and before an edit it is “\(AIEdit.adapted(said))”")
        }

        // The installer ends with a list of what is in the menu. The captions have a sentence of their own there.
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: "Helper/Info.plist")), format: nil) as? [String: Any]
        let services = info?["NSServices"] as? [[String: Any]] ?? []
        func title(_ service: [String: Any]) -> String { (service["NSMenuItem"] as? [String: String])?["default"] ?? "" }
        let menu = services.filter { $0["NSMessage"] as? String != "quoteCaptions" }.map(title)
        let installer = try String(contentsOf: URL(fileURLWithPath: "Install.command"), encoding: .utf8)
        expect(menu.count > 5 && menu.allSatisfy { installer.contains("\nprint '  \($0) ") }, "the installer does not name \(menu.filter { !installer.contains("\nprint '  \($0) ") })")
        // There is one entry for every kind of edit, and it names none, so that it asks.
        let edits = services.filter { $0["NSMessage"] as? String == "aiEdit" }
        expect(edits.map(title) == ["Editing Assistant"] && EditStyle.command == "Editing Assistant" && edits.allSatisfy { $0["NSPortName"] as? String == "FCPToolkit" && ($0["NSUserData"] as? String).flatMap(EditStyle.init) == nil }, "the entry for edits: \(edits)")
        expect(Set(services.map(title)).count == services.count && !services.contains { service in EditStyle.allCases.contains { title(service).contains($0.title) } }, "in the menu are \(services.map(title))")
        // Nobody is told to choose something that is not in the menu.
        for place in try ["Helper/Sources", "Tools"].flatMap({ folder in try FileManager.default.contentsOfDirectory(atPath: folder).map { "\(folder)/\($0)" } }) + ["Install.command", "README.md"] {
            guard let text = try? String(contentsOf: URL(fileURLWithPath: place), encoding: .utf8) else { continue }
            let old = text.range(of: #"([Cc]hoose|Services →) \**(Edit Tech|Edit Vlog|\\\([\w.!?]*title\))"#, options: .regularExpression).map { String(text[$0]) }
            expect(old == nil, "\(place) says “\(old ?? "")”")
        }

        // What an edit heard goes after a month, whatever the helper is started for.
        let heard = EditListener.cache, ages = ["new.json": 20.0, "old.json": 40]
        try FileManager.default.createDirectory(at: heard, withIntermediateDirectories: true)
        for (name, days) in ages {
            try Data("{}".utf8).write(to: heard.appendingPathComponent(name))
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: heard.appendingPathComponent(name).path)
        }

        // A picture of a window, or how the helper is: the answer is in the file that was named for it, and nothing is on the screen.
        let given = CommandLine.arguments
        for (flag, answer) in [("--ask-edit", "Saved a picture of the window."), ("--ask-edit-tech", "Saved a picture of the window."), ("--ask-edit-vlog", "Saved a picture of the window."), ("--customize-captions", "Saved a picture of the window."),
                               ("--ask", "Saved a picture of the screen."), ("--ask-echo", "Saved a picture of the screen."), ("--check", "FCP Toolkit ")] {
            let picture = room.appendingPathComponent("picture\(flag).png"), status = room.appendingPathComponent("status\(flag).txt")
            (Notice.said, Host.quits) = ([], 0)
            CommandLine.arguments = [given[0], "--status", status.path, flag, picture.path]
            let service = CaptionService()
            service.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            let told = (try? String(contentsOf: status, encoding: .utf8)) ?? "nothing"
            expect(told.hasPrefix(answer) && Notice.said.isEmpty && (flag == "--check" || NSImage(contentsOf: picture) != nil), "\(flag) says \(told), and on the screen \(Notice.said)")
            await comes("\(flag): the helper stays", within: 5) { Host.quits == 1 }
        }
        CommandLine.arguments = given
        await comes("what was heard forty days ago is still there", within: 5) { !FileManager.default.fileExists(atPath: heard.appendingPathComponent("old.json").path) }
        expect(FileManager.default.fileExists(atPath: heard.appendingPathComponent("new.json").path), "and what was heard twenty days ago is not")
    }

    @MainActor static func main() async throws {
        guard NSHomeDirectory().hasPrefix("/tmp") || NSHomeDirectory().hasPrefix("/private/tmp") else { print("Set HOME and CFFIXED_USER_HOME to a folder in /tmp first."); exit(2) }
        let parts: [(name: String, check: @MainActor () async throws -> Void)] = [
            ("edits", edits), ("troubles", troubles), ("listening", listening), ("manners", manners), ("libraries", libraries), ("mistakes", mistakes), ("handing", handing), ("commands", commands), ("question", question), ("back", back), ("errands", errands), ("overlap", overlap), ("slowly", slowly), ("endings", endings), ("leaving", leaving), ("words", words), ("reviews", reviews),
            ("anyway", reviewsAnyway), ("keeping", keeping), ("again", again),
        ]
        // The rules of the styles are read from beside the program, as from the app.
        for name in ["edit-tech.md", "edit-vlog.md", "edit-model.json"] {
            let place = Bundle.main.bundleURL.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: place.path) { try Data(contentsOf: URL(fileURLWithPath: "Helper/Resources/\(name)")).write(to: place) }
        }
        guard let only = CommandLine.arguments.dropFirst().first else {
            let runs = try parts.map { part in
                let run = Process(), home = NSHomeDirectory() + "/" + part.name
                try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
                run.executableURL = Bundle.main.executableURL
                run.arguments = [part.name]
                run.environment = ProcessInfo.processInfo.environment.merging(["HOME": home, "CFFIXED_USER_HOME": home]) { $1 }
                try run.run()
                return run
            }
            for run in runs { run.waitUntilExit() }
            let failed = zip(parts, runs).filter { $1.terminationStatus != 0 || !FileManager.default.fileExists(atPath: "\(NSHomeDirectory())/\($0.name)/done") }.map(\.0.name)
            print(failed.isEmpty ? "All checks of whole edits passed." : "Checks of whole edits failed: \(failed.joined(separator: ", ")).")
            exit(failed.isEmpty ? 0 : 1)
        }
        guard let part = parts.first(where: { $0.name == only }) else { print("There is no part called \(only)."); exit(2) }
        let host = Host()
        NSApplication.shared.delegate = host
        try? FileManager.default.removeItem(at: room)
        try make(library: library, called: "library-1")
        for folder in [event, event.appendingPathComponent("Lamps")] { try store(folder) }
        try FileManager.default.createDirectory(at: event.appendingPathComponent("Original Media"), withIntermediateDirectories: true)
        for (index, lines) in footage.enumerated() {
            try write(lines, to: event.appendingPathComponent("Original Media/lamp-\(index + 1).wav"))
            remember(hearing(lines), "media-\(index + 1)", files()[index])
        }
        try writeTools()
        // Where sound is put down for the recognizers is cleared of old files now and then. Not on the Mac this runs on.
        Transcriber.folder = room
        // What the helper says goes into its settings as well, and macOS keeps those of a program like this one in the real home
        // folder, whatever HOME says. Here nothing is written there.
        if let write = class_getInstanceMethod(UserDefaults.self, NSSelectorFromString("setObject:forKey:")) {
            let nothing: @convention(block) (AnyObject, AnyObject?, NSString) -> Void = { _, value, name in
                // Only what a question found missing of a tool is there for the next window, for as long as this runs.
                guard name.hasPrefix("edit.lack.") else { return }
                var kept = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
                kept[name as String] = value
                UserDefaults.standard.setVolatileDomain(kept, forName: UserDefaults.argumentDomain)
            }
            method_setImplementation(write, imp_implementationWithBlock(nothing))
        }
        UserDefaults.standard.register(defaults: ["claudeTool": desk.appendingPathComponent("claude").path, "codexTool": desk.appendingPathComponent("codex").path, "openReport": false])
        do { try await part.check() } catch { expect(false, "\(only) ended early: \(error.localizedDescription)") }
        // A tool that is asked whether it is signed in may answer, also when the edit was stopped meanwhile. After that nothing is left.
        await comes("left behind: \(leftovers())", within: 8) { leftovers().isEmpty }
        pasteboard.releaseGlobally()
        board.releaseGlobally()
        // One that was ended in the middle of its checks can have a status of 0 as well.
        try Data().write(to: URL(fileURLWithPath: NSHomeDirectory() + "/done"))
        print(failures == 0 ? "All checks of \(only) passed." : "\(failures) checks of \(only) failed.")
        exit(failures == 0 ? 0 : 1)
    }
}

extension EditOptions {
    func with(_ change: (inout Self) -> Void) -> Self { var other = self; change(&other); return other }
}
