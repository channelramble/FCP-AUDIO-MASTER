import AVFoundation
import os
import UniformTypeIdentifiers

/// Reads the sound of files for everything here that measures it or listens to it: track by track, piece by piece, each read on a
/// thread of its own.
///
/// Reading waits on the system's decoder. Swift runs tasks on one thread per processor core, and when every one of those waits here
/// the decoder never answers: the whole run stops. So a read gets another thread (`apart`). The system gives out 64 of them, and
/// with all 64 waiting nothing moves again: keep the number of reads going at once small. The balance runs eight.
///
/// The system can also stop handing out sound for good. On macOS 27.2 about one read in some hundred thousand never came back, and
/// after it none that had to be decoded in the same program. Up to 3.4.2 a balance then ran on until the helper was killed.
/// Now every read shows when it was given something. Once one has been given nothing for a minute, nobody waits any longer, and
/// the helper has to be started anew (`isStuck`).
///
/// The same fault can end the program instead: once in 650,000 reads, and nothing here prevents that. Both happen in the queue the
/// system decodes with (`AudioQueue`). Packets that are read as they are do not pass through it.
enum SoundReader {
    /// How many seconds a read may go without being given anything. The checks set less.
    static var patience = 60.0
    /// Gets the next piece from the system. The checks put something in its place that does not come back.
    static var next: (AVAssetReaderTrackOutput) -> CMSampleBuffer? = { $0.copyNextSampleBuffer() }

    /// The system hands out no more sound. Every command that has to hear something ends with this before it changes anything.
    struct Standstill: LocalizedError {
        var errorDescription: String? { "macOS stopped handing out sound, so nothing was changed. Choose the command again." }
    }

    /// Whether a read did not come back. No other will in this program. Only the checks, which go on all the same, set it.
    static var isStuck: Bool {
        get { state.withLockUnchecked { $0.isStuck } }
        set { state.withLockUnchecked { $0.isStuck = newValue } }
    }

    /// How many reads are under way. A read that a stop left behind is one until it ends. The checks wait for that.
    static var underWay: Int { state.withLockUnchecked { $0.reads.count } }

    /// Ends a run that was not given everything it asked for. Without a look here it would take the rest for files that cannot be
    /// read, or for silence, and go on.
    static func check() throws { if isStuck { throw Standstill() } }

    private struct State {
        /// The reads under way: for how many turns of the clock each was given nothing, whether anybody still waits for it, and
        /// how the one who does is told that nothing comes.
        var reads = [Int: (quiet: Int, isWanted: Bool, giveUp: () -> Void)]()
        var begun = 0, isStuck = false, clock: DispatchSourceTimer?
    }
    private static let state = OSAllocatedUnfairLock(uncheckedState: State())
    private static let clocks = DispatchQueue(label: "SoundReader.clock")

    /// Does `work` on a thread of its own and waits for it. Nil when nothing comes any more (`isStuck`), and at once when the run is
    /// stopped. `work` asks before every piece whether it is to go on. That is also how it shows that it was given the last one.
    static func apart<Value: Sendable>(_ work: @escaping @Sendable (_ goesOn: () -> Bool) -> Value) async -> Value? {
        // A stream, because it can be ended by whoever comes first, the read, the clock or a stop, and by the others after that.
        let (results, said) = AsyncStream.makeStream(of: Value.self)
        guard !Task.isCancelled, let number = begin(giveUp: { said.finish() }) else { return nil }
        DispatchQueue.global(qos: .userInitiated).async {
            // The system's reader has to be gone before this counts as over: it was seen to stand still while it was cleared away.
            let value = autoreleasepool { work { goesOn(number) } }
            end(number)
            said.yield(value)
            said.finish()
        }
        for await value in results { return value }
        // Nobody waits any more. A read that still goes on ends at its next piece, and stays under the clock until then.
        state.withLockUnchecked { $0.reads[number]?.isWanted = false }
        return nil
    }

    private static func begin(giveUp: @escaping () -> Void) -> Int? {
        state.withLockUnchecked { state in
            guard !state.isStuck else { return nil }
            state.begun += 1
            state.reads[state.begun] = (0, true, giveUp)
            if state.clock == nil {
                // Turns are counted, and not the time of day: a Mac that was asleep, or too busy for this program, is not stuck.
                let clock = DispatchSource.makeTimerSource(queue: clocks)
                clock.schedule(deadline: .now() + patience / 12, repeating: patience / 12)
                clock.setEventHandler { turn() }
                clock.activate()
                state.clock = clock
            }
            return state.begun
        }
    }

    private static func goesOn(_ number: Int) -> Bool {
        state.withLockUnchecked { state in
            state.reads[number]?.quiet = 0
            return state.reads[number]?.isWanted ?? false
        }
    }

    private static func end(_ number: Int) {
        state.withLockUnchecked { state in
            state.reads[number] = nil
            if state.reads.isEmpty { state.clock?.cancel(); state.clock = nil }
        }
    }

    /// One turn of the clock.
    private static func turn() {
        let waiting = state.withLockUnchecked { state -> [() -> Void] in
            for number in state.reads.keys { state.reads[number]!.quiet += 1 }
            // The first turn may come right after the last piece.
            guard state.reads.values.contains(where: { $0.quiet > 12 }) else { return [] }
            let waiting = state.reads.values.map(\.giveUp)
            state.clock?.cancel()
            (state.isStuck, state.reads, state.clock) = (true, [:], nil)
            return waiting
        }
        for giveUp in waiting { giveUp() }
    }

    /// Opens a file whose sound is to be read.
    ///
    /// An MP3, a raw AAC file and a FLAC do not say where in them each moment lies, and the system goes by their size. In recordings
    /// of 20 to 40 minutes, quiet at first and loud later, that was up to 29 s off. Told to be exact it looks, at every read: 0.05 s
    /// for 40 minutes of MP3, 0.15 s for raw AAC. An .m4a and a .wav hold a table of it and are read as fast as before.
    ///
    /// Films are opened that way only for an edit (`exact`), which reads each recording once. Most hold a table as well. A camera's
    /// .mts has time stamps instead and is read from the right place without it, but the look goes through the whole file: 0.12 s for
    /// 290 MB that were in memory already, and gigabytes on a hard drive would take half a minute, for every clip.
    static func open(_ file: URL, exact: Bool = false) -> AVURLAsset {
        let isSound = UTType(filenameExtension: file.pathExtension)?.conforms(to: .audio) == true
        // Left out, not `false`: with that a .wav, an .aiff or a .caf cannot be opened at all.
        return AVURLAsset(url: file, options: exact || isSound ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil)
    }

    /// How many channels the sound has. Nil for several tracks, for one whose format changes on the way, and for one that says it
    /// has none: asked for 0 channels, the system does not refuse, it ends the program.
    static func channels(of tracks: [AVAssetTrack]) async -> Int? {
        guard tracks.count == 1, let formats = try? await tracks[0].load(.formatDescriptions), formats.count == 1,
              let count = formats[0].audioStreamBasicDescription?.mChannelsPerFrame, count > 0 else { return nil }
        return Int(count)
    }

    /// The sound of a stretch. One track comes with this many `channels`, or with all it has when that is nil. Several tracks are
    /// added up to one channel, each turned down to `volume` first.
    static func sound(of tracks: [AVAssetTrack], in asset: AVAsset, range: CMTimeRange?, channels: Int?, volume: Float = 1) throws -> any SoundSource {
        guard tracks.count > 1 else { return try SoundTrack<Int16>(tracks[0], of: asset, in: range, channels: channels) }
        return try SoundMix(tracks, of: asset, in: range, volume: volume)
    }
}

/// Hands out sound piece by piece, as samples of 16 bits.
protocol SoundSource {
    /// Samples a second and channels. Known as soon as the first piece is there.
    var rate: Double { get }
    var channels: Int { get }
    /// The next samples, the channels side by side. Nil at the end.
    func next() -> [Int16]?
    /// Whether everything that was asked for has come.
    var isComplete: Bool { get }
}

/// The sound of one track of a file. `Sample` is `Int16`, or `Float` where there is still something to be done to it.
final class SoundTrack<Sample> {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private(set) var rate = 0.0
    private(set) var channels = 1

    /// Without `channels` they all come, and without `rate` the sound comes at the one it was recorded at. The balance has it that
    /// way: asked to change the rate, the system gives slightly different samples on every read, and a different peak with them.
    init(_ track: AVAssetTrack, of asset: AVAsset, in range: CMTimeRange?, channels: Int? = nil, rate: Double? = nil) throws {
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: MemoryLayout<Sample>.size * 8,
            AVLinearPCMIsFloatKey: Sample.self == Float.self, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        settings[AVNumberOfChannelsKey] = channels
        settings[AVSampleRateKey] = rate
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { throw AVError(.decoderNotFound) }
        reader.add(output)
        if let range { reader.timeRange = range }
        guard reader.startReading() else { throw reader.error ?? AVError(.unknown) }
    }

    deinit { if reader.status == .reading { reader.cancelReading() } }

    /// The next samples, the channels side by side. Nil at the end.
    func next() -> [Sample]? {
        while let buffer = SoundReader.next(output) {
            if let format = buffer.formatDescription?.audioStreamBasicDescription, format.mSampleRate > 0 {
                (rate, channels) = (format.mSampleRate, max(1, Int(format.mChannelsPerFrame)))
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Sample>.size
            guard count > 0 else { continue }
            let samples = [Sample](unsafeUninitializedCapacity: count) { space, filled in
                let copied = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Sample>.size, destination: space.baseAddress!)
                filled = copied == kCMBlockBufferNoErr ? count : 0
            }
            if !samples.isEmpty { return samples }
        }
        return nil
    }

    var isComplete: Bool { reader.status == .completed }
    /// Why not everything came.
    var fault: Error? { reader.error }
}

extension SoundTrack: SoundSource where Sample == Int16 {}

/// Several tracks of a file as one channel, each turned down to `volume` and then added up.
///
/// The system has a mixer for that (`AVAssetReaderAudioMixOutput`), and up to 3.4.2 it was used, also to bring one track down to
/// one channel. On macOS 27.2 it can take the whole program down: with a film of four AAC tracks 5 times in 1,600 reads of 20 s, one
/// at a time. Track by track not one of 4,700 such reads did, eight at a time. The samples are the same ones: of ten million
/// compared, some 700 differed by the last bit. Two kinds of sound come out better. The mixer put 44.1 kHz beside 48 kHz 0.3 ms
/// late, and of HE-AAC with one channel it left out the upper half of the band: peaks were up to 1 dB too low.
final class SoundMix: SoundSource {
    private let tracks: [SoundTrack<Float>]
    private let volume: Float
    /// What each track has given and is not added up yet, before and after it was brought to the common rate.
    private var given: [[Float]], ready: [[Float]]
    /// For the tracks with a lower rate than the highest.
    private let converters: [AVAudioConverter?]
    let rate: Double
    let channels = 1

    init(_ tracks: [AVAssetTrack], of asset: AVAsset, in range: CMTimeRange?, volume: Float) throws {
        let sounds = try tracks.map { try SoundTrack<Float>($0, of: asset, in: range, channels: 1) }
        // Only with its first piece a track says what rate it comes at.
        given = sounds.map { $0.next() ?? [] }
        ready = sounds.map { _ in [] }
        let highest = sounds.map(\.rate).max() ?? 0
        converters = sounds.map { sound in
            guard sound.rate > 0, sound.rate != highest, let from = SoundMix.format(sound.rate), let to = SoundMix.format(highest) else { return nil }
            return AVAudioConverter(from: from, to: to)
        }
        (self.tracks, self.volume, rate) = (sounds, volume, highest)
    }

    private static func format(_ rate: Double) -> AVAudioFormat? { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: true) }

    func next() -> [Int16]? {
        for index in tracks.indices where ready[index].isEmpty { ready[index] = more(of: index) }
        // A track that has ended is silent from there on.
        guard let count = ready.filter({ !$0.isEmpty }).map(\.count).min() else { return nil }
        var sum = [Float](repeating: 0, count: count)
        for index in tracks.indices where !ready[index].isEmpty {
            ready[index].withUnsafeBufferPointer { track in for place in 0..<count { sum[place] += track[place] * volume } }
            ready[index].removeFirst(count)
        }
        return sum.map { Int16(max(-32768, min(32767, ($0 * 32768).rounded(.toNearestOrAwayFromZero)))) }
    }

    var isComplete: Bool { tracks.allSatisfy(\.isComplete) }

    /// The next samples of a track, at the common rate. None at its end.
    private func more(of index: Int) -> [Float] {
        func piece() -> [Float] {
            defer { given[index] = [] }
            return given[index].isEmpty ? tracks[index].next() ?? [] : given[index]
        }
        guard let converter = converters[index] else { return piece() }
        // Asked for its format while it converts, the converter waits for itself and the program ends.
        let format = converter.inputFormat
        guard let made = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 8192) else { return [] }
        converter.convert(to: made, error: nil) { _, status in
            let samples = piece()
            guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { status.pointee = .endOfStream; return nil }
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(from: samples, count: samples.count)
            status.pointee = .haveData
            return buffer
        }
        return Array(UnsafeBufferPointer(start: made.floatChannelData![0], count: Int(made.frameLength)))
    }
}
