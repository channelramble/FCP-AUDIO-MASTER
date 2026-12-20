import Foundation

/// Runs the caption command's listening over sound clips saved by CaptionLab, so that ways of preparing the sound can
/// be compared without Final Cut or the footage: prepare the clips some other way into another folder, run this
/// again, and score the two against the captions.
///
/// Build: as CaptionLab, with this file in place of Tools/CaptionLab.swift.
/// Usage: wavlab <lab.jsonl from CaptionLab> <folder of "<start>-wide.wav" clips> <out.jsonl> [language] [standard]
/// One line of JSON per clip: its start, and under "final" the words the caption command would use, under "all"
/// every word heard in the whole clip file. Each word: start and end in seconds from the clip's start, confidence, text.
@main struct WavLab {
    static func main() async {
        Leash.runIfAsked()
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 3 else { print("Usage: wavlab <lab.jsonl> <folder> <out.jsonl> [language]"); exit(2) }
        let language = arguments.count > 3 ? arguments[3] : "en-US"
        let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
        guard let text = try? String(contentsOfFile: arguments[0], encoding: .utf8) else { print("cannot read \(arguments[0])"); exit(1) }
        var out = [String]()
        var done = 0
        for line in text.split(separator: "\n") {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let start = row["start"] as? Int, let seconds = row["seconds"] as? Double else { continue }
            let lead = (row["wide lead"] as? Double) ?? 8
            let file = folder.appendingPathComponent("\(start)-wide.wav")
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            var record: [String: Any] = ["start": start]
            func list(_ words: [SpokenWord]) -> [[Any]] { words.map { [$0.start - lead, $0.end - lead, $0.confidence, $0.text] } }
            let began = Date()
            if var words = try? await Transcriber.clipWords(in: file, from: lead, to: lead + seconds, language: language) {
                record["standard"] = list(words)
                // Whisper's hearing where the caption command would use it. "standard" as a fifth argument leaves it out.
                if !(arguments.count > 4 && arguments[4] == "standard"),
                   let second = await SecondOpinion.words(beside: words, media: file, from: lead, to: lead + seconds, language: language) {
                    words = second
                    record["second"] = true
                }
                record["final"] = list(words)
            }
            record["time"] = Date().timeIntervalSince(began)
            var options = Transcriber.Options()
            options.context = 30
            if let words = try? await Transcriber.listen(in: file, from: lead, to: lead + seconds, language: language, options: options) { record["all"] = list(words) }
            if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), let json = String(data: data, encoding: .utf8) { out.append(json) }
            done += 1
            if done % 20 == 0 { FileHandle.standardError.write(Data("\(done) clips\n".utf8)) }
        }
        WhisperServer.shared.stop()
        try? (out.joined(separator: "\n") + "\n").write(toFile: arguments[2], atomically: true, encoding: .utf8)
        print("\(done) clips heard")
    }
}
