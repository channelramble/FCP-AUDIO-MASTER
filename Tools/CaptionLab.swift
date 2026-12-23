import Foundation

/// Tries ways of listening on every clip of a saved timeline and writes down what each heard, beside the captions
/// the timeline already carries. A timeline whose captions the editor has corrected is the answer sheet: comparing
/// against it shows which way of listening, and which way of deciding what belongs to a clip, is right most often.
///
/// Build: swiftc -parse-as-library -O Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,Speech,MixTimeline,SoundReader,MixLevels,MixPlan,MixReport,MixCurve,MixRides,MixLoudness,LevelsDialog}.swift Tools/CaptionLab.swift -o /tmp/captionlab
/// Usage: captionlab <timeline.archive> <out.jsonl> <language> <variants, comma separated> [Final Cut's process id, or 0] [folder holding the media] [folder to write each clip's sound to]
/// Variants: plain (as the caption command listens), alone (the clip with nothing around it), short (2 s around it),
/// dictation, farfield, vocabulary (told the words of the timeline's own captions).
/// One line of JSON per clip that has captions over it: where it is, the captions, and per variant every word heard
/// with its start and end in seconds from the clip's start and its confidence.
@main struct CaptionLab {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 4 else { print("Usage: captionlab <timeline.archive> <out.jsonl> <language> <variants> [Final Cut pid]"); exit(2) }
        let variants = arguments[3].split(separator: ",").map(String.init)
        let editor = arguments.count > 4 ? pid_t(arguments[4]) ?? 0 : 0
        // With Final Cut closed, media kept inside a library cannot be found through it. A folder to look in does instead.
        let folder = arguments.count > 5 ? URL(fileURLWithPath: arguments[5], isDirectory: true) : nil
        func locate(_ clip: MixClip) -> URL? {
            if let url = clip.media?.url(editor: editor) { return url }
            guard let folder, let path = clip.media?.relativePath else { return nil }
            let url = folder.appendingPathComponent((path as NSString).lastPathComponent)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        do {
            let timeline = try MixTimeline(clipboard: try Data(contentsOf: URL(fileURLWithPath: arguments[0])))
            let captions = timeline.titles.filter { $0.name.hasSuffix("SF Outline") || $0.effect.contains("SF Outline") }.sorted { $0.start < $1.start }
            let clips = timeline.clips.filter { $0.hasAudio && !$0.retimed && !($0.audioOnly && !$0.narration) && $0.row == .main }.sorted { $0.start < $1.start }
            // Every word the editor's captions use, for the variant that is told what to expect.
            var vocabulary = Set<String>()
            for title in captions {
                for word in title.text.components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'’")).inverted) where word.count >= 4 { vocabulary.insert(word) }
            }
            var lines = [String]()
            var done = 0
            for clip in clips {
                // The captions that start inside this clip.
                let own = captions.filter { $0.start >= clip.start && $0.start < clip.start + clip.frames }
                guard !own.isEmpty, let url = locate(clip) else { continue }
                let seconds = Double(clip.frames) * timeline.frameSeconds
                // Where the clip begins and ends in its file. One fitted to the project's frame rate plays a little slower or faster.
                let from = clip.inFile(clip.sourceStart), pace = clip.fitted.pace, to = from + seconds * pace
                func played(_ moment: Double) -> Double { (moment - from) / pace }
                var record: [String: Any] = ["start": clip.start, "frames": clip.frames, "name": clip.name, "seconds": seconds,
                                             "captions": own.map { ["text": $0.text, "start": Double($0.start - clip.start) * timeline.frameSeconds, "seconds": Double($0.frames) * timeline.frameSeconds] }]
                // The level around the clip, from a second before it to a second after, to try rules for where words sound.
                let lead = min(1.0, from)
                if let levels = try? await Transcriber.envelope(in: url, from: from - lead, to: to + 1) {
                    record["envelope"] = levels.map { Double(($0 * 10).rounded() / 10) }
                    record["envelope lead"] = lead
                }
                // The clip's own sound, and the sound with eight seconds around it, as WAV files for trying other recognizers.
                if arguments.count > 6 {
                    let out = URL(fileURLWithPath: arguments[6], isDirectory: true)
                    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                    if let alone = try? await Transcriber.extract(url, from: from, to: to), let file = try? Transcriber.write(alone) {
                        try? FileManager.default.moveItem(at: file, to: out.appendingPathComponent("\(clip.start)-alone.wav"))
                    }
                    let before = min(8.0, from)
                    if let wide = try? await Transcriber.extract(url, from: from - before, to: to + 8), let file = try? Transcriber.write(wide) {
                        try? FileManager.default.moveItem(at: file, to: out.appendingPathComponent("\(clip.start)-wide.wav"))
                    }
                    record["wide lead"] = before
                }
                for variant in variants {
                    var options = Transcriber.Options()
                    switch variant {
                    case "alone": options.context = 0
                    case "short": options.context = 2
                    case "long": options.context = 20
                    case "raw": options.evened = false
                    case "dictation": options.dictation = true
                    case "farfield": options.dictation = true; options.farField = true
                    case "vocabulary": options.vocabulary = Array(vocabulary)
                    case "dictationvocabulary": options.dictation = true; options.vocabulary = Array(vocabulary)
                    default: break
                    }
                    if variant == "final" {
                        // What the caption command would write for this clip.
                        let began = Date()
                        let words = (try? await Transcriber.clipWords(in: url, from: from, to: to, language: arguments[2])) ?? []
                        let titles = CaptionBuilder.titles(words: words.map { var word = $0; (word.start, word.end) = (played(word.start), played(word.end)); return word }, clipStart: 0, clipFrames: clip.frames, frame: timeline.frameSeconds)
                        record["final"] = titles.map { [Double($0.startFrame) * timeline.frameSeconds, Double($0.startFrame + $0.frames) * timeline.frameSeconds, 1.0, $0.text] as [Any] }
                        record["final time"] = Date().timeIntervalSince(began)
                        continue
                    }
                    let began = Date()
                    let heard = (try? await Transcriber.listen(in: url, from: from, to: to, language: arguments[2], options: options)) ?? []
                    record[variant] = heard.map { [played($0.start), played($0.end), $0.confidence, $0.text] as [Any] }
                    record[variant + " time"] = Date().timeIntervalSince(began)
                }
                if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), let line = String(data: data, encoding: .utf8) { lines.append(line) }
                done += 1
                if done % 20 == 0 { FileHandle.standardError.write(Data("\(done) clips\n".utf8)) }
            }
            try lines.joined(separator: "\n").write(toFile: arguments[1], atomically: true, encoding: .utf8)
            print("\(lines.count) clips with captions, \(captions.count) captions, \(vocabulary.count) words of vocabulary")
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
