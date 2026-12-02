import AVFoundation

/// Measured loudness of one stretch of a media file, in decibels relative to full scale.
struct ClipLevels {
    /// Which side a stereo clip's sound is on, when the other side is silent.
    enum Side: String { case left, right }

    /// Loudest single sample in any channel. This is what Final Cut's meters would show at their highest.
    var peak: Double
    /// Peak with the loudest thousandth of samples ignored, so one click does not decide.
    var trimmedPeak: Double
    /// Level of the louder moments: the 90th percentile of 50 ms loudness, after rumble below 120 Hz is removed.
    /// A stereo clip's two channels are added as power, so the same voice reads the same from any microphone.
    var loud: Double
    /// Level of the quiet moments: the 10th percentile. This is the background noise.
    var floor: Double
    /// Number of 50 ms measurements.
    var count: Int
    /// Decibels between the loudest and quietest stretches of speech inside the clip.
    var spread: Double
    /// Level of the louder moments counting only 300 to 3400 Hz, the range a voice lives in.
    var voice: Double?
    /// Set when a stereo clip only has sound in one channel.
    var side: Side?
    /// True when a stereo clip's channels cancel each other. Such a clip all but vanishes on a single speaker.
    var outOfPhase = false

    /// How much of the sound sits in the voice range, in decibels relative to its overall level. Higher crowds speech more.
    var presence: Double? { voice.map { $0 - loud } }

    /// Speech rises and falls. Steady noise does not.
    var soundsLikeSpeech: Bool { (loud - floor >= 9 || count < 10) && loud > -48 }
}

enum LevelMeter {
    static let rate = 16_000.0

    /// Reads a stretch of a file's audio as 16 kHz samples between -1 and 1, one array per channel.
    /// A stereo file keeps its two channels apart. Anything else is mixed to one channel. Nil when the file has no sound.
    static func channels(of url: URL, from start: Double, duration: Double) async -> [[Float]]? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        // Mixing two channels into one adds them. Two matching channels then read 3 dB high and clip, one-sided sound
        // reads 3 dB low, and channels that are out of phase read as silence. So a stereo file is measured per channel.
        var stereo = false
        if tracks.count == 1, let formats = try? await tracks[0].load(.formatDescriptions), formats.count == 1,
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(formats[0]) {
            stereo = description.pointee.mChannelsPerFrame == 2
        }
        let count = stereo ? 2 : 1
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: count,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        let output: AVAssetReaderOutput = stereo ? AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings)
                                                 : AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 48_000),
                                       duration: CMTime(seconds: max(duration, 0.01), preferredTimescale: 48_000))
        guard reader.startReading() else { return nil }
        var channels = [[Float]](repeating: [], count: count)
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Int16](repeating: 0, count: length / 2)
            let copied = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            guard copied == kCMBlockBufferNoErr else { continue }
            if count == 1 {
                channels[0] += chunk.map { Float($0) / 32768 }
            } else {
                let frames = chunk.count / 2
                channels[0].reserveCapacity(channels[0].count + frames)
                channels[1].reserveCapacity(channels[1].count + frames)
                for frame in 0..<frames {
                    channels[0].append(Float(chunk[frame * 2]) / 32768)
                    channels[1].append(Float(chunk[frame * 2 + 1]) / 32768)
                }
            }
        }
        return reader.status == .completed ? channels : nil
    }

    static func decibels(_ value: Double) -> Double { value > 0 ? max(-120, 20 * log10(value)) : -120 }

    /// One second-order Butterworth filter section at 16 kHz.
    static func filter(_ input: [Float], highPass: Bool, cutoff: Double) -> [Float] {
        let w = 2 * Double.pi * cutoff / rate, c = cos(w), alpha = sin(w) / (2 * 0.70710678)
        let a0 = 1 + alpha
        let b: [Double] = highPass ? [(1 + c) / 2, -(1 + c), (1 + c) / 2] : [(1 - c) / 2, 1 - c, (1 - c) / 2]
        let a1 = -2 * c / a0, a2 = (1 - alpha) / a0
        var output = [Float](repeating: 0, count: input.count)
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for index in input.indices {
            let x = Double(input[index])
            let y = (b[0] * x + b[1] * x1 + b[2] * x2) / a0 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            output[index] = Float(y)
        }
        return output
    }

    /// Mean power of each 50 ms stretch of one channel. With `rumbleFilter`, sound below 120 Hz is removed first.
    private static func windowPowers(_ samples: [Float], rumbleFilter: Bool) -> (whole: [Double], rest: Double, restCount: Int) {
        var previousIn = 0.0, previousOut = 0.0, sum = 0.0
        var filled = 0
        var powers = [Double]()
        powers.reserveCapacity(samples.count / 800 + 1)
        for sample in samples {
            var y = Double(sample)
            if rumbleFilter {
                let x = y
                y = 0.955 * (previousOut + x - previousIn)
                previousIn = x
                previousOut = y
            }
            sum += y * y
            filled += 1
            if filled == 800 {
                powers.append(sum / 800)
                sum = 0
                filled = 0
            }
        }
        return (powers, sum, filled)
    }

    static func measure(_ samples: [Float]) -> ClipLevels? { measure([samples]) }

    /// Measures one stretch of sound. Pass one array per channel, all the same length.
    static func measure(_ channels: [[Float]]) -> ClipLevels? {
        guard let length = channels.map(\.count).min(), length >= 400 else { return nil }
        let channels = channels.map { $0.count == length ? $0 : Array($0[..<length]) }

        // Peaks are per channel, as a meter shows them: the highest channel decides.
        var peak = 0.0, trimmed = 0.0
        for channel in channels {
            var magnitudes = channel.map { abs($0) }
            magnitudes.sort()
            peak = max(peak, Double(magnitudes[magnitudes.count - 1]))
            trimmed = max(trimmed, Double(magnitudes[min(magnitudes.count - 1, Int(Double(magnitudes.count) * 0.999))]))
        }

        // Loudness adds the channels' power. A 120 Hz high-pass keeps handling noise and rumble out of the figure.
        var powers = [Double]()
        var rest = 0.0, restCount = 0
        for channel in channels {
            let measured = windowPowers(channel, rumbleFilter: true)
            if powers.isEmpty { powers = measured.whole } else { for index in powers.indices { powers[index] += measured.whole[index] } }
            rest += measured.rest
            restCount = measured.restCount
        }
        var levels = powers.map { decibels($0.squareRoot()) }
        if levels.isEmpty { levels.append(decibels((rest / Double(max(restCount, 1))).squareRoot())) }
        let sorted = levels.sorted()
        func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let floor = percentile(0.10), loud = percentile(0.90)

        // Runs of sound above the noise: compare how loud the loudest and quietest runs are.
        let threshold = max(floor + 6, -58)
        var runs = [Double]()
        var current = [Double]()
        for level in levels + [-200] {
            if level > threshold {
                current.append(level)
            } else {
                if current.count >= 12 { runs.append(current.sorted()[Int(Double(current.count) * 0.8)]) }
                current = []
            }
        }
        let spread = runs.count >= 2 ? (runs.max()! - runs.min()!) : 0

        // The same measurement through a 300 to 3400 Hz band-pass.
        var bandPowers = [Double]()
        for channel in channels {
            let band = filter(filter(channel, highPass: true, cutoff: 300), highPass: false, cutoff: 3400)
            let measured = windowPowers(band, rumbleFilter: false).whole
            if bandPowers.isEmpty { bandPowers = measured } else { for index in bandPowers.indices { bandPowers[index] += measured[index] } }
        }
        var bandLevels = bandPowers.map { decibels($0.squareRoot()) }
        bandLevels.sort()
        let voice = bandLevels.isEmpty ? nil : bandLevels[min(bandLevels.count - 1, Int(Double(bandLevels.count) * 0.9))]

        var result = ClipLevels(peak: decibels(peak), trimmedPeak: decibels(trimmed), loud: loud, floor: floor, count: levels.count, spread: spread, voice: voice)
        if channels.count == 2 {
            // How the two channels relate over the whole stretch.
            var left = 0.0, right = 0.0, both = 0.0
            for index in 0..<length {
                let l = Double(channels[0][index]), r = Double(channels[1][index])
                left += l * l
                right += r * r
                both += l * r
            }
            let audible = 1e-7 * Double(length)
            if left > audible || right > audible {
                if right < left / 100 { result.side = .left } else if left < right / 100 { result.side = .right }
                else if both / (left * right).squareRoot() < -0.6 { result.outOfPhase = true }
            }
        }
        return result
    }
}
