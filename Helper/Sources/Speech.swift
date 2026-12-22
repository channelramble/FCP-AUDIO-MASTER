import AVFoundation
import Speech

/// The fetching of Apple's speech model, which macOS does the first time a language is used.
///
/// It is a task of its own, there is only ever one, and giving up on a caption does not end it. Until 3.4.2 the caption that
/// needed the model fetched it: that had to be over within the caption's 45 seconds, a second press ended it, and all the
/// screen ever said was that captioning took too long.
@MainActor enum SpeechModel {
    static let notice = "Fetching Apple's speech model. This happens once and can take a few minutes."
    static let failure = "Apple's speech model could not be fetched. Check the internet connection and the free space on this Mac, then press ⇧⌘J again."
    /// What the system said when a fetch failed last, for the log.
    private(set) static var fault = ""
    /// A fetch that has not moved for this many seconds is given up on, or every later caption would wait for it for good.
    static var stall: TimeInterval = 300

    private static var running: Task<Void, Error>?
    private static var began = Date()
    private static var progress: () -> Double = { 0 }
    private static var count = 0

    /// Whether the model is being fetched. macOS may be asked for a model it already has, and is done at once: only a fetch
    /// that takes longer than that is worth a message.
    static var isFetching: Bool { running != nil && Date().timeIntervalSince(began) > 2 }

    /// Waits for `work` to fetch the model, or for the fetch that is already going on: false then, and `work` is not done.
    static func fetch(progress: @escaping () -> Double, waiting: (Bool) -> Void, _ work: @escaping () async throws -> Void) async throws -> Bool {
        let ours = running == nil
        if ours {
            count += 1
            let number = count
            (began, self.progress, fault) = (Date(), progress, "")
            running = Task {
                defer { if count == number { running = nil } }
                try await work()
            }
        }
        guard let task = running else { return false }
        var said = false, seen = self.progress(), moved = Date()
        defer { if said { waiting(false) } }
        while running == task {
            if !said, isFetching { said = true; waiting(true) }
            if self.progress() != seen { seen = self.progress(); moved = Date() }
            if Date().timeIntervalSince(moved) > stall {
                task.cancel()
                running = nil
                fault = "no progress for \(Int(stall)) s"
                throw CaptionError(failure)
            }
            // Whoever is given up on leaves here. The fetch goes on.
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        do { try await task.value } catch {
            fault = String(describing: error)
            throw CaptionError(failure)
        }
        return ours
    }
}

/// Recognizes speech on this Mac with the system's on-device model.
enum Transcriber {
    /// Seconds of audio heard before and after the clip. A cut that lasts under a second
    /// is too short to recognize alone, so the recognizer hears the sentence around it.
    static let context = 8.0

    /// How to listen. The defaults are what the caption command uses.
    struct Options {
        /// Seconds of audio heard before and after the clip.
        var context = Transcriber.context
        /// Use the system's dictation recognizer instead of its transcription recognizer.
        var dictation = false
        /// Tell the dictation recognizer the voice is far from the microphone.
        var farField = false
        /// Words and names the recognizer should expect.
        var vocabulary = [String]()
        /// Even out loudness over time before listening.
        var evened = true
    }

    /// Everything heard in the stretch from `options.context` before `start` to as much after `end`, in one pass, timed in
    /// the file's seconds. For trying out ways of listening: the caption command uses `words(in:from:to:language:)`.
    static func listen(in media: URL, from start: Double, to end: Double, language: String, options: Options) async throws -> [SpokenWord] {
        let requested = Locale(identifier: language)
        let found = options.dictation ? await DictationTranscriber.supportedLocale(equivalentTo: requested) : await SpeechTranscriber.supportedLocale(equivalentTo: requested)
        guard let locale = found else { throw CaptionError("Speech recognition does not support \(requested.identifier).") }
        let windowStart = max(0, start - options.context)
        let audio = try await extract(media, from: windowStart, to: end + options.context)
        let samples = options.evened ? evened(audio) : audio
        let file = try write(samples)
        defer { try? FileManager.default.removeItem(at: file) }
        func collect<Results: AsyncSequence>(_ results: Results, _ text: @escaping @Sendable (Results.Element) -> AttributedString) -> Task<[SpokenWord], Error> where Results: Sendable, Results.Element: Sendable {
            Task {
                var words = [SpokenWord]()
                for try await result in results {
                    let heard = text(result)
                    for run in heard.runs {
                        guard let range = run.audioTimeRange else { continue }
                        words.append(SpokenWord(text: String(heard[run.range].characters), start: range.start.seconds + windowStart, end: range.end.seconds + windowStart, confidence: run.transcriptionConfidence ?? 1))
                    }
                }
                return words
            }
        }
        let context = AnalysisContext()
        if !options.vocabulary.isEmpty { context.contextualStrings[.general] = options.vocabulary }
        if options.dictation {
            let transcriber = DictationTranscriber(locale: locale, contentHints: options.farField ? [.farField] : [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            if !options.vocabulary.isEmpty { try await analyzer.setContext(context) }
            let reader = collect(transcriber.results) { $0.text }
            try await analyzer.start(inputAudioFile: try AVAudioFile(forReading: file), finishAfterFile: true)
            return try await reader.value.sorted { $0.start < $1.start }
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !options.vocabulary.isEmpty { try await analyzer.setContext(context) }
        let reader = collect(transcriber.results) { $0.text }
        try await analyzer.start(inputAudioFile: try AVAudioFile(forReading: file), finishAfterFile: true)
        return try await reader.value.sorted { $0.start < $1.start }
    }

    /// How loud a stretch of a file is, hundredth of a second by hundredth, in dB. For finding where a word really sounds.
    static func envelope(in media: URL, from start: Double, to end: Double) async throws -> [Float] {
        envelope(of: try await extract(media, from: max(0, start), to: end))
    }

    /// The level of 16 kHz samples in steps of a hundredth of a second.
    static func envelope(of audio: Data) -> [Float] {
        let count = audio.count / 2, step = Int(rate) / 100
        guard count >= step else { return [] }
        return audio.withUnsafeBytes { raw -> [Float] in
            let samples = raw.bindMemory(to: Int16.self)
            return (0..<(count / step)).map { index in
                var sum: Float = 0
                for sample in samples[(index * step)..<((index + 1) * step)] { let value = Float(sample) / 32768; sum += value * value }
                return 10 * log10(max(sum / Float(step), 1e-10))
            }
        }
    }

    /// Languages whose speech model is known to be installed, so the check is made once and not at every caption.
    @MainActor private static var installed = Set<String>()

    /// The system's name for a language, with its speech model on this Mac. `waiting` hears when the model has to be fetched
    /// first, and when that is over (`SpeechModel`).
    @MainActor @discardableResult static func locale(for language: String, waiting: (Bool) -> Void = { _ in }) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else { throw CaptionError("This Mac cannot transcribe speech on device.") }
        let requested = Locale(identifier: language)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw CaptionError("Speech recognition does not support \(requested.identifier).")
        }
        if !installed.contains(locale.identifier) {
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            // First use of a language downloads Apple's speech model once. Asked again after waiting for a fetch that was
            // already going on: that may have been for another language.
            var ours = false
            while !ours, let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                ours = try await SpeechModel.fetch(progress: { request.progress.fractionCompleted }, waiting: waiting) { try await request.downloadAndInstall() }
            }
            installed.insert(locale.identifier)
        }
        return locale
    }

    /// One hearing of 16 kHz samples. `offset` is where the samples start in the media file.
    private static func recognize(_ samples: Data, offset: Double, locale: Locale) async throws -> [SpokenWord] {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        let file = try write(samples)
        defer { try? FileManager.default.removeItem(at: file) }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let reader = Task { () -> [SpokenWord] in
            var words = [SpokenWord]()
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters)
                    words.append(SpokenWord(text: text, start: range.start.seconds + offset, end: range.end.seconds + offset, confidence: run.transcriptionConfidence ?? 1))
                }
            }
            return words
        }
        do {
            try await analyzer.start(inputAudioFile: try AVAudioFile(forReading: file), finishAfterFile: true)
            return try await reader.value.sorted { $0.start < $1.start }
        } catch {
            reader.cancel()
            throw error
        }
    }

    /// The part of a window of samples that is the clip itself. Nil when it is too short to hear alone.
    private static func clip(of audio: Data, window: Double, from start: Double, to end: Double) -> (samples: Data, offset: Double)? {
        let first = max(0, Int((start - window) * rate)) * 2
        let last = min(audio.count, Int((end - window) * rate) * 2)
        guard last - first > Int(rate) / 2 else { return nil }
        return (audio.subdata(in: first..<last), window + Double(first / 2) / rate)
    }

    /// Returns the words spoken between two points of a media file, timed in that file's seconds.
    static func words(in media: URL, from start: Double, to end: Double, language: String) async throws -> [SpokenWord] {
        let locale = try await self.locale(for: language)
        let windowStart = max(0, start - context)
        let audio = try await extract(media, from: windowStart, to: end + context)
        func heard(_ words: [SpokenWord]) -> Bool { !CaptionBuilder.words(words, from: start, to: end).isEmpty }

        // First with levels evened out, so a quiet voice next to a loud one is still heard.
        let level = try await recognize(evened(audio), offset: windowStart, locale: locale)
        if heard(level) { return level }
        // Then as recorded.
        let plain = try await recognize(audio, offset: windowStart, locale: locale)
        if heard(plain) { return plain }
        // Last, the clip by itself, the way Final Cut's own subtitle command hears it.
        guard let alone = clip(of: audio, window: windowStart, from: start, to: end) else { return plain }
        return try await recognize(evened(alone.samples), offset: alone.offset, locale: locale)
    }

    /// The words of one clip, for its captions: heard with the sentence around it, then with its first and last
    /// words checked against the clip heard alone (`CaptionBuilder.settle`). Timed in the media file's seconds.
    static func clipWords(in media: URL, from start: Double, to end: Double, language: String) async throws -> [SpokenWord] {
        let locale = try await self.locale(for: language)
        let windowStart = max(0, start - context)
        let audio = try await extract(media, from: windowStart, to: end + context)
        var heard = try await recognize(evened(audio), offset: windowStart, locale: locale)
        if CaptionBuilder.words(heard, from: start, to: end).isEmpty {
            // Nothing in the clip with the levels evened out: as recorded, then.
            heard = try await recognize(audio, offset: windowStart, locale: locale)
        }
        var alone = [SpokenWord]()
        if let own = clip(of: audio, window: windowStart, from: start, to: end) {
            alone = (try? await recognize(evened(own.samples), offset: own.offset, locale: locale)) ?? []
        }
        return CaptionBuilder.settle(heard, alone: alone, from: start, to: end)
    }

    static let rate = 16_000.0

    /// Evens out loudness over time. Each fifth of a second is raised toward full level, by at most
    /// thirty times, and the gain changes smoothly so speech is not distorted.
    static func evened(_ audio: Data) -> Data {
        let count = audio.count / 2
        guard count > 0 else { return audio }
        var samples = [Int16](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { audio.copyBytes(to: $0, count: count * 2) }
        let block = Int(rate) / 5
        let blocks = (count + block - 1) / block
        var gains = [Float](repeating: 1, count: blocks)
        for index in 0..<blocks {
            var peak: Int32 = 1
            for sample in samples[(index * block)..<min(count, (index + 1) * block)] { peak = max(peak, abs(Int32(sample))) }
            gains[index] = min(30, 0.95 * 32767 / Float(peak))
        }
        // Take the lowest gain among neighbours so nothing clips, then blur it.
        let lowest = (0..<blocks).map { index in gains[max(0, index - 2)...min(blocks - 1, index + 2)].min() ?? 1 }
        let weights: [Float] = [0.06, 0.24, 0.4, 0.24, 0.06]
        let smooth = (0..<blocks).map { index -> Float in
            var total: Float = 0
            for (step, weight) in weights.enumerated() { total += weight * lowest[min(blocks - 1, max(0, index + step - 2))] }
            return total
        }
        for index in 0..<count {
            // Blend between the gains of the two nearest block centres.
            let position = (Float(index) - Float(block) / 2) / Float(block)
            let lower = min(blocks - 1, max(0, Int(position.rounded(.down))))
            let upper = min(blocks - 1, lower + 1)
            let mix = min(1, max(0, position - Float(lower)))
            let gain = smooth[lower] * (1 - mix) + smooth[upper] * mix
            samples[index] = Int16(max(-32767, min(32767, Float(samples[index]) * gain)))
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    /// Saves 16-bit mono samples as a WAV file for the recognizer.
    static func write(_ samples: Data) throws -> URL {
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var wav = Data("RIFF".utf8) + little(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8)
        wav += little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1)) + little(UInt32(rate)) + little(UInt32(rate * 2))
        wav += little(UInt16(2)) + little(UInt16(16)) + Data("data".utf8) + little(UInt32(samples.count)) + samples
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-audio-master-\(UUID().uuidString).wav")
        try wav.write(to: file)
        return file
    }

    /// Reads one stretch of a file's audio as 16 kHz mono 16-bit samples, which is all the recognizer needs.
    static func extract(_ media: URL, from start: Double, to end: Double) async throws -> Data {
        let asset = AVURLAsset(url: media)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch {
            throw CaptionError("Could not open \(media.lastPathComponent). \(error.localizedDescription)")
        }
        guard !tracks.isEmpty else { throw CaptionError("\(media.lastPathComponent) has no audio to transcribe.") }
        let length = (try? await asset.load(.duration).seconds) ?? end
        let stop = min(end, length.isFinite && length > 0 ? length : end)
        guard stop > start else { throw CaptionError("The clip lies outside its media file.") }

        // A stereo file is read as two channels and joined here. Left to the system, channels that are
        // out of phase cancel, and the recognizer is handed silence.
        // One track with more than two channels is read as it is and joined here too. Asked for one channel, the system
        // drops all but the first, so until 3.4.2 a voice on any other channel could not be captioned.
        var stereo = false, channels = 1
        if tracks.count == 1, let formats = try? await tracks[0].load(.formatDescriptions), formats.count == 1,
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(formats[0]) {
            stereo = description.pointee.mChannelsPerFrame == 2
            channels = Int(description.pointee.mChannelsPerFrame)
        }
        let many = channels > 2
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: stereo ? 2 : 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        if many { settings[AVNumberOfChannelsKey] = nil }
        let reader = try AVAssetReader(asset: asset)
        let output: AVAssetReaderOutput = stereo || many ? AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings)
                                                         : AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48_000),
                                       duration: CMTime(seconds: stop - start, preferredTimescale: 48_000))
        guard reader.startReading() else {
            throw CaptionError("Could not read audio from \(media.lastPathComponent). \(reader.error?.localizedDescription ?? "")")
        }
        var samples = Data()
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block)
            var chunk = Data(count: count)
            let status = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!) }
            if status == kCMBlockBufferNoErr { samples.append(chunk) }
        }
        guard reader.status == .completed, !samples.isEmpty else {
            throw CaptionError("Could not read audio from \(media.lastPathComponent). \(reader.error?.localizedDescription ?? "")")
        }
        return stereo ? joined(samples) : many ? joined(samples, channels: channels) : samples
    }

    /// Joins the interleaved 16-bit samples of more than two channels into one: the middle of those that hold sound. A
    /// channel out of phase with the loudest is turned over first, so the voice adds up and does not cancel.
    static func joined(_ sound: Data, channels: Int) -> Data {
        let frames = sound.count / 2 / channels
        guard frames > 0 else { return Data() }
        var samples = [Int16](repeating: 0, count: frames * channels)
        _ = samples.withUnsafeMutableBytes { sound.copyBytes(to: $0, count: frames * channels * 2) }
        func product(_ a: Int, _ b: Int) -> Double {
            var sum = 0.0
            for start in stride(from: 0, to: frames * channels, by: channels) { sum += Double(samples[start + a]) * Double(samples[start + b]) }
            return sum
        }
        let power = (0..<channels).map { product($0, $0) }
        let loudest = power.indices.max { power[$0] < power[$1] } ?? 0
        // A microphone that is not plugged in must not make the others quieter. Under -70 dB counts as nothing.
        let heard = power.indices.filter { $0 == loudest || power[$0] > 1e-7 * 32768 * 32768 * Double(frames) }
        let signs = heard.map { product($0, loudest) < 0 ? -1 : 1 }
        var mono = [Int16](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum = 0
            for (channel, sign) in zip(heard, signs) { sum += sign * Int(samples[frame * channels + channel]) }
            mono[frame] = Int16(max(-32768, min(32767, sum / heard.count)))
        }
        return mono.withUnsafeBytes { Data($0) }
    }

    /// Joins interleaved left and right 16-bit samples into one channel. When the two are out of phase,
    /// one is turned over first, so the voice adds up and does not cancel.
    static func joined(_ stereo: Data) -> Data {
        let frames = stereo.count / 4
        guard frames > 0 else { return Data() }
        var samples = [Int16](repeating: 0, count: frames * 2)
        _ = samples.withUnsafeMutableBytes { stereo.copyBytes(to: $0, count: frames * 4) }
        var product = 0.0
        for frame in 0..<frames { product += Double(samples[frame * 2]) * Double(samples[frame * 2 + 1]) }
        let sign: Int32 = product < 0 ? -1 : 1
        var mono = [Int16](repeating: 0, count: frames)
        for frame in 0..<frames { mono[frame] = Int16((Int32(samples[frame * 2]) + sign * Int32(samples[frame * 2 + 1])) / 2) }
        return mono.withUnsafeBytes { Data($0) }
    }
}
