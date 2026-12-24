import AVFoundation
import os
import UniformTypeIdentifiers

/// Reads the sound of files for everything here that measures it or listens to it: track by track, piece by piece, each read on a
/// thread of its own.
///
/// Reading waits on the system's decoder. Swift runs tasks on one thread per processor core, and when every one of those waits here
/// the decoder never answers: the whole run stops. So a read gets another thread (`apart`). The system gives a program 64 of them,
/// each track that is open takes one more while the system reads ahead in it, and with all 64 waiting nothing moves again. A film
/// with seven tracks was enough for that, read for eight clips at once. So only so many may be in use, and a read that would take
/// more waits for its turn (`places`).
///
/// The system can also stop handing out sound for good. On macOS 27.2 about one read in some hundred thousand never came back, and
/// after it none that had to be decoded in the same program. Up to 3.4.2 a balance then ran on until the helper was killed.
/// Now every read shows when it was given something. Once one has been given nothing for a minute, nobody waits any longer, and
/// the helper has to be started anew (`isStuck`).
///
/// The same fault can end the program instead. Both happen in the queue the system decodes with (`AudioQueue`), so sound that is not
/// compressed is kept away from it (`PlainSound`). What is compressed has to pass through.
enum SoundReader {
    /// How many of the system's threads all reads together may take: each one for itself, and one for every track it opens.
    static let places = 48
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

    /// How many reads are under way or wait for a place. A read that a stop left behind is one until it ends. The checks wait for that.
    static var underWay: Int { state.withLockUnchecked { $0.reads.count } }

    /// Ends a run that was not given everything it asked for. Without a look here it would take the rest for files that cannot be
    /// read, or for silence, and go on.
    static func check() throws { if isStuck { throw Standstill() } }

    private struct Read {
        /// How many threads it takes, and what starts it. That is gone once it has its places.
        let places: Int
        var start: (() -> Void)?
        /// How the one who waits for it is told that nothing comes.
        let giveUp: () -> Void
        /// For how many turns of the clock it was given nothing. Nil until it runs: with every processor core at work the system lets it
        /// wait for a thread, and that is no standstill.
        var quiet: Int?
        /// Whether anybody still waits for it.
        var isWanted = true
    }
    private struct State {
        var reads = [Int: Read](), begun = 0, isStuck = false, clock: DispatchSourceTimer?
    }
    private static let state = OSAllocatedUnfairLock(uncheckedState: State())
    private static let clocks = DispatchQueue(label: "SoundReader.clock")

    /// Does `work`, which opens this many `tracks`, on a thread of its own and waits for it. Nil when nothing comes any more
    /// (`isStuck`), and at once when the run is stopped. `work` asks before every piece whether it is to go on. That is also how it
    /// shows that it was given the last one.
    static func apart<Value: Sendable>(tracks: Int = 1, _ work: @escaping @Sendable (_ goesOn: () -> Bool) -> Value) async -> Value? {
        // A stream, because it can be ended by whoever comes first, the read, the clock or a stop, and by the others after that.
        let (results, said) = AsyncStream.makeStream(of: Value.self)
        guard !Task.isCancelled else { return nil }
        let number = begin(tracks, giveUp: { said.finish() }) { number in
            DispatchQueue.global(qos: .userInitiated).async {
                state.withLockUnchecked { $0.reads[number]?.quiet = 0 }
                // The system's reader has to be gone before this counts as over: it was seen to stand still while it was cleared away.
                let value = autoreleasepool { work { goesOn(number) } }
                change { $0.reads[number] = nil }
                said.yield(value)
                said.finish()
            }
        }
        guard let number else { return nil }
        for await value in results { return value }
        // Nobody waits any more. A read that still goes on ends at its next piece, and stays under the clock until then.
        change { if $0.reads[number]?.start == nil { $0.reads[number]?.isWanted = false } else { $0.reads[number] = nil } }
        return nil
    }

    private static func begin(_ tracks: Int, giveUp: @escaping () -> Void, start: @escaping (Int) -> Void) -> Int? {
        change { state in
            guard !state.isStuck else { return nil }
            state.begun += 1
            let number = state.begun
            state.reads[number] = Read(places: tracks + 1, start: { start(number) }, giveUp: giveUp)
            if state.clock == nil {
                // Turns are counted, and not the time of day: a Mac that was asleep, or too busy for this program, is not stuck.
                let clock = DispatchSource.makeTimerSource(queue: clocks)
                clock.schedule(deadline: .now() + patience / 12, repeating: patience / 12)
                clock.setEventHandler { turn() }
                clock.activate()
                state.clock = clock
            }
            return number
        }
    }

    /// Changes what is known of the reads, and starts those that have found their places by it. First come, first served, or a film
    /// with many tracks would wait for the end of all the others. One that takes more places than there are is read by itself.
    private static func change<Result>(_ work: (inout State) -> Result) -> Result {
        let (result, starts) = state.withLockUnchecked { state in
            let result = work(&state)
            if state.reads.isEmpty { state.clock?.cancel(); state.clock = nil }
            var taken = state.reads.values.reduce(0) { $0 + ($1.start == nil ? $1.places : 0) }, starts = [() -> Void]()
            for (number, read) in state.reads.sorted(by: { $0.key < $1.key }) {
                guard let start = read.start else { continue }
                guard taken == 0 || taken + read.places <= places else { break }
                taken += read.places
                state.reads[number]!.start = nil
                starts.append(start)
            }
            return (result, starts)
        }
        for start in starts { start() }
        return result
    }

    private static func goesOn(_ number: Int) -> Bool {
        state.withLockUnchecked { state in
            state.reads[number]?.quiet = 0
            return state.reads[number]?.isWanted ?? false
        }
    }

    /// One turn of the clock.
    private static func turn() {
        let waiting = state.withLockUnchecked { state -> [() -> Void] in
            for number in state.reads.keys { state.reads[number]!.quiet? += 1 }
            // The first turn may come right after the last piece.
            guard state.reads.values.contains(where: { $0.quiet ?? 0 > 12 }) else { return [] }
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
    /// Nil when the system decodes the sound.
    private let plain: PlainSound<Sample>?
    /// With plain sound: how much silence comes before what was read last.
    private var silence = 0, held: [Sample]?
    /// With plain sound: up to where it should come, and up to where it came.
    private var due = CMTime.zero, reached = CMTime.zero
    /// With plain sound that ended early: what the decoder makes of the rest.
    ///
    /// Where the copying of a film broke off, or the drive of a .wav is gone in the middle of it, sound taken as it lies in the file
    /// simply ends, as if all were well, and what is missing would pass for silence. The decoder does notice, so it has the last word.
    /// Tracks that only say too much about their length get nothing more from it, and no fault either.
    private lazy var rest: Result<SoundTrack, Error>? = {
        guard let plain, reader.status == .completed, (due - reached).seconds > 0.01 else { return nil }
        // From the middle of the first sample that is missing, which comes whole: at some rates no time falls quite on its beginning.
        let from = reached + CMTime(value: 1, timescale: CMTimeScale(plain.rate * 2))
        return Result { try SoundTrack(output.track, of: reader.asset, in: CMTimeRange(start: from, end: due), channels: asked, isDecoded: true) }
    }()
    /// As many channels as were asked for.
    private let asked: Int?
    private(set) var rate = 0.0
    private(set) var channels = 1

    /// Without `channels` they all come, and without `rate` the sound comes at the one it was recorded at. The balance has it that
    /// way: asked to change the rate, the system gives slightly different samples on every read, and a different peak with them.
    init(_ track: AVAssetTrack, of asset: AVAsset, in range: CMTimeRange?, channels: Int? = nil, rate: Double? = nil, isDecoded: Bool = false) throws {
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: MemoryLayout<Sample>.size * 8,
            AVLinearPCMIsFloatKey: Sample.self == Float.self, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        settings[AVNumberOfChannelsKey] = channels
        settings[AVSampleRateKey] = rate
        asked = channels
        plain = rate == nil && !isDecoded ? PlainSound(track, channels: channels) : nil
        if let plain {
            (self.rate, self.channels) = (plain.rate, plain.channels)
            silence = max(0, plain.samples(in: plain.start - (range?.start ?? .zero), rounded: .roundHalfAwayFromZero))
            due = min(range?.end ?? plain.end, plain.end)
            reached = min(max(range?.start ?? .zero, plain.start), due)
        }
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: plain == nil ? settings : nil)
        guard reader.canAdd(output) else { throw AVError(.decoderNotFound) }
        reader.add(output)
        if let range { reader.timeRange = range }
        guard reader.startReading() else { throw reader.error ?? AVError(.unknown) }
    }

    deinit { if reader.status == .reading { reader.cancelReading() } }

    /// The next samples, the channels side by side. Nil at the end.
    func next() -> [Sample]? {
        if let plain {
            while held == nil, let buffer = SoundReader.next(output) {
                held = plain.samples(SoundTrack.content(of: buffer), without: SoundTrack.trims(of: buffer))
                // The time in the track. What the buffer says otherwise is the time in the recording, and a trimmed film begins later there.
                let end = CMSampleBufferGetOutputPresentationTimeStamp(buffer) + CMSampleBufferGetOutputDuration(buffer)
                if held != nil, end.isNumeric { reached = max(reached, end) }
            }
            if held == nil { held = try? rest?.get().next() }
            // Without any sound in the stretch there is no silence either. The system's decoder has it that way too.
            guard let samples = held else { return nil }
            guard silence == 0 else {
                let count = min(silence, 8192)
                silence -= count
                return plain.silence(count)
            }
            held = nil
            return samples
        }
        while let buffer = SoundReader.next(output) {
            if let format = buffer.formatDescription?.audioStreamBasicDescription, format.mSampleRate > 0 {
                (rate, channels) = (format.mSampleRate, max(1, Int(format.mChannelsPerFrame)))
            }
            let samples: [Sample] = SoundTrack.content(of: buffer)
            if !samples.isEmpty { return samples }
        }
        return nil
    }

    private static func content<Unit>(of buffer: CMSampleBuffer) -> [Unit] {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return [] }
        let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Unit>.size
        guard count > 0 else { return [] }
        return [Unit](unsafeUninitializedCapacity: count) { space, filled in
            let copied = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Unit>.size, destination: space.baseAddress!)
            filled = copied == kCMBlockBufferNoErr ? count : 0
        }
    }

    /// How much at either end of a buffer does not belong to the stretch. Asked for something behind the end of a file, the system
    /// hands out its last sample, marked that way.
    private static func trims(of buffer: CMSampleBuffer) -> (CMTime, CMTime) {
        func trim(_ key: CFString) -> CMTime {
            guard let trim = CMGetAttachment(buffer, key: key, attachmentModeOut: nil), CFGetTypeID(trim) == CFDictionaryGetTypeID() else { return .zero }
            return CMTimeMakeFromDictionary((trim as! CFDictionary))
        }
        return (trim(kCMSampleBufferAttachmentKey_TrimDurationAtStart), trim(kCMSampleBufferAttachmentKey_TrimDurationAtEnd))
    }

    var isComplete: Bool {
        guard reader.status == .completed else { return false }
        switch rest {
        case nil: return true
        case .success(let rest): return rest.isComplete
        case .failure: return false
        }
    }
    /// Why not everything came.
    var fault: Error? {
        switch rest {
        case nil: return reader.error
        case .success(let rest): return rest.fault
        case .failure(let fault): return fault
        }
    }
}

/// Sound that is not compressed needs no decoder. It is taken as it lies in the file and brought into shape here.
///
/// So it never passes through the queue in which the system stands still or ends the program now and then: of 600,000 short reads of a
/// .wav that were decoded four ended it, and of 1.2 million taken this way none. The samples are the same ones, compared on a thousand
/// recordings.
private final class PlainSound<Sample> {
    let rate: Double, channels: Int
    /// Where in the track the sound begins, and where it ends. A phone's film often has none at first.
    let start: CMTime, end: CMTime
    /// Brings samples from the way they lie in the file to `Sample`.
    private let converter: AudioConverterRef
    /// How many channels lie in the file, and how many bytes a moment of them all takes.
    private let stored: Int, size: Int

    /// Nil for what has to be decoded: compressed sound, and also a track whose format changes, that is put together from several
    /// pieces or plays at another speed, and one of more than two channels that are to be joined. A camera's .mts too, which counts
    /// time in its own steps and not in samples: it does not say here that its sound begins late, only the first piece does.
    init?(_ track: AVAssetTrack, channels: Int?) {
        guard let formats = track.formatDescriptions as? [CMFormatDescription], formats.count == 1, var from = formats[0].audioStreamBasicDescription,
              from.mFormatID == kAudioFormatLinearPCM, from.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0, from.mFramesPerPacket == 1, from.mBytesPerFrame > 0, from.mSampleRate > 0,
              Double(track.naturalTimeScale) == from.mSampleRate,
              let piece = track.segments.last, !piece.isEmpty, track.segments.dropLast().allSatisfy(\.isEmpty), piece.timeMapping.source.duration == piece.timeMapping.target.duration
        else { return nil }
        (rate, stored, size) = (from.mSampleRate, Int(from.mChannelsPerFrame), Int(from.mBytesPerFrame))
        (start, end) = (piece.timeMapping.target.start, piece.timeMapping.target.end)
        self.channels = channels ?? stored
        guard stored > 0, self.channels == stored || (self.channels == 1 && stored == 2 && Sample.self == Float.self) else { return nil }
        var to = from, made: AudioConverterRef?
        to.mFormatFlags = kAudioFormatFlagIsPacked | (Sample.self == Float.self ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger)
        to.mBitsPerChannel = UInt32(MemoryLayout<Sample>.size * 8)
        to.mBytesPerFrame = UInt32(MemoryLayout<Sample>.size * stored)
        to.mBytesPerPacket = to.mBytesPerFrame
        guard AudioConverterNew(&from, &to, &made) == noErr, let made else { return nil }
        converter = made
    }

    deinit { AudioConverterDispose(converter) }

    func silence(_ count: Int) -> [Sample] {
        [Sample](unsafeUninitializedCapacity: count * channels) { space, filled in
            memset(space.baseAddress!, 0, count * channels * MemoryLayout<Sample>.size)
            filled = count * channels
        }
    }

    /// How many samples a time is. Worked out in fractions, as the decoder does it: in decimals one is missing now and then.
    func samples(in time: CMTime, rounded: CMTimeRoundingMethod) -> Int { Int(CMTimeConvertScale(time, timescale: CMTimeScale(rate), method: rounded).value) }

    /// What a buffer holds, without so much at its beginning and its end. Nil when nothing is left.
    func samples(_ content: [UInt8], without trims: (CMTime, CMTime)) -> [Sample]? {
        // Where a stretch begins between two samples a part of one is marked. The decoder keeps that one, and so does this.
        let all = content.count / size
        var first = samples(in: trims.0, rounded: .roundTowardZero), last = samples(in: trims.1, rounded: .roundTowardZero)
        // A piece of a film written in fragments can say that it is longer than it is. The decoder leaves it whole then.
        if first + last > all { (first, last) = (0, 0) }
        let count = all - first - last
        guard count > 0 else { return nil }
        let samples = [Sample](unsafeUninitializedCapacity: count * stored) { space, filled in
            var length = UInt32(count * stored * MemoryLayout<Sample>.size)
            let result = content.withUnsafeBytes { AudioConverterConvertBuffer(converter, UInt32(count * size), $0.baseAddress! + first * size, &length, space.baseAddress!) }
            filled = result == noErr ? Int(length) / MemoryLayout<Sample>.size : 0
        }
        guard !samples.isEmpty else { return nil }
        // Two channels as one, the way the system joins them.
        guard channels < stored, let both = samples as? [Float] else { return samples }
        return stride(from: 0, to: both.count - 1, by: 2).map { (both[$0] + both[$0 + 1]) * Float(0.5).squareRoot() } as? [Sample]
    }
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
        // From some 60 on the system stands still over a single read, and with it everything else.
        guard tracks.count <= 48 else { throw AVError(.unknown) }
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
