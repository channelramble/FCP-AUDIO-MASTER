import AVFoundation

/// Measured loudness of one stretch of a media file, in decibels relative to full scale.
struct ClipLevels {
    /// Which side a stereo clip's sound is on, when the other side is silent.
    enum Side: String { case left, right }

    /// Loudest single sample in any channel. This is what Final Cut's meters would show at their highest.
    var peak: Double
    /// Peak with the loudest thousandth of samples ignored, so one click does not decide.
    var trimmedPeak: Double
    /// Peak with the loudest hundredth of a second of samples ignored: the crests of clicks, taps and plosives.
    /// Those crests last well under a thousandth of a second each. Clipping them cannot be heard, and holding a
    /// whole clip down to keep them whole leaves its speech far too quiet. Nil when not measured.
    var sustainedPeak: Double?
    /// The peak that must stay under the ceiling.
    var guardedPeak: Double { sustainedPeak ?? peak }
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
    /// The level of each twentieth of a second, in order. Used to find the stretches of speech inside a clip.
    var windows = [Float]()
    /// True for a file with a single channel, which Final Cut plays on both sides at half strength.
    var oneChannel = false
    /// Which tracks of the file were measured, for measuring parts of the same stretch again.
    var tracks: LevelMeter.Tracks?
    /// Seconds one entry of `windows` covers.
    static let window = 0.05

    /// How much of the sound sits in the voice range, in decibels relative to its overall level. Higher crowds speech more.
    var presence: Double? { voice.map { $0 - loud } }

    /// Speech rises and falls. Steady noise does not.
    var soundsLikeSpeech: Bool { (loud - floor >= 9 || count < 10) && loud > -48 }
}

extension ClipLevels {
    /// These levels as Final Cut plays a file that has one channel: on both sides, each at half strength.
    ///
    /// Measured on an export of a stereo project: a one-channel clip arrives 6.02 dB lower in each channel than it is in
    /// its file, a clip with two matching channels arrives unchanged. So the peaks are 6 dB lower than the file's, and
    /// the loudness, which adds the two sides, 3 dB lower.
    var playedFromOneChannel: ClipLevels {
        let half = 20 * log10(0.5), both = 10 * log10(0.5)
        var played = self
        played.peak += half
        played.trimmedPeak += half
        played.sustainedPeak = sustainedPeak.map { $0 + half }
        played.loud += both
        played.floor += both
        played.voice = voice.map { $0 + both }
        played.windows = windows.map { $0 + Float(both) }
        played.oneChannel = true
        return played
    }
}

/// Measures sound as it arrives, one frame at a time, so a long clip never has to be held in memory.
struct LevelAccumulator {
    /// The filters and running totals of one channel.
    private struct Channel {
        var previousIn = 0.0, previousOut = 0.0
        var hx1 = 0.0, hx2 = 0.0, hy1 = 0.0, hy2 = 0.0, lx1 = 0.0, lx2 = 0.0, ly1 = 0.0, ly2 = 0.0
        var tx1 = 0.0, tx2 = 0.0, ty1 = 0.0, ty2 = 0.0, ux1 = 0.0, ux2 = 0.0, uy1 = 0.0, uy2 = 0.0
        var highest = 0
        var power = 0.0
    }
    private typealias Section = (b0: Double, b1: Double, b2: Double, a1: Double, a2: Double)

    /// Samples per second.
    let rate: Double
    private let window: Int
    private let rumble: Double
    private let high: Section, low: Section
    /// Loudness counts sound up to about 8 kHz, which is where the levels the balancer aims for were set.
    /// Peaks are taken from the whole signal. Nil when the audio holds nothing above that anyway.
    private let top: Section?
    private var channels: [Channel]
    /// How many samples of each size each channel has had, to find peaks without keeping the samples.
    private var counts: [Int]
    private var frames = 0
    private var sum = 0.0, bandSum = 0.0, filled = 0
    private var powers = [Double](), bandPowers = [Double]()
    private var product = 0.0, held = 0.0
    private static let sizes = 32770

    init(rate: Double, channels count: Int) {
        self.rate = rate
        window = max(1, Int((rate / 20).rounded()))
        // A one-pole high-pass at 120 Hz keeps handling noise and rumble out of the loudness figure.
        rumble = 1 / (1 + 2 * Double.pi * 120 / rate)
        high = Self.section(highPass: true, cutoff: 300, rate: rate)
        low = Self.section(highPass: false, cutoff: min(3400, rate * 0.45), rate: rate)
        top = rate > 17_000 ? Self.section(highPass: false, cutoff: 7600, rate: rate) : nil
        channels = [Channel](repeating: Channel(), count: max(1, count))
        counts = [Int](repeating: 0, count: Self.sizes * max(1, count))
    }

    /// One second-order Butterworth filter section, as its five coefficients.
    private static func section(highPass: Bool, cutoff: Double, rate: Double) -> Section {
        let w = 2 * Double.pi * cutoff / rate, c = cos(w), alpha = sin(w) / (2 * 0.70710678)
        let a0 = 1 + alpha
        let b: [Double] = highPass ? [(1 + c) / 2, -(1 + c), (1 + c) / 2] : [(1 - c) / 2, 1 - c, (1 - c) / 2]
        return (b[0] / a0, b[1] / a0, b[2] / a0, -2 * c / a0, (1 - alpha) / a0)
    }

    /// Takes one sample, between -1 and 1, of one channel.
    @inline(__always) private mutating func take(_ x: Double, channel index: Int) {
        let size = min(Self.sizes - 1, Int(abs(x) * 32768))
        counts[index * Self.sizes + size] += 1
        var channel = channels[index]
        if size > channel.highest { channel.highest = size }
        channel.power += x * x
        // Everything from 120 Hz to about 8 kHz. The top is cut by two filter sections in a row, for a steep edge.
        var y = rumble * (channel.previousOut + x - channel.previousIn)
        channel.previousIn = x
        channel.previousOut = y
        if let top {
            let t = top.b0 * y + top.b1 * channel.tx1 + top.b2 * channel.tx2 - top.a1 * channel.ty1 - top.a2 * channel.ty2
            channel.tx2 = channel.tx1; channel.tx1 = y; channel.ty2 = channel.ty1; channel.ty1 = t
            let u = top.b0 * t + top.b1 * channel.ux1 + top.b2 * channel.ux2 - top.a1 * channel.uy1 - top.a2 * channel.uy2
            channel.ux2 = channel.ux1; channel.ux1 = t; channel.uy2 = channel.uy1; channel.uy1 = u
            y = u
        }
        sum += y * y
        // The 300 to 3400 Hz band a voice lives in.
        let h = high.b0 * x + high.b1 * channel.hx1 + high.b2 * channel.hx2 - high.a1 * channel.hy1 - high.a2 * channel.hy2
        channel.hx2 = channel.hx1; channel.hx1 = x; channel.hy2 = channel.hy1; channel.hy1 = h
        let l = low.b0 * h + low.b1 * channel.lx1 + low.b2 * channel.lx2 - low.a1 * channel.ly1 - low.a2 * channel.ly2
        channel.lx2 = channel.lx1; channel.lx1 = h; channel.ly2 = channel.ly1; channel.ly1 = l
        bandSum += l * l
        channels[index] = channel
        if index == 0 { held = x } else if index == 1 { product += held * x }
    }

    /// Closes a frame: one sample from every channel has been taken.
    @inline(__always) private mutating func endFrame() {
        frames += 1
        filled += 1
        if filled == window {
            // Loudness adds the channels' power.
            powers.append(sum / Double(window))
            bandPowers.append(bandSum / Double(window))
            sum = 0
            bandSum = 0
            filled = 0
        }
    }

    /// Takes 16-bit samples with the channels interleaved, as the system hands them over.
    mutating func add(interleaved samples: UnsafeBufferPointer<Int16>) {
        let count = channels.count
        var index = 0
        while index + count <= samples.count {
            for channel in 0..<count { take(Double(samples[index + channel]) / 32768, channel: channel) }
            endFrame()
            index += count
        }
    }

    /// Takes samples between -1 and 1, one array per channel.
    mutating func add(_ sound: [[Float]]) {
        guard sound.count == channels.count, let length = sound.map(\.count).min() else { return }
        for frame in 0..<length {
            for channel in sound.indices { take(Double(sound[channel][frame]), channel: channel) }
            endFrame()
        }
    }

    /// The levels of everything taken so far. Nil when that is less than a fortieth of a second.
    func finish() -> ClipLevels? {
        guard rate >= 4000, frames >= Int(rate * 0.025) else { return nil }
        // Peaks are per channel, as a meter shows them: the highest channel decides.
        // The trimmed peak ignores the loudest thousandth of a channel's samples.
        var peak = 0.0, trimmed = 0.0, sustained = 0.0
        let rank = min(frames - 1, Int(Double(frames) * 0.999))
        // The sustained peak sets aside a hundredth of a second of the loudest samples, however long the sound is.
        let brief = max(0, frames - 1 - Int(rate * 0.01))
        for (index, channel) in channels.enumerated() {
            peak = max(peak, Double(channel.highest) / 32768)
            var seen = 0, size = 0
            while size < channel.highest, seen + counts[index * Self.sizes + size] <= min(rank, brief) { seen += counts[index * Self.sizes + size]; size += 1 }
            let lower = size
            while size < channel.highest, seen + counts[index * Self.sizes + size] <= max(rank, brief) { seen += counts[index * Self.sizes + size]; size += 1 }
            trimmed = max(trimmed, Double(rank <= brief ? lower : size) / 32768)
            sustained = max(sustained, Double(brief <= rank ? lower : size) / 32768)
        }

        var levels = powers.map { LevelMeter.decibels($0.squareRoot()) }
        if levels.isEmpty { levels.append(LevelMeter.decibels((sum / Double(max(filled, 1))).squareRoot())) }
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

        var bandLevels = bandPowers.map { LevelMeter.decibels($0.squareRoot()) }
        bandLevels.sort()
        let voice = bandLevels.isEmpty ? nil : bandLevels[min(bandLevels.count - 1, Int(Double(bandLevels.count) * 0.9))]

        var result = ClipLevels(peak: LevelMeter.decibels(peak), trimmedPeak: LevelMeter.decibels(trimmed), loud: loud, floor: floor, count: levels.count, spread: spread, voice: voice)
        result.sustainedPeak = LevelMeter.decibels(sustained)
        result.windows = levels.map { Float($0) }
        if channels.count == 2 {
            // How the two channels relate over the whole stretch.
            let left = channels[0].power, right = channels[1].power
            let audible = 1e-7 * Double(frames)
            if left > audible || right > audible {
                if right < left / 100 { result.side = .left } else if left < right / 100 { result.side = .right }
                else if product / (left * right).squareRoot() < -0.6 { result.outOfPhase = true }
            }
        }
        return result
    }
}

enum LevelMeter {
    /// What came of measuring a stretch of a file.
    enum Reading {
        case measured(ClipLevels)
        /// The file could be read. It has no sound there.
        case nothing
        /// The file is there and could not be read: macOS keeps the helper out of its folder, it is damaged, or it is in a
        /// format macOS has no decoder for.
        case unreadable
    }

    /// Which of a file's audio tracks are measured: every one, mixed, or only one of them (`tracks(of:in:)`).
    enum Tracks: Equatable {
        case all
        case one(CMPersistentTrackID)
    }

    /// Measures a stretch of a file's audio. Nil when the file has no sound there, or could not be read.
    static func levels(of url: URL, from start: Double, duration: Double, tracks: Tracks? = nil) async -> ClipLevels? {
        if case .measured(let levels) = await read(url, from: start, duration: duration, tracks: tracks) { return levels }
        return nil
    }

    /// Measures a stretch of a file's audio, and tells a file with no sound there from one that could not be read. Until
    /// 3.4.2 the two were the same to the balance, which reported a whole folder it had no access to as silence.
    ///
    /// The audio is read at the file's own sample rate. Asking the system to change the rate gives slightly
    /// different samples on every read, and a different peak with them.
    /// One track keeps its channels apart, however many it has. Several tracks are mixed to one channel, but a track that
    /// holds no sound does not count: with one left, the file is measured as if it had that track alone. `which` says so for
    /// a file several clips are cut from (`tracks(in:)`). Without it only this stretch decides.
    /// A file with a single channel is reported the way Final Cut plays it (`ClipLevels.playedFromOneChannel`).
    static func read(_ url: URL, from start: Double, duration: Double, tracks which: Tracks? = nil) async -> Reading {
        let asset = AVURLAsset(url: url)
        guard var tracks = try? await asset.loadTracks(withMediaType: .audio) else { return .unreadable }
        guard !tracks.isEmpty else { return .nothing }
        let range = range(from: start, duration: duration)
        var used = Tracks.all
        if tracks.count > 1 {
            if let which { used = which } else { used = await sounding(tracks, of: asset, in: [range]) }
            if case .one(let id) = used, let track = tracks.first(where: { $0.trackID == id }) { tracks = [track] }
        }
        guard let reader = try? AVAssetReader(asset: asset) else { return .unreadable }
        // Mixing two channels into one adds them. Two matching channels then read 3 dB high and clip, one-sided sound
        // reads 3 dB low, and channels that are out of phase read as silence. So a stereo file is measured per channel.
        // One channel in one track: Final Cut plays it on both sides at half strength.
        var stereo = false, single = false, many = false
        if tracks.count == 1, let formats = try? await tracks[0].load(.formatDescriptions), formats.count == 1,
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(formats[0]) {
            stereo = description.pointee.mChannelsPerFrame == 2
            single = description.pointee.mChannelsPerFrame == 1
            many = description.pointee.mChannelsPerFrame > 2
        }
        let count = stereo ? 2 : 1
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: count,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        // More than two channels in one track, as a field recorder writes them: each is measured on its own, like the two
        // of a stereo file. Asked to mix them into one, the system keeps the first channel and drops the rest, unless the
        // file names a loudspeaker for each. Until 3.4.2 it was asked to, so a voice on any other channel read as silence
        // and its clip was left alone. Without a number of channels in the settings they all come as they are.
        if many { settings[AVNumberOfChannelsKey] = nil }
        let output: AVAssetReaderOutput
        if stereo || many {
            output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings)
        } else {
            let mixed = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
            if tracks.count > 1 {
                // Several tracks are added together. Two tracks carrying the same voice would read 6 dB high and clip,
                // so each is turned down by the number of tracks first.
                let mix = AVMutableAudioMix()
                mix.inputParameters = tracks.map { track in
                    let parameters = AVMutableAudioMixInputParameters(track: track)
                    parameters.setVolume(1 / Float(tracks.count), at: .zero)
                    return parameters
                }
                mixed.audioMix = mix
            }
            output = mixed
        }
        guard reader.canAdd(output) else { return .unreadable }
        reader.add(output)
        reader.timeRange = range
        // Keep the number of reads going at once small: the caller runs eight. The system gives out 64 of these
        // threads, and with all 64 waiting here nothing moves again.
        // Reading waits on the system's decoder. Swift runs tasks on one thread per processor core, and when every
        // one of those threads waits here the decoder never answers: the whole run stops. So wait on another thread.
        nonisolated(unsafe) let source = reader, samples = output
        let one = single, channels = many ? nil : count, chosen = used
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var reading = drain(source, samples, channels: channels)
                if case .measured(var levels) = reading {
                    if one { levels = levels.playedFromOneChannel }
                    levels.tracks = chosen
                    reading = .measured(levels)
                }
                continuation.resume(returning: reading)
            }
        }
    }

    /// Which tracks count, for every file with something to measure in it. Settled once for all the stretches that are used
    /// of a file: a clip cut where the second microphone is silent must not be measured, and set, in another way than the
    /// clip before it from the same recording.
    static func tracks(in stretches: [(url: URL, start: Double, duration: Double)]) async throws -> [URL: Tracks] {
        var files = [(url: URL, ranges: [CMTimeRange])](), places = [URL: Int]()
        for stretch in stretches {
            if places[stretch.url] == nil { places[stretch.url] = files.count; files.append((stretch.url, [])) }
            files[places[stretch.url]!].ranges.append(range(from: stretch.start, duration: stretch.duration))
        }
        var found = [URL: Tracks]()
        try await withThrowingTaskGroup(of: (URL, Tracks).self) { group in
            var next = 0
            func add() {
                guard next < files.count else { return }
                let file = files[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    let asset = AVURLAsset(url: file.url)
                    guard let tracks = try? await asset.loadTracks(withMediaType: .audio), tracks.count > 1 else { return (file.url, .all) }
                    let used = await sounding(tracks, of: asset, in: file.ranges)
                    // Stopped on the way, it has not looked at everything.
                    try Task.checkCancellation()
                    return (file.url, used)
                }
            }
            for _ in 0..<8 { add() }
            for try await (url, tracks) in group { found[url] = tracks; add() }
        }
        return found
    }

    private static func range(from start: Double, duration: Double) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 48_000), duration: CMTime(seconds: max(duration, 0.01), preferredTimescale: 48_000))
    }

    /// The one track of several that holds sound in these stretches, or all of them when two or more do, or none.
    ///
    /// A camera or recorder writes a track for every input, also for those with nothing plugged in. Until 3.4.2 the silent
    /// ones counted when the tracks were turned down before mixing them: one microphone beside three empty inputs read
    /// 9 dB too quiet and was given far too high an Amount. Only files with several tracks come here, and as soon as a
    /// second track with sound turns up the looking stops: some 8 ms a clip for two live microphones.
    private static func sounding(_ tracks: [AVAssetTrack], of asset: AVAsset, in ranges: [CMTimeRange]) async -> Tracks {
        var only: AVAssetTrack?
        for track in tracks {
            nonisolated(unsafe) let asset = asset, track = track
            // Off Swift's own threads, as for every read (see `read`), and one stretch at a time: half an hour of recording
            // with empty inputs takes seconds, and a run that is stopped must not wait for that.
            var sounds = false
            for range in ranges where !sounds {
                if Task.isCancelled { return .all }
                sounds = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: holdsSound(track, of: asset, in: range)) }
                }
            }
            guard sounds else { continue }
            if only != nil { return .all }
            only = track
        }
        return only.map { .one($0.trackID) } ?? .all
    }

    /// Whether a track holds sound in a stretch: more than -70 dB on the whole, the line under which one side of a stereo
    /// clip counts as silent too. An input with nothing plugged in is not always quite empty, it can carry a faint hiss.
    /// A track that cannot be read by itself counts as sound, so the tracks are then mixed as before.
    private static func holdsSound(_ track: AVAssetTrack, of asset: AVAsset, in range: CMTimeRange) -> Bool {
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        guard let reader = try? AVAssetReader(asset: asset), reader.canAdd(output) else { return true }
        reader.add(output)
        reader.timeRange = range
        guard reader.startReading() else { return true }
        var power = 0.0, frames = 0, whole = 0.0
        while let buffer = output.copyNextSampleBuffer() {
            if whole == 0, let format = CMSampleBufferGetFormatDescription(buffer), let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                whole = range.duration.seconds * description.pointee.mSampleRate
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var chunk = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            guard chunk.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }) == kCMBlockBufferNoErr else { continue }
            for sample in chunk { power += Double(sample) * Double(sample) }
            frames += CMSampleBufferGetNumSamples(buffer)
            // Loud enough already, even if nothing but silence follows.
            if whole > 0, power / (32768 * 32768) > 1e-7 * whole { reader.cancelReading(); return true }
        }
        return reader.status != .completed || power / (32768 * 32768) > 1e-7 * Double(frames)
    }

    /// `channels` is how many channels the samples come in. Nil goes by what the samples say themselves.
    private static func drain(_ reader: AVAssetReader, _ output: AVAssetReaderOutput, channels count: Int?) -> Reading {
        guard reader.startReading() else { return .unreadable }
        var meter: LevelAccumulator?
        var chunk = [Int16]()
        while let buffer = output.copyNextSampleBuffer() {
            if meter == nil, let format = CMSampleBufferGetFormatDescription(buffer), let description = CMAudioFormatDescriptionGetStreamBasicDescription(format),
               description.pointee.mSampleRate > 0 {
                meter = LevelAccumulator(rate: description.pointee.mSampleRate, channels: count ?? Int(description.pointee.mChannelsPerFrame))
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            if chunk.count < length / 2 { chunk = [Int16](repeating: 0, count: length / 2) }
            let copied = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            guard copied == kCMBlockBufferNoErr else { continue }
            chunk.withUnsafeBufferPointer { meter?.add(interleaved: UnsafeBufferPointer(rebasing: $0[0..<(length / 2)])) }
        }
        guard reader.status == .completed else { return .unreadable }
        return meter?.finish().map { .measured($0) } ?? .nothing
    }

    static func decibels(_ value: Double) -> Double { value > 0 ? max(-120, 20 * log10(value)) : -120 }

    /// Measures one channel of sound sampled 16,000 times a second.
    static func measure(_ samples: [Float]) -> ClipLevels? { measure([samples]) }

    /// Measures sound held in memory. Pass one array per channel, with samples between -1 and 1.
    static func measure(_ channels: [[Float]], rate: Double = 16_000) -> ClipLevels? {
        var meter = LevelAccumulator(rate: rate, channels: channels.count)
        meter.add(channels)
        return meter.finish()
    }
}
