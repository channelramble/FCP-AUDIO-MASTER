import Foundation

/// Writes down what is said in every clip of a saved timeline, without contacting Final Cut Pro.
/// For looking over an edit: a take left in twice, a sentence that starts twice, a cut in the middle of a word.
///
/// Build: swiftc -parse-as-library -O Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,Speech,MixTimeline,SoundReader,MixLevels,MixPlan,MixReport,MixCurve,MixRides,MixLoudness,LevelsDialog}.swift Tools/Words.swift -o /tmp/words
/// Usage: words <timeline.archive> <out.tsv> [language, default en-US] [Final Cut's process id]
/// One line per clip that has sound and is not music: number, first frame, frames, row, name, seconds into its media,
/// seconds long, mean confidence, the words with the time of each in the clip ("0.42:hello 0.71:there"), and the
/// word the cut goes through at the head and at the tail, with how much of it is kept ("because:0.12/0.40"), then
/// the level of the clip's louder moments and of its first and last 0.04 s. The recognizer pads the time it gives
/// each word, so nearly every tight cut "goes through a word" by its reckoning: trust the levels, not the words.
@main struct Words {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 2 else { print("Usage: words <timeline.archive> <out.tsv> [language] [Final Cut pid]"); exit(2) }
        let language = arguments.count > 2 ? arguments[2] : "en-US"
        let editor = arguments.count > 3 ? pid_t(arguments[3]) ?? 0 : 0
        do {
            let timeline = try MixTimeline(clipboard: try Data(contentsOf: URL(fileURLWithPath: arguments[0])))
            let clips = timeline.clips.filter { $0.hasAudio && !($0.audioOnly && Double($0.frames) * timeline.frameSeconds >= 8) && $0.role != "music" }
                .sorted { $0.start < $1.start }
            var lines = [String](repeating: "", count: clips.count)
            await withTaskGroup(of: (Int, String).self) { group in
                var next = 0
                func add() {
                    let index = next, clip = clips[index]
                    next += 1
                    group.addTask {
                        // In the file's own seconds: a clip fitted to the project's frame rate plays a little slower or faster.
                        let from = clip.inFile(clip.sourceStart), pace = clip.fitted.pace, seconds = Double(clip.frames) * timeline.frameSeconds, to = from + seconds * pace
                        var words = [SpokenWord]()
                        // A word the cut goes through, at the head and at the tail: "word:seconds kept/seconds long".
                        var head = "", tail = ""
                        if let url = clip.media?.url(editor: editor),
                           let heard = try? await Transcriber.words(in: url, from: from, to: to, language: language) {
                            words = CaptionBuilder.words(heard, from: from, to: to)
                            if let cut = heard.first(where: { $0.start < from - 0.03 && $0.end > from + 0.03 }) {
                                head = String(format: "%@:%.2f/%.2f", cut.text.trimmingCharacters(in: .whitespaces), cut.end - from, cut.end - cut.start)
                            }
                            if let cut = heard.last(where: { $0.start < to - 0.03 && $0.end > to + 0.03 }) {
                                tail = String(format: "%@:%.2f/%.2f", cut.text.trimmingCharacters(in: .whitespaces), to - cut.start, cut.end - cut.start)
                            }
                        }
                        // How loud the clip is, and how loud its first and last twenty-fifth of a second are. A cut that
                        // lands in a sound as loud as the speech itself goes through a word.
                        var levels = ["", "", ""]
                        if let url = clip.media?.url(editor: editor) {
                            let edge = 0.04
                            let whole = await LevelMeter.levels(of: url, from: from, duration: to - from)
                            let first = await LevelMeter.levels(of: url, from: from, duration: edge)
                            let last = await LevelMeter.levels(of: url, from: max(from, to - edge), duration: edge)
                            levels = [whole?.loud, first?.loud, last?.loud].map { $0.map { String(format: "%.1f", $0) } ?? "" }
                        }
                        let confidence = words.isEmpty ? 0 : words.map(\.confidence).reduce(0, +) / Double(words.count)
                        let text = words.map { String(format: "%.2f:%@", ($0.start - from) / pace, $0.text.trimmingCharacters(in: .whitespaces)) }.joined(separator: " ")
                        return (index, String(format: "%d\t%d\t%d\t%@\t%@\t%.3f\t%.3f\t%.2f\t%@\t%@\t%@\t", index, clip.start, clip.frames, clip.row.rawValue, clip.name, from, seconds, confidence, text, head, tail) + levels.joined(separator: "\t"))
                    }
                }
                for _ in 0..<min(3, clips.count) { add() }
                var finished = 0
                for await (index, line) in group {
                    lines[index] = line
                    finished += 1
                    if finished % 40 == 0 { FileHandle.standardError.write(Data("\(finished) of \(clips.count)\n".utf8)) }
                    if next < clips.count { add() }
                }
            }
            let header = "number\tstart\tframes\trow\tname\tmedia start\tseconds\tconfidence\twords\thead cut\ttail cut\tloud\tfirst\tlast"
            try ([header] + lines).joined(separator: "\n").write(toFile: arguments[1], atomically: true, encoding: .utf8)
            print("\(clips.count) clips written, \(timeline.rate) frames a second")
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
