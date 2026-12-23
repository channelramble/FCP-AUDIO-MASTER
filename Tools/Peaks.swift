import AVFoundation
import Foundation

/// Says what a timeline plays above a ceiling, from a saved copy of it, without contacting Final Cut Pro.
///
/// For each clip it reads the stretch of the media file the clip plays, applies what Final Cut applies (half
/// strength for a one-channel file, the Gain effect, the volume line) and counts the moments that go over.
///
/// Build: swiftc -parse-as-library -O Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,MixTimeline,SoundReader,MixLevels,MixPlan,MixReport,MixCurve,MixRides,MixLoudness,LevelsDialog}.swift Tools/Peaks.swift -o /tmp/peaks
/// Usage: peaks <timeline.archive> [ceiling in dB, default -1] [Final Cut's process id]
@main struct Peaks {
    struct Event { var start: Double; var seconds: Double; var peak: Double }

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let path = arguments.first else { print("Usage: peaks <timeline.archive> [ceiling dB] [Final Cut pid]"); exit(2) }
        let ceiling = arguments.count > 1 ? Double(arguments[1]) ?? -1 : -1
        let editor = arguments.count > 2 ? pid_t(arguments[2]) ?? 0 : 0
        do {
            let timeline = try MixTimeline(clipboard: try Data(contentsOf: URL(fileURLWithPath: path)))
            let limit = pow(10, ceiling / 20)
            var all = [Event]()
            var clipped = 0.0, total = 0.0
            print("clip\tseconds\tvolume\tgain\tevents\tunder 1 ms\t1-10 ms\t10-100 ms\tlonger\thighest dB\tseconds over")
            for clip in timeline.clips where clip.hasAudio {
                guard let url = clip.media?.url(editor: editor) else { continue }
                let seconds = Double(clip.frames) * timeline.frameSeconds
                guard let events = events(in: url, clip: clip, seconds: seconds, limit: limit) else { continue }
                total += seconds
                let over = events.map(\.seconds).reduce(0, +)
                clipped += over
                all += events
                func count(_ low: Double, _ high: Double) -> Int { events.filter { $0.seconds >= low && $0.seconds < high }.count }
                let volume = clip.curve.map { $0.isFlat ? String(format: "%.0f", clip.volume) : "line" } ?? String(format: "%.0f", clip.volume)
                print("\(clip.name)\t\(Int(seconds))\t\(volume)\t\(clip.gain.map { String(format: "%.0f", $0) } ?? "")\t\(events.count)\t\(count(0, 0.001))\t\(count(0.001, 0.01))\t\(count(0.01, 0.1))\t\(count(0.1, 1e9))\t\(String(format: "%.1f", events.map(\.peak).max() ?? -99))\t\(String(format: "%.3f", over))")
            }
            let minutes = total / 60
            print(String(format: "\n%d moments above %.1f dB in %.0f minutes: %.1f a minute, %.2f s in all", all.count, ceiling, minutes, Double(all.count) / max(minutes, 0.01), clipped))
            for (label, low, high) in [("under 1 ms", 0.0, 0.001), ("1 to 10 ms", 0.001, 0.01), ("10 to 100 ms", 0.01, 0.1), ("longer", 0.1, 1e9)] {
                let group = all.filter { $0.seconds >= low && $0.seconds < high }
                print(String(format: "  %@: %d, highest %.1f dB", label, group.count, group.map(\.peak).max() ?? -99))
            }
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }

    /// The moments a clip plays above the limit. Samples closer than 5 ms count as one moment.
    static func events(in url: URL, clip: MixClip, seconds: Double, limit: Double) -> [Event]? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        guard let description = (track.formatDescriptions as? [CMAudioFormatDescription])?.first.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }) else { return nil }
        let channels = Int(description.mChannelsPerFrame), rate = description.mSampleRate
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, clip.inFile(clip.sourceStart)), preferredTimescale: 48_000), duration: CMTime(seconds: seconds * clip.fitted.pace, preferredTimescale: 48_000))
        guard reader.startReading() else { return nil }
        // Final Cut plays a one-channel file on both sides at half strength.
        let played = (channels == 1 ? 0.5 : 1.0) * pow(10, (clip.gain ?? 0) / 20) / 32768
        var events = [Event]()
        var frame = 0
        var open: (start: Int, last: Int, peak: Double)?
        let gap = Int(rate * 0.005)
        var level = 1.0, levelUntil = -1
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Int16](repeating: 0, count: length / 2)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            var index = 0
            while index + channels <= chunk.count {
                if frame > levelUntil {
                    // The volume line moves slowly next to the samples, so it is read every 2 ms.
                    level = pow(10, clip.volume(at: Double(frame) / rate) / 20)
                    levelUntil = frame + Int(rate * 0.002)
                }
                var highest = 0.0
                for channel in 0..<channels { highest = max(highest, abs(Double(chunk[index + channel]))) }
                let value = highest * played * level
                if value > limit {
                    if var current = open, frame - current.last <= gap {
                        current.last = frame
                        current.peak = max(current.peak, value)
                        open = current
                    } else {
                        if let current = open { events.append(Event(start: Double(current.start) / rate, seconds: Double(current.last - current.start + 1) / rate, peak: 20 * log10(current.peak))) }
                        open = (frame, frame, value)
                    }
                }
                frame += 1
                index += channels
            }
        }
        if let current = open { events.append(Event(start: Double(current.start) / rate, seconds: Double(current.last - current.start + 1) / rate, peak: 20 * log10(current.peak))) }
        return events
    }
}
