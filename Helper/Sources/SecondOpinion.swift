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
    /// Under this mean confidence Apple's recognizer is taken to be unsure of a clip.
    static let unsure = 0.6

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

    /// Whether Apple's hearing of a clip is one to ask a second opinion on: nothing heard, or heard without conviction.
    static func needed(_ words: [SpokenWord]) -> Bool {
        guard !words.isEmpty else { return true }
        return words.map(\.confidence).reduce(0, +) / Double(words.count) < unsure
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

    /// The clip's words by Whisper, when Apple's recognizer was unsure of its own and Whisper has something to offer.
    /// Nil otherwise: then the words stay as they are. The words come back timed over the stretch Apple's words
    /// cover, or over the whole clip when it heard none.
    static func words(beside heard: [SpokenWord], media: URL, from start: Double, to end: Double, language: String) async -> [SpokenWord]? {
        guard available, needed(heard), end > start else { return nil }
        guard let samples = try? await Transcriber.extract(media, from: start, to: end), let sound = try? Transcriber.write(samples) else { return nil }
        defer { try? FileManager.default.removeItem(at: sound) }
        guard let texts = try? await hear(sound, language: language), !texts.isEmpty else { return nil }
        let said = texts.joined(separator: " ").lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces)
        if heard.isEmpty, phantoms.contains(said) { return nil }
        let from = heard.first.map { max(start, $0.start) } ?? start
        let to = heard.last.map { min(end, $0.end) } ?? end
        return spread(texts, from: from, to: to > from + 0.2 ? to : end)
    }
}
