import AVFoundation

/// How fast the sound dies away after a phrase, which is what a room's echo changes.
///
/// A voice close to a microphone stops within a few hundredths of a second. In an echoey room the sound that comes back
/// off the walls holds the level up after the voice has stopped. So: find the moments where speech is followed by a
/// pause, and read the level 0.15 s later against the level of the phrase. A dry recording is 43 to 50 dB down by
/// then, an echoey one 34 (measured on the user's recordings from two rooms, `Tools/qa/echo-notes.md`).
struct EchoReading {
    /// For each phrase ending found: the level 100, 150 and 200 ms after it, in dB against the phrase.
    var endings = [[Double]]()
    /// Seconds of speech heard.
    var speech = 0.0
    /// Seconds listened to.
    var seconds = 0.0
    /// Seconds of sound within 30 dB of the recording's loud moments. In a recording of someone talking that is most
    /// of it. Against the floor alone, a recording with stretches of digital silence would count every noise as speech.
    var talk = 0.0

    static let steps = [0.10, 0.15, 0.20]

    /// The middle fall after 150 ms. Nil with fewer endings than can be trusted.
    ///
    /// Why 150 and not 100: the first tenth of a second after a phrase is the room's first reflections, and Voice
    /// Isolation in Final Cut hardly touches those (5 dB at most, at any Amount). What it takes away is the tail
    /// after them, and that is also what is heard as echo.
    var fall: Double? { endings.count >= EchoPlanner.fewest ? EchoReading.median(endings.map { $0[1] }) : nil }

    /// How much further the sound has fallen at 200 ms than at 100 ms. In a room, dry or echoey, it keeps falling:
    /// 14 to 16 dB. Under steady background sound (a shop, a street, a fan) it has nowhere to fall to and stays put.
    var slide: Double? {
        endings.count >= EchoPlanner.fewest ? EchoReading.median(endings.map { $0[0] }) - EchoReading.median(endings.map { $0[2] }) : nil
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    static func + (a: EchoReading, b: EchoReading) -> EchoReading { EchoReading(endings: a.endings + b.endings, speech: a.speech + b.speech, seconds: a.seconds + b.seconds, talk: a.talk + b.talk) }
}

enum EchoMeter {
    /// Length of one level reading, in seconds.
    static let hop = 0.010
    /// How long the pause after a phrase must last.
    static let pause = 0.35

    /// The level of a file's sound between 300 and 4000 Hz, every hundredth of a second, in dB. Channels are mixed.
    static func levels(of url: URL, from start: Double = 0, duration: Double = .infinity) async -> [Double]? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        // One track with more than two channels: the system's mix would drop all but the first (see `LevelMeter.levels`),
        // so the channels are read as they are and added up here.
        var many = false
        if tracks.count == 1, let formats = try? await tracks[0].load(.formatDescriptions), formats.count == 1,
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(formats[0]) {
            many = description.pointee.mChannelsPerFrame > 2
        }
        if many { settings[AVNumberOfChannelsKey] = nil }
        let output: AVAssetReaderOutput = many ? AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings)
                                               : AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        if start > 0 || duration.isFinite {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 48_000),
                                           duration: duration.isFinite ? CMTime(seconds: max(duration, 0.01), preferredTimescale: 48_000) : .positiveInfinity)
        }
        nonisolated(unsafe) let source = reader, samples = output
        // Reading waits on the system's decoder, so it runs off Swift's own threads (see `LevelMeter.levels`).
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: drain(source, samples)) }
        }
    }

    private static func drain(_ reader: AVAssetReader, _ output: AVAssetReaderOutput) -> [Double]? {
        guard reader.startReading() else { return nil }
        var band: EchoBand?
        var channels = 1
        var chunk = [Int16]()
        while let buffer = output.copyNextSampleBuffer() {
            if band == nil, let format = CMSampleBufferGetFormatDescription(buffer), let description = CMAudioFormatDescriptionGetStreamBasicDescription(format),
               description.pointee.mSampleRate > 0 {
                band = EchoBand(rate: description.pointee.mSampleRate)
                channels = max(1, Int(description.pointee.mChannelsPerFrame))
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            if chunk.count < length / 2 { chunk = [Int16](repeating: 0, count: length / 2) }
            let copied = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            guard copied == kCMBlockBufferNoErr else { continue }
            for start in stride(from: 0, through: length / 2 - channels, by: channels) {
                var sum = 0.0
                for index in start..<(start + channels) { sum += Double(chunk[index]) }
                band?.add(sum / 32768)
            }
        }
        return reader.status == .completed ? band?.levels : nil
    }

    /// The same levels from samples already in memory.
    static func levels(_ samples: [Float], rate: Double) -> [Double] {
        var band = EchoBand(rate: rate)
        for sample in samples { band.add(Double(sample)) }
        return band.levels
    }

    /// Finds the phrase endings in a run of levels.
    ///
    /// Speech is what stands 15 dB clear of the quietest twentieth. A phrase ends at the last reading at or above the
    /// middle speech level, when the readings from 60 ms on stay 12 dB under that level for the length of a pause, and
    /// the tenth of a second before it held speech. The fall is read against the mean level of that tenth.
    static func reading(_ levels: [Double]) -> EchoReading {
        guard levels.count > 200 else { return EchoReading(seconds: Double(levels.count) * hop) }
        let sorted = levels.sorted()
        let floor = sorted[sorted.count / 20]
        let speech = sorted.filter { $0 > floor + 15 }
        var result = EchoReading(endings: [], speech: Double(speech.count) * hop, seconds: Double(levels.count) * hop)
        let top = sorted[sorted.count * 19 / 20]
        result.talk = Double(sorted.filter { $0 > floor + 15 && $0 > top - 30 }.count) * hop
        guard speech.count >= 100 else { return result }
        let loud = speech[speech.count / 2]
        let gap = Int(pause / hop)
        let steps = EchoReading.steps.map { Int(($0 / hop).rounded()) }
        var index = 10
        while index < levels.count - gap - 1 {
            let level = levels[index]
            if level >= loud, levels[index + 1] < loud,
               levels[(index + 6)...(index + gap)].allSatisfy({ $0 < loud - 12 }),
               levels[(index - 10)...index].filter({ $0 >= loud - 6 }).count >= 4 {
                let power = levels[(index - 10)...index].reduce(0) { $0 + pow(10, $1 / 10) } / 11
                let reference = 10 * log10(power)
                result.endings.append(steps.map { levels[index + $0] - reference })
                index += gap
            } else {
                index += 1
            }
        }
        return result
    }

    static func reading(of url: URL) async -> EchoReading {
        guard let levels = await levels(of: url) else { return EchoReading() }
        return reading(levels)
    }
}

/// A band-pass from 300 to 4000 Hz (fourth-order Butterworth each side) and the mean power of every hundredth of a second after it.
struct EchoBand {
    private var sections: [(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double)]
    private var state: [(Double, Double)]
    private let frame: Int
    private var sum = 0.0, count = 0
    private(set) var levels = [Double]()

    init(rate: Double) {
        frame = max(1, Int((rate * EchoMeter.hop).rounded()))
        sections = []
        for q in [0.5411961, 1.3065630] {
            sections.append(EchoBand.section(highPass: true, frequency: 300, q: q, rate: rate))
            sections.append(EchoBand.section(highPass: false, frequency: min(4000, rate * 0.45), q: q, rate: rate))
        }
        state = Array(repeating: (0, 0), count: sections.count)
    }

    private static func section(highPass: Bool, frequency: Double, q: Double, rate: Double) -> (b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        let w = 2 * Double.pi * frequency / rate, alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        if highPass { return ((1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0) }
        return ((1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0)
    }

    mutating func add(_ sample: Double) {
        var x = sample
        for index in sections.indices {
            let s = sections[index]
            let y = s.b0 * x + state[index].0
            state[index].0 = s.b1 * x - s.a1 * y + state[index].1
            state[index].1 = s.b2 * x - s.a2 * y
            x = y
        }
        sum += x * x
        count += 1
        if count == frame {
            levels.append(10 * log10(sum / Double(frame) + 1e-12))
            sum = 0; count = 0
        }
    }
}

/// Chooses how much Voice Isolation an echoey recording gets.
///
/// Measured through Final Cut itself (an export of the same recordings at several Amounts, read at the same phrase
/// endings, `Tools/qa/echo-notes.md`): 0.15 s after a phrase the sound is 3.5 dB further down at Amount 25, 6.8 dB at
/// 45 and 9.5 dB at 70, which is 13.3 dB for every tenfold of the Amount. So the Amount follows from how many dB the
/// fall after a phrase is short of a dry recording's.
enum EchoPlanner {
    /// Phrase endings needed before a recording's own figure is believed.
    static let fewest = 6
    /// The fall after 150 ms of a recording that does not sound echoey. The user's older room: -43 to -50.
    static let dry = -44.0
    /// A shortfall under this is left alone.
    static let least = 3.0
    /// From this shortfall on the middle preset is suggested, under it the light one.
    static let clear = 6.0
    /// The Amounts suggested. The user listened to copies of a project from a room 10 dB short at 25, 45 and 70, heard
    /// little between them and chose 45 (2026-12-19). 70 is offered on the screen and never suggested.
    static let light = 25, middle = 45

    /// How many dB further down the sound is 0.15 s after a phrase, with Voice Isolation at an Amount.
    static func gain(amount: Int) -> Double { amount < 15 ? 0 : 13.3 * log10(Double(amount)) - 15.1 }

    /// A slide under this, from 100 to 200 ms after a phrase, is background sound holding the level up, not echo.
    /// Measured on the user's folders: shops and streets 2 to 5 dB, rooms 11 to 18.
    static let steady = 6.0

    /// What a set of recordings needs.
    enum Verdict: Equatable {
        /// Too few phrase endings to say.
        case unknown
        /// Falls like a dry room.
        case dry
        /// Held up by steady background sound. Voice Isolation would take that away too, which nobody asked for.
        case background
        /// Echoey: this Amount of Voice Isolation makes up the shortfall.
        case echo(Int)
    }

    static func verdict(_ reading: EchoReading) -> Verdict {
        guard let fall = reading.fall, let slide = reading.slide else { return .unknown }
        let wanted = amount(for: fall)
        if wanted == 0 { return .dry }
        return slide < steady ? .background : .echo(wanted)
    }

    /// The Amount suggested for a fall after 150 ms: none for a dry recording, the light preset for a room a little
    /// short of dry, the middle one from there on.
    static func amount(for fall: Double) -> Int {
        let short = fall - dry
        guard short >= least else { return 0 }
        return short < clear ? light : middle
    }

    /// The fall to expect after Voice Isolation at an Amount.
    static func expected(_ fall: Double, amount: Int) -> Double { fall - gain(amount: amount) }
}
