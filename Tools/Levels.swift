import AVFoundation
import Foundation

/// Measures every clip of a saved timeline and writes one line each, without contacting Final Cut Pro.
/// For working out a balance by hand: how many channels the recording has, how loud the clip plays with nothing
/// applied, and how loud each stretch of speech inside it is.
///
/// Build: swiftc -parse-as-library -O Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,MixTimeline,SoundReader,MixLevels,MixPlan,MixReport,MixCurve,MixRides,MixLoudness,LevelsDialog}.swift Tools/Levels.swift -o /tmp/levels
/// Usage: levels <timeline.archive> <out.tsv> [Final Cut's process id]
/// Columns: number, first frame, frames, row, name, channels, volume, gain, Loudness on with its Amount and Uniformity, then as the clip plays with
/// volume 0 and no effects: louder moments, floor, highest peak, trimmed peak, sustained peak, and the stretches of
/// sound as "start-end:level" in seconds from the clip's start and dB. Then flags, where in its media the clip starts,
/// how long the media is, and the media file's path.
@main struct Levels {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 2 else { print("Usage: levels <timeline.archive> <out.tsv> [Final Cut pid]"); exit(2) }
        let editor = arguments.count > 2 ? pid_t(arguments[2]) ?? 0 : 0
        do {
            let timeline = try MixTimeline(clipboard: try Data(contentsOf: URL(fileURLWithPath: arguments[0])))
            let clips = timeline.clips.sorted { $0.start < $1.start }
            var lines = [String](repeating: "", count: clips.count)
            await withTaskGroup(of: (Int, String).self) { group in
                var next = 0
                func add() {
                    let index = next, clip = clips[index]
                    next += 1
                    group.addTask {
                        let seconds = Double(clip.frames) * timeline.frameSeconds
                        var channels = 0, path = "", mediaSeconds = 0.0
                        var numbers = ["", "", "", "", ""], stretches = ""
                        if clip.hasAudio, let url = clip.media?.url(editor: editor) {
                            path = url.path
                            mediaSeconds = AVURLAsset(url: url).duration.seconds
                            if let track = AVURLAsset(url: url).tracks(withMediaType: .audio).first,
                               let description = (track.formatDescriptions as? [CMAudioFormatDescription])?.first.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }) {
                                channels = Int(description.mChannelsPerFrame)
                            }
                            if let levels = await LevelMeter.levels(of: url, from: clip.inFile(clip.sourceStart), duration: seconds * clip.fitted.pace) {
                                numbers = [levels.loud, levels.floor, levels.peak, levels.trimmedPeak, levels.guardedPeak].map { String(format: "%.1f", $0) }
                                let found = RidePlanner.stretches(windows: levels.windows, loud: levels.loud, floor: levels.floor)
                                stretches = found.map { stretch -> String in
                                    let first = Int(stretch.start / ClipLevels.window), last = min(levels.windows.count, Int(stretch.end / ClipLevels.window))
                                    let inside = levels.windows[first..<max(first + 1, last)].sorted()
                                    let loud = inside[min(inside.count - 1, Int(Double(inside.count) * 0.9))]
                                    return String(format: "%.2f-%.2f:%.1f", stretch.start, stretch.end, loud)
                                }.joined(separator: " ")
                            }
                        }
                        let line = String(format: "%d\t%d\t%d\t%@\t%@\t%d\t%.1f\t%@\t%d\t", index, clip.start, clip.frames, clip.row.rawValue, clip.name, channels, clip.volume, clip.gain.map { String(format: "%.1f", $0) } ?? "", clip.loudness ? 1 : 0)
                            + (clip.loudnessAmount.map { String(format: "%.0f", $0) } ?? "") + "\t" + (clip.loudnessUniformity.map { String(format: "%.0f", $0) } ?? "") + "\t"
                            + numbers.joined(separator: "\t") + "\t" + stretches + "\t" + (clip.retimed ? "retimed" : "") + (clip.audioOnly ? " audioOnly" : "") + (clip.keyframed ? " keyframed" : "") + (clip.voiceIsolation ? " isolation" : "")
                            + String(format: "\t%.4f\t%.3f\t", clip.inFile(clip.sourceStart), mediaSeconds) + path
                        return (index, line)
                    }
                }
                for _ in 0..<min(8, clips.count) { add() }
                for await (index, line) in group {
                    lines[index] = line
                    if next < clips.count { add() }
                }
            }
            let header = "number\tstart\tframes\trow\tname\tchannels\tvolume\tgain\tloudness\tamount\tuniformity\tloud\tfloor\tpeak\ttrimmed\tsustained\tstretches\tflags\tmedia start\tmedia seconds\tpath"
            try ([header] + lines).joined(separator: "\n").write(toFile: arguments[1], atomically: true, encoding: .utf8)
            print("\(clips.count) clips written, \(timeline.rate) frames a second, \(timeline.titles.count) titles")
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
