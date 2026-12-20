import Foundation

/// A second recognizer for captions, for the accuracy mode: Whisper, run through whisper.cpp's command-line tool
/// when that and a model are on the Mac.
///
/// The user asked for it on 2026-12-19, as a second command beside the standard one. Measured on 96 of their own
/// corrected captions (AGENTS.md, "Captions"): Apple's recognizer and Whisper are about as good as each other, but they
/// fail on different clips. Taking Apple's words when it is sure of them (a mean confidence of 0.6 or more) and
/// Whisper's when it is not leaves a quarter fewer words wrong than Apple alone. Whisper hears the clip by itself, so
/// what it returns starts and ends on the clip's own words.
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

    /// whisper.cpp's command-line tool: the `whisperTool` setting, or where Homebrew puts it.
    static var tool: URL? {
        let set = UserDefaults.standard.string(forKey: "whisperTool").map { [$0] } ?? []
        return (set + ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// The folder the helper looks for models in.
    static var models: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FCP Audio Master/models", isDirectory: true)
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

    static var available: Bool { tool != nil && model != nil }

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
        var text = segments.compactMap { $0["text"] as? String }.joined(separator: " ")
        for pattern in [#"\[[^\]]*\]"#, #"\([^)]*\)"#, #"\*[^*]*\*"#, "♪[^♪]*♪", "♪"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
            .filter { word in word.contains { $0.isLetter || $0.isNumber } }
    }

    /// What Whisper says when there is nothing to hear. Believed only when Apple's recognizer heard something too.
    static let phantoms: Set<String> = ["thank you", "thanks for watching", "thank you for watching", "you", "bye", "thank you very much", "so", "okay"]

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
    /// a word both heard takes Apple's time for it, and the words between two such take the time between them,
    /// shared out by their length. With no word in common the words are spread over the whole stretch.
    static func timed(_ texts: [String], beside heard: [SpokenWord], from start: Double, to end: Double) -> [SpokenWord] {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let theirs = heard.filter { !plain($0.text).isEmpty }
        let first = theirs.first.map { max(start, $0.start) } ?? start
        let last = theirs.last.map { min(end, $0.end) } ?? end
        guard !texts.isEmpty else { return [] }
        guard !theirs.isEmpty, last > first + 0.2 else { return spread(texts, from: start, to: end) }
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
        guard !match.isEmpty else { return spread(texts, from: first, to: last) }
        var out = [SpokenWord]()
        var index = 0, clock = first
        while index < texts.count {
            if let other = match[index] {
                let from = max(clock, min(end, max(start, theirs[other].start)))
                let to = max(from + 0.05, min(end, theirs[other].end))
                out.append(SpokenWord(text: (index == 0 ? "" : " ") + texts[index], start: from, end: to, confidence: 1))
                clock = to
                index += 1
            } else {
                // A run of words Apple did not hear the same: the time up to the next word in common, or to the end.
                var run = index
                while run < texts.count, match[run] == nil { run += 1 }
                let until = run < texts.count ? max(clock, min(end, theirs[match[run]!].start)) : max(clock, last)
                let room = max(until - clock, 0.08 * Double(run - index))
                for word in spread(Array(texts[index..<run]), from: clock, to: clock + room) {
                    out.append(SpokenWord(text: (out.isEmpty ? "" : " ") + word.text.trimmingCharacters(in: .whitespaces), start: word.start, end: word.end, confidence: 1))
                }
                clock += room
                index = run
            }
        }
        return out
    }

    /// Runs the tool on a 16 kHz sound file and returns the words it heard. Throws when the tool fails or takes too long.
    static func hear(_ sound: URL, language: String) async throws -> [String] {
        guard let tool, let model else { throw CaptionError("Whisper is not installed.") }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-audio-master-\(UUID().uuidString)")
        let output = base.appendingPathExtension("json")
        defer { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        process.executableURL = tool
        process.arguments = ["-m", model.path, "-f", sound.path, "-l", String(language.prefix(2)).lowercased(), "-np", "-nt", "-oj", "-of", base.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        nonisolated(unsafe) let running = process
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            running.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try running.run() } catch { running.terminationHandler = nil; continuation.resume(throwing: error); return }
            // A caption that has not come back in 45 seconds is given up on anyway. Do not leave the tool running past that.
            DispatchQueue.global().asyncAfter(deadline: .now() + 40) { if running.isRunning { running.terminate() } }
        }
        guard status == 0, let json = try? Data(contentsOf: output) else { throw CaptionError("Whisper did not finish (status \(status)).") }
        return parse(json)
    }

    /// The clip's words by Whisper, when they are the ones to use (`needed`) and Whisper has something to offer.
    /// Nil otherwise: then the words stay as they are. The words come back with Apple's times (`timed`).
    static func words(beside heard: [SpokenWord], media: URL, from start: Double, to end: Double, language: String) async -> [SpokenWord]? {
        guard available, needed(heard), end > start else { return nil }
        guard let samples = try? await Transcriber.extract(media, from: start, to: end), let sound = try? Transcriber.write(samples) else { return nil }
        defer { try? FileManager.default.removeItem(at: sound) }
        guard let texts = try? await hear(sound, language: language), !texts.isEmpty else { return nil }
        let said = texts.joined(separator: " ").lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces)
        if heard.isEmpty, phantoms.contains(said) { return nil }
        return timed(texts, beside: heard, from: start, to: end)
    }
}
