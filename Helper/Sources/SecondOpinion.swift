import Foundation

/// A second recognizer for captions: Whisper, through whisper.cpp, when that and a model are on the Mac.
///
/// The user asked for it on 2026-12-19, first as an accuracy mode beside the standard command and then, having tried
/// it, as the only way: "accuracy mode should be the default. get rid of normal mode." Measured on 96 of their own
/// corrected captions (AGENTS.md, "Captions"): Apple's recognizer and Whisper are about as good as each other on fast
/// banter, but they fail on different clips, and on clear talk Whisper is plainly better. Whisper hears the clip by
/// itself, so what it returns starts and ends on the clip's own words.
enum SecondOpinion {
    /// Apple's words are kept only when its mean confidence for the clip lies from `unsure` up to `sure`: 0.6 and 0.8
    /// unless the `whisperBelow` and `whisperAbove` settings say otherwise. A `whisperBelow` of 2 sends every clip
    /// to Whisper.
    ///
    /// Why a band and not one threshold: on short clips of fast banter, Apple at 0.6 to 0.8 was right far more often
    /// than Whisper (15 % of words wrong against 30 %), under 0.6 it was the other way round (63 % against 40 %),
    /// and above 0.8 they were level. On long clips of clear talk to camera, where Apple is always above 0.8, Whisper
    /// was plainly the better of the two: Apple heard "this porn actually works both ways" for "this port".
    static var unsure: Double {
        let set = UserDefaults.standard.double(forKey: "whisperBelow")
        return set > 0 ? set : 0.6
    }
    static var sure: Double {
        let set = UserDefaults.standard.double(forKey: "whisperAbove")
        return set > 0 ? set : 0.8
    }

    /// whisper.cpp's command-line tool: the `whisperTool` setting, else the one inside the helper's own app, else
    /// where Homebrew puts it. The release carries its own, so that nothing has to be installed beside it.
    static var tool: URL? {
        let set = UserDefaults.standard.string(forKey: "whisperTool").map { [$0] } ?? []
        let own = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whisper-cli").path
        return (set + [own, "/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// What there is of Whisper on this Mac, in a line. For `--check` and the installer.
    static var state: String {
        guard let tool else { return "Whisper: not in this build." }
        let ours = tool.path.hasPrefix(Bundle.main.bundleURL.path)
        guard let model else { return "Whisper: built in, but its speech model is not here. Run Install.command of the latest release to fetch it: https://github.com/channelramble/FCP-TOOLKIT/releases/latest" }
        if UserDefaults.standard.object(forKey: "whisper") != nil, !UserDefaults.standard.bool(forKey: "whisper") { return "Whisper: switched off (the whisper setting)." }
        return "Whisper: ready (\(ours ? "built in" : tool.path), \(model.lastPathComponent))."
    }

    /// The folder the helper looks for models in.
    static var models: URL {
        Toolkit.support.appendingPathComponent("models", isDirectory: true)
    }

    /// The model to use: the `whisperModel` setting, else the best of what is in the models folder. The quantized
    /// large model measured a little better than the turbo one, and the full-size one no better than the quantized.
    static var model: URL? {
        if let set = UserDefaults.standard.string(forKey: "whisperModel"), FileManager.default.fileExists(atPath: set) { return URL(fileURLWithPath: set) }
        for name in ["ggml-large-v3-q5_0.bin", "ggml-large-v3.bin", "ggml-large-v3-turbo-q5_0.bin", "ggml-large-v3-turbo.bin"] {
            let file = models.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        let others = (try? FileManager.default.contentsOfDirectory(at: models, includingPropertiesForKeys: nil))?.filter { $0.lastPathComponent.hasPrefix("ggml-") && $0.pathExtension == "bin" }
        return others?.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    /// Whether there is a second opinion to be had: the tool and a model are here, and it has not been switched off
    /// (`defaults write … whisper -bool false`).
    static var available: Bool {
        if UserDefaults.standard.object(forKey: "whisper") != nil, !UserDefaults.standard.bool(forKey: "whisper") { return false }
        return tool != nil && model != nil
    }

    /// Whether Whisper is asked in a language. Not in Japanese and Chinese: it writes them without spaces, so all it heard
    /// counted as one word and became one caption over the whole clip. Apple's words stand there, as before 3.2.
    static func hears(_ language: String) -> Bool { !["ja", "zh", "yue"].contains(code(for: language)) }

    /// Whether Whisper's hearing of a clip is to be used: when Apple heard nothing, or its confidence is outside the
    /// band in which its own words are the better ones.
    static func needed(_ words: [SpokenWord]) -> Bool {
        guard !words.isEmpty else { return true }
        let mean = words.map(\.confidence).reduce(0, +) / Double(words.count)
        return mean < unsure || mean >= sure
    }

    /// The words in Whisper's JSON output, in order, without its remarks on what is not speech ("[BLANK_AUDIO]",
    /// "(laughs)", "*sighs*").
    static func parse(_ json: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let segments = object["transcription"] as? [[String: Any]] else { return [] }
        return words(in: segments.compactMap { $0["text"] as? String }.joined(separator: " "))
    }

    /// The words in what Whisper wrote, without its remarks on what is not speech.
    static func words(in written: String) -> [String] {
        var text = written
        // A starred remark stands by itself ("*sighs*"). Stars inside a word are a word with letters starred out.
        for pattern in [#"\[[^\]]*\]"#, #"\([^)]*\)"#, #"(?<!\S)\*[^*\s][^*]*\*(?!\S)"#, "♪[^♪]*♪", "♪"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
            .filter { word in word.contains { $0.isLetter || $0.isNumber } }
    }

    /// What Whisper says when there is nothing to hear. Believed only when Apple's recognizer heard something too.
    static let phantoms: Set<String> = ["thank you", "thanks for watching", "thank you for watching", "you", "bye", "thank you very much", "so", "okay"]
    /// In other languages it signs for the subtitles it learned from, or thanks for watching: "Untertitel der Amara.org-Community".
    /// These wordings change, so a part of the line gives it away.
    static let credits = ["amara org", "untertitel", "vielen dank", "sous titr", "merci d'avoir regardé", "subtítulos", "sottotitoli", "legendas pela"]

    /// Whether this is what Whisper says when there is nothing to hear.
    static func isPhantom(_ texts: [String]) -> Bool {
        let written = texts.joined(separator: " ").lowercased().replacingOccurrences(of: "’", with: "'")
        let line = written.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")
        return phantoms.contains(line) || credits.contains { line.contains($0) }
    }

    /// Gives words times: spread over a stretch in proportion to their length. Whisper's own word times are not
    /// good enough to place captions by, and the clip is short.
    static func spread(_ texts: [String], from start: Double, to end: Double) -> [SpokenWord] {
        let total = texts.reduce(0) { $0 + $1.count + 1 }
        guard total > 0, end > start else { return [] }
        var out = [SpokenWord](), at = start
        for (index, text) in texts.enumerated() {
            let length = (end - start) * Double(text.count + 1) / Double(total)
            out.append(SpokenWord(text: (index == 0 ? "" : " ") + text, start: at, end: at + length, confidence: 1))
            at += length
        }
        return out
    }

    /// Gives Whisper's words the times of Apple's. The two hear mostly the same words, and Apple times each one:
    /// a word both heard takes Apple's time for it, and the words between two such share the time between them by
    /// their length. Words before the first one in common start at the clip's start, words after the last run to its
    /// end. Every word ends up inside the clip: one that ran past its end would be dropped from the caption.
    static func timed(_ texts: [String], beside heard: [SpokenWord], from start: Double, to end: Double) -> [SpokenWord] {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        guard !texts.isEmpty, end > start else { return [] }
        let theirs = heard.filter { !plain($0.text).isEmpty }
        // The longest run of words in common, in order.
        let a = texts.map(plain), b = theirs.map { plain($0.text) }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var match = [Int: Int]()
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { match[i] = j; i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
        }
        guard !match.isEmpty else { return spread(texts, from: start, to: end) }
        func inside(_ time: Double) -> Double { min(end, max(start, time)) }
        var times = [(start: Double, end: Double)]()
        var index = 0, clock = start
        while index < texts.count {
            if let other = match[index] {
                let from = max(clock, inside(theirs[other].start))
                let to = max(from, inside(theirs[other].end))
                times.append((from, to))
                clock = to
                index += 1
            } else {
                // A run of words Apple did not hear the same: the time up to the next word in common, or to the clip's end.
                var run = index
                while run < texts.count, match[run] == nil { run += 1 }
                let until = run < texts.count ? max(clock, inside(theirs[match[run]!].start)) : end
                // Where Apple heard something else in that place, only written differently ("Okay" for "Ok"), the words sound
                // when that did. Until 3.4.2 they took all the time since the last word in common, a pause included, and
                // their caption came up seconds early.
                var from = clock, to = until
                let near = (index > 0 ? match[index - 1]! + 1 : 0)..<(run < texts.count ? match[run]! : theirs.count)
                if let first = near.first, let last = near.last {
                    from = min(until, max(clock, inside(theirs[first].start)))
                    to = max(from, min(until, inside(theirs[last].end)))
                    // Not in less time than it takes to say them, where there is room: Apple may have made out one short word of many.
                    let least = 0.06 * Double(texts[index..<run].reduce(0) { $0 + $1.count + 1 })
                    to = max(to, min(until, from + least))
                    from = min(from, max(clock, to - least))
                }
                for word in spread(Array(texts[index..<run]), from: from, to: max(to, from + 0.001)) { times.append((word.start, word.end)) }
                clock = until
                index = run
            }
        }
        // Every word gets a little time of its own, and then the whole is pressed back inside the clip if that pushed
        // the last words past its end.
        let least = min(0.06, (end - start) / Double(texts.count))
        var floor = start
        for index in times.indices {
            let from = max(times[index].start, floor)
            let to = max(times[index].end, from + least)
            times[index] = (from, to)
            floor = to
        }
        if let last = times.last, last.end > end, last.end > start {
            let scale = (end - start) / (last.end - start)
            times = times.map { (start + ($0.start - start) * scale, start + ($0.end - start) * scale) }
        }
        return texts.indices.map { SpokenWord(text: ($0 == 0 ? "" : " ") + texts[$0], start: times[$0].start, end: times[$0].end, confidence: 1) }
    }

    /// The language as Whisper names it: "en" for "en-US", "yue" for "yue-CN".
    static func code(for language: String) -> String {
        Locale(identifier: language).language.languageCode?.identifier.lowercased() ?? String(language.prefix(2)).lowercased()
    }

    /// Runs the tool on a 16 kHz sound file and returns the words it heard. Throws when the tool fails or takes too long.
    static func hear(_ sound: URL, language: String, within seconds: Double = 40) async throws -> [String] {
        guard let tool, let model else { throw CaptionError("Whisper is not installed.") }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-toolkit-\(UUID().uuidString)")
        let output = base.appendingPathExtension("json")
        defer { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        process.executableURL = tool
        process.arguments = ["-m", model.path, "-f", sound.path, "-l", code(for: language), "-np", "-nt", "-oj", "-of", base.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        nonisolated(unsafe) let running = process
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            running.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try running.run() } catch { running.terminationHandler = nil; continuation.resume(throwing: error); return }
            // The caption does not wait for the tool any longer than this. Do not leave it running past that.
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if running.isRunning { running.terminate() } }
        }
        guard status == 0, let json = try? Data(contentsOf: output) else { throw CaptionError("Whisper did not finish (status \(status)).") }
        return parse(json)
    }

    /// Where to cut a clip for Whisper, which hears sound in windows of 30 seconds.
    ///
    /// Given a longer clip whole, it takes window after window and loses what is said across the border of two. Measured on
    /// 2026-12-22 with the model the helper ships, on 194 seconds of clear talk whose words were known: a phrase was gone at
    /// three of the six borders ("the short answer is", "you would never know"), and none when it got the same talk in
    /// pieces. The two take equally long. Asking it for time marks, so that it can carry on where a sentence began, is
    /// no way out: this model then drops all punctuation and made up three sentences nobody had said.
    ///
    /// Each piece ends in a pause between Apple's words, the last good one before the limit, or else the longest there is.
    static func pieces(_ heard: [SpokenWord], from start: Double, to end: Double, longest: Double = 28) -> [(start: Double, end: Double)] {
        var out = [(start: Double, end: Double)](), at = start
        while end - at > longest {
            // What is left for the last piece must not be a scrap: Whisper needs a few words to go by.
            let limit = min(at + longest, end - longest / 4)
            var best = (quiet: -1, cut: limit), last = at
            for (from, to) in heard.map({ ($0.start, $0.end) }) + [(end, end)] where to > at {
                // With no pause in reach the cut goes between two words that touch, and never through one.
                if from >= last {
                    let cut = min((last + from) / 2, limit)
                    // The silence around the cut, in twentieths of a second. More than 0.6 s is no better than 0.6 s.
                    let quiet = Int((20 * min(0.6, 2 * min(cut - last, from - cut))).rounded())
                    if cut >= at + longest / 2, quiet >= best.quiet { best = (quiet, cut) }
                }
                last = max(last, to)
                if last >= limit { break }
            }
            out.append((at, best.cut))
            at = best.cut
        }
        return out + [(at, end)]
    }

    /// The clip's words by Whisper, when they are the ones to use (`needed`) and Whisper has something to offer.
    /// Nil otherwise: then the words stay as they are. The words come back with Apple's times (`timed`).
    ///
    /// Everything Whisper does shares one deadline: loading the model, the server's answer, and the tool in its place. Until
    /// 3.4.2 each had a time of its own. On a long clip or a slow Mac they added up to more than the caption had, and it was
    /// given up on with Apple's words long ready. A long clip is heard in pieces (`pieces`), and one that Whisper does not get
    /// to in time, or fails on, keeps Apple's words.
    static func words(beside heard: [SpokenWord], media: URL, from start: Double, to end: Double, language: String, until deadline: Date = Date().addingTimeInterval(110), alternate: Bool = false) async -> [SpokenWord]? {
        guard available, hears(language), alternate || needed(heard), end > start else { return nil }
        var words = [SpokenWord](), used = false
        for piece in pieces(heard, from: start, to: end) {
            // The cuts lie in pauses, so a word is on one side or the other. Words timed a little outside the clip count too.
            let theirs = heard.filter { word in
                let middle = (word.start + word.end) / 2
                return (piece.start == start || middle >= piece.start) && (piece.end == end || middle < piece.end)
            }
            let texts = await self.texts(in: media, from: piece.start, to: piece.end, language: language, until: deadline)
            if Task.isCancelled { return nil }
            if texts.isEmpty || (theirs.isEmpty && isPhantom(texts)) { words += theirs; continue }
            words += timed(texts, beside: theirs, from: piece.start, to: piece.end)
            used = true
        }
        return used ? words : nil
    }

    /// What Whisper hears in one stretch of a file. Empty when it hears nothing, fails, or cannot answer in time.
    private static func texts(in media: URL, from start: Double, to end: Double, language: String, until deadline: Date) async -> [String] {
        func left() -> Double { deadline.timeIntervalSinceNow }
        guard left() > 1, let samples = try? await Transcriber.extract(media, from: start, to: end), let sound = try? Transcriber.write(samples) else { return [] }
        defer { try? FileManager.default.removeItem(at: sound) }
        // The server, with the model already loaded, when there is one. The command-line tool otherwise, or when the
        // server lets the caption down.
        if WhisperServer.tool != nil {
            WhisperServer.shared.warm(language: language)
            if await WhisperServer.shared.ready(within: min(30, left())), let heard = try? await WhisperServer.shared.hear(sound, within: max(1, left())) {
                if !heard.isEmpty { return heard }
            }
            // A caption that was given up on leaves the server alone: the caption that replaced it is using it.
            else if !Task.isCancelled { WhisperServer.shared.stop() }
        }
        // The tool loads the model anew, which takes seconds. With none to spare it is not begun.
        guard !Task.isCancelled, left() > 3, !WhisperServer.shared.isRunning else { return [] }
        return (try? await hear(sound, language: language, within: left())) ?? []
    }
}

/// How long a caption may take before it is given up on.
///
/// A caption takes a second or two, and one that has not come back in 45 is stuck and must not block the next. A long clip
/// takes longer to hear, so its caption has 15 % of the clip's length besides. Until 3.4.2 the limit was 45 seconds for
/// every clip: a talk of a quarter of an hour ran into it each time, and trying again did the same work to the same end.
struct CaptionLimit {
    /// When the caption was asked for, later by the time it took to fetch Apple's speech model.
    private(set) var began = Date()
    /// The clip's length in seconds, once the clip has been read.
    var clip = 0.0
    /// Since when Apple's speech model is being fetched, which can take minutes.
    private var paused: Date?

    init(began: Date = Date()) { self.began = began }

    // The provider has its own deadline. The watchdog remains a backstop while it runs. A repeated
    // shortcut during that wait must not start another billed request.
    var reviewWait = 0.0
    private var full: Double { 45 + clip * 0.15 + reviewWait }
    /// For so many seconds a second press only says that the caption is being made. Later it starts over, because a caption
    /// that old is probably stuck. A long clip's is not: until 3.4.2 a press after 8 seconds threw away all it had heard.
    var patience: Double { reviewWait > 0 ? full : 8 + clip * 0.15 }
    /// When the caption is given up on. Nil while Apple's speech model is being fetched: no limit runs then.
    var ends: Date? { paused == nil ? began.addingTimeInterval(full) : nil }
    /// When Whisper must have answered (`SecondOpinion.words`): early enough to paste what Apple heard. A long clip has
    /// hundreds of captions, and those take Final Cut a while.
    var whisperEnds: Date { began.addingTimeInterval(full - 6 - clip * 0.02) }

    mutating func pause() { if paused == nil { paused = Date() } }
    mutating func resume() {
        if let since = paused { began += Date().timeIntervalSince(since) }
        paused = nil
    }
}

/// Whisper kept loaded between captions: whisper.cpp's own server, on this Mac only, started when the first caption
/// needs it. Loading the model takes seconds and a caption should not pay for that every time.
///
/// The model is let go of when the helper quits, and the helper quits when Final Cut does (`CaptionService`). The
/// user asked for that on 2026-12-19: "make sure to unload the model when final cut pro is quit (should be baked in
/// as part of the software)". The server is held on a leash (`Leash`), so it cannot outlive the helper even if the
/// helper is killed.
final class WhisperServer: @unchecked Sendable {
    static let shared = WhisperServer()

    private let lock = NSLock()
    private var process: Process?
    private var leash: Pipe?
    private var port = 0
    private var language = ""
    /// When the server last died by itself, such as on a model it cannot load. It is not started again for a while,
    /// or every caption would wait on a server that is not coming.
    private var failed: Date?
    /// How many questions of an edit in a row got no answer.
    private var misses = 0

    /// The server program: beside the command-line tool, where Homebrew puts both.
    static var tool: URL? {
        guard let cli = SecondOpinion.tool else { return nil }
        let server = cli.deletingLastPathComponent().appendingPathComponent("whisper-server")
        return FileManager.default.isExecutableFile(atPath: server.path) ? server : nil
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return process?.isRunning == true
    }

    /// A port nothing is listening on, from the system.
    private static func freePort() -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return 0 }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { return 0 }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        return named == 0 ? Int(UInt16(bigEndian: address.sin_port)) : 0
    }

    /// Starts the server if it is not running, or is running for another language. Returns at once: the model loads
    /// in the server's own time (`ready`).
    func warm(language: String) {
        let short = SecondOpinion.code(for: language)
        lock.lock()
        if process?.isRunning == true, self.language == short { lock.unlock(); return }
        // It was started and is gone: it died by itself.
        if process != nil, process?.isRunning == false { failed = Date() }
        let isResting = isResting
        lock.unlock()
        stop()
        guard !isResting else { return }
        guard let tool = Self.tool, let model = SecondOpinion.model else { return }
        let port = Self.freePort()
        guard port > 0 else { return }
        // The server is started by a second copy of this program, which does nothing but hold it on the leash (`Leash`).
        guard let own = Bundle.main.executableURL else { return }
        let shell = Process()
        shell.executableURL = own
        // Beam search as the command-line tool does it: that is what was measured. The server's own default is greedy.
        shell.arguments = [Leash.flag, tool.path, "-m", model.path, "--host", "127.0.0.1", "--port", String(port), "-l", short, "-nt", "-bs", "5", "-bo", "5"]
        let leash = Pipe()
        shell.standardInput = leash
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return }
        lock.lock()
        process = shell; self.leash = leash; self.port = port; self.language = short
        lock.unlock()
    }

    /// Stops the server and lets go of the model.
    func stop() {
        lock.lock()
        let running = process, held = leash
        process = nil; leash = nil; port = 0
        lock.unlock()
        // Closing the leash is what ends the server: the watcher in the shell does it, and the shell follows.
        try? held?.fileHandleForWriting.close()
        _ = running
    }

    /// When it last died it is not started again for a while.
    private var isResting: Bool { failed.map { Date().timeIntervalSince($0) < 300 } ?? false }

    /// Told how each question of an edit ended. A server that gave no answer is let go of, and the next question starts a new
    /// one. After three in a row without an answer it rests, as if it had died: on a Mac where it takes minutes for half a minute of
    /// sound, an edit would wait for it for hours.
    func note(answered: Bool) {
        lock.lock()
        misses = answered || isResting ? 0 : misses + 1
        if misses >= 3 { (failed, misses) = (Date(), 0) }
        lock.unlock()
        if !answered { stop() }
    }

    private var address: URL? {
        lock.lock(); defer { lock.unlock() }
        return port > 0 ? URL(string: "http://127.0.0.1:\(port)") : nil
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // Every request sets a time of its own.
        configuration.timeoutIntervalForRequest = 3600
        // The server is on this Mac. With a proxy set in System Settings the questions for it could go there instead.
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// Waits until the server answers, which it does once the model is loaded. False when it has not within the time.
    func ready(within seconds: Double) async -> Bool {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            // A caption that was given up on stops waiting at once.
            guard !Task.isCancelled, isRunning, let address else { return false }
            var request = URLRequest(url: address)
            request.timeoutInterval = 2
            if let (_, response) = try? await Self.session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    /// The words the server hears in a 16 kHz sound file. Throws when it has not answered within the time. `prompt` is text
    /// in the manner the words should be written down in: Whisper goes on in the style of what it believes came before.
    func hear(_ sound: URL, within seconds: Double = 40, prompt: String? = nil) async throws -> [String] {
        guard let address else { throw CaptionError("Whisper is not running.") }
        let boundary = "fcp-toolkit-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        field("response_format", "json")
        field("no_timestamps", "true")
        field("temperature", "0.0")
        if let prompt { field("prompt", prompt) }
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        body += try Data(contentsOf: sound)
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        var request = URLRequest(url: address.appendingPathComponent("inference"))
        request.httpMethod = "POST"
        request.timeoutInterval = seconds
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await Self.session.upload(for: request, from: body)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let text = object["text"] as? String else {
            throw CaptionError("Whisper did not answer.")
        }
        return SecondOpinion.words(in: text)
    }
}

/// Holds another program on a leash: runs it as a child, and ends it when this process's standard input closes.
///
/// The helper starts a second copy of itself in this role for the Whisper server and keeps the writing end of a
/// pipe. When the helper closes the pipe, quits, crashes or is killed, the reading end closes and the server is
/// ended: asked first, then made to. When the server ends by itself, so does this, and the helper sees that at once.
/// (A shell did this at first. A copy of the helper needs nothing from the system that could differ from Mac to Mac.)
enum Leash {
    static let flag = "--leash"

    /// Takes over when the program was started as a leash. Call it first thing in `main`. Returns otherwise.
    static func runIfAsked() {
        let arguments = CommandLine.arguments
        guard arguments.count > 2, arguments[1] == flag else { return }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: arguments[2])
        child.arguments = Array(arguments.dropFirst(3))
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { _ in exit(0) }
        do { try child.run() } catch { exit(1) }
        // Being told to stop is one more way of being let go of. The installer stops every process of the helper it
        // replaces, this one among them, and until 3.4.1 that left the server running with nobody to end it.
        signal(SIGTERM, SIG_IGN)
        let told = DispatchSource.makeSignalSource(signal: SIGTERM, queue: DispatchQueue(label: "leash"))
        told.setEventHandler { release(child) }
        told.resume()
        // Reads until the other end is closed. Nothing is ever written to it.
        while !FileHandle.standardInput.availableData.isEmpty {}
        release(child)
    }

    /// Ends the child, asked first and then made to, and this process with it.
    private static func release(_ child: Process) -> Never {
        child.terminationHandler = nil
        child.terminate()
        let until = Date().addingTimeInterval(3)
        while child.isRunning, Date() < until { usleep(100_000) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        exit(0)
    }
}
