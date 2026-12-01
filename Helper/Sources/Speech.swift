import AVFoundation
import Speech

/// Recognizes speech on this Mac with the system's on-device model.
enum Transcriber {
    /// Seconds of audio heard before and after the clip. A cut that lasts under a second
    /// is too short to recognize alone, so the recognizer hears the sentence around it.
    static let context = 8.0

    /// Returns the words spoken between two points of a media file, timed in that file's seconds.
    static func words(in media: URL, from start: Double, to end: Double, language: String) async throws -> [SpokenWord] {
        guard SpeechTranscriber.isAvailable else {
            throw CaptionError("This Mac cannot transcribe speech on device.")
        }
        let requested = Locale(identifier: language)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw CaptionError("Speech recognition does not support \(requested.identifier).")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            // First use of a language downloads Apple's speech model once.
            try await request.downloadAndInstall()
        }

        let windowStart = max(0, start - context)
        let file = try await extract(media, from: windowStart, to: end + context)
        defer { try? FileManager.default.removeItem(at: file) }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let reader = Task { () -> [SpokenWord] in
            var words = [SpokenWord]()
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters)
                    words.append(SpokenWord(text: text, start: range.start.seconds + windowStart, end: range.end.seconds + windowStart))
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

    /// Writes one stretch of a file's audio as 16 kHz mono, which is all the recognizer needs.
    private static func extract(_ media: URL, from start: Double, to end: Double) async throws -> URL {
        let asset = AVURLAsset(url: media)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch {
            throw CaptionError("Could not open \(media.lastPathComponent). \(error.localizedDescription)")
        }
        guard !tracks.isEmpty else { throw CaptionError("\(media.lastPathComponent) has no audio to transcribe.") }
        let length = (try? await asset.load(.duration).seconds) ?? end
        let stop = min(end, length.isFinite && length > 0 ? length : end)
        guard stop > start else { throw CaptionError("The clip lies outside its media file.") }

        let rate = 16_000.0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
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

        // A minimal WAV header for 16-bit mono PCM.
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var wav = Data("RIFF".utf8) + little(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8)
        wav += little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1)) + little(UInt32(rate)) + little(UInt32(rate * 2))
        wav += little(UInt16(2)) + little(UInt16(16)) + Data("data".utf8) + little(UInt32(samples.count)) + samples
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sf-outline-\(UUID().uuidString).wav")
        try wav.write(to: file)
        return file
    }
}
