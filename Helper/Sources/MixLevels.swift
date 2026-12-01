import AVFoundation

/// Measured loudness of one stretch of a media file, in decibels relative to full scale.
struct ClipLevels {
    /// Loudest single sample.
    var peak: Double
    /// Peak with the loudest thousandth of samples ignored, so one click does not decide.
    var trimmedPeak: Double
    /// Level of the louder moments: the 90th percentile of 50 ms loudness, after rumble below 120 Hz is removed.
    var loud: Double
    /// Level of the quiet moments: the 10th percentile. This is the background noise.
    var floor: Double
    /// Number of 50 ms measurements.
    var count: Int
    /// Decibels between the loudest and quietest stretches of speech inside the clip.
    var spread: Double
    /// Level of the louder moments counting only 300 to 3400 Hz, the range a voice lives in.
    var voice: Double?

    /// How much of the sound sits in the voice range, in decibels relative to its overall level. Higher crowds speech more.
    var presence: Double? { voice.map { $0 - loud } }

    /// Speech rises and falls. Steady noise does not.
    var soundsLikeSpeech: Bool { (loud - floor >= 9 || count < 10) && loud > -48 }
}

enum LevelMeter {
    static let rate = 16_000.0

    /// Reads a stretch of a file's audio as 16 kHz mono samples between -1 and 1. Nil when the file has no sound.
    static func samples(of url: URL, from start: Double, duration: Double) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 48_000),
                                       duration: CMTime(seconds: max(duration, 0.01), preferredTimescale: 48_000))
        guard reader.startReading() else { return nil }
        var samples = [Float]()
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Int16](repeating: 0, count: length / 2)
            let copied = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            if copied == kCMBlockBufferNoErr { samples += chunk.map { Float($0) / 32768 } }
        }
        return reader.status == .completed ? samples : nil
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

    static func measure(_ samples: [Float]) -> ClipLevels? {
        guard samples.count >= 400 else { return nil }
        var magnitudes = samples.map { abs($0) }
        magnitudes.sort()
        let peak = Double(magnitudes[magnitudes.count - 1])
        let trimmed = Double(magnitudes[min(magnitudes.count - 1, Int(Double(magnitudes.count) * 0.999))])

        // A 120 Hz high-pass keeps handling noise and rumble out of the loudness figure.
        var previousIn = 0.0, previousOut = 0.0, sum = 0.0
        var filled = 0
        var levels = [Double]()
        for sample in samples {
            let x = Double(sample)
            let y = 0.955 * (previousOut + x - previousIn)
            previousIn = x
            previousOut = y
            sum += y * y
            filled += 1
            if filled == 800 {
                levels.append(decibels((sum / 800).squareRoot()))
                sum = 0
                filled = 0
            }
        }
        if levels.isEmpty { levels.append(decibels((sum / Double(max(filled, 1))).squareRoot())) }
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
        let band = filter(filter(samples, highPass: true, cutoff: 300), highPass: false, cutoff: 3400)
        var bandLevels = [Double]()
        var index = 0
        while index + 800 <= band.count {
            var total = 0.0
            for sample in band[index..<(index + 800)] { total += Double(sample) * Double(sample) }
            bandLevels.append(decibels((total / 800).squareRoot()))
            index += 800
        }
        bandLevels.sort()
        let voice = bandLevels.isEmpty ? nil : bandLevels[min(bandLevels.count - 1, Int(Double(bandLevels.count) * 0.9))]
        return ClipLevels(peak: decibels(peak), trimmedPeak: decibels(trimmed), loud: loud, floor: floor, count: levels.count, spread: spread, voice: voice)
    }
}
