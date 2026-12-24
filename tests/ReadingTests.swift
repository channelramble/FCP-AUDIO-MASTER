import AVFoundation
import os

/// Checks for reading a timeline and measuring sound files, with files made here. They need no Final Cut Pro, show no
/// window and play nothing. The command that builds and runs them is in AGENTS.md, under "Checks".
@main struct ReadingTests {
    static var failures = 0
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-audio-master-reading-tests-\(UUID().uuidString)")

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message)") }
    }

    static func main() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await channels()
        try await tracks()
        try await added()
        try await plain()
        try await missing()
        try await places()
        try await unreadable()
        try pictures()
        try auditions()
        try holding()
        try fitted()
        try nested()
        try speed()
        try await alike()
        try await standstill()
        try await turns()
        try await crowded()
        try? FileManager.default.removeItem(at: folder)
        print(failures == 0 ? "All reading checks passed." : "\(failures) reading checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Sound files

    static let rate = 48_000
    /// Something like talking: phrases of 0.7 s with pauses of room noise between them.
    static func talk(_ level: Double = 0.1, seconds: Int = 8, pitch: Double = 440, rate: Int = rate) -> [Double] {
        (0..<(rate * seconds)).map { frame in
            let time = Double(frame) / Double(rate)
            return time.truncatingRemainder(dividingBy: 1) < 0.7 ? level * sin(2 * .pi * pitch * time) : level * 0.003 * sin(2 * .pi * 500 * time)
        }
    }
    static func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    /// A 16-bit WAV file, one array of samples per channel. `speakers` is the mask that names a loudspeaker for each
    /// channel. Without one the header is the plain kind, which most field recorders write.
    static func wav(_ name: String, _ sound: [[Double]], speakers: UInt32? = nil, rate: Int = rate) throws -> URL {
        var samples = [Int16]()
        for frame in 0..<sound[0].count { for channel in sound { samples.append(Int16(max(-1, min(1, channel[frame])) * 32767)) } }
        let body = samples.withUnsafeBytes { Data($0) }, count = sound.count
        var format = little(UInt16(speakers == nil ? 1 : 0xFFFE)) + little(UInt16(count)) + little(UInt32(rate)) + little(UInt32(rate * count * 2)) + little(UInt16(count * 2)) + little(UInt16(16))
        if let speakers {
            format += little(UInt16(22)) + little(UInt16(16)) + little(speakers)
            format += Data([1, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71])
        }
        let url = folder.appendingPathComponent(name)
        try (Data("RIFF".utf8) + little(UInt32(20 + format.count + body.count)) + Data("WAVEfmt ".utf8) + little(UInt32(format.count)) + format + Data("data".utf8) + little(UInt32(body.count)) + body).write(to: url)
        return url
    }

    /// A movie file with the first track of each sound file as a track of its own, its samples unchanged. Some may begin `late`.
    static func movie(_ name: String, _ files: [URL], late: [Double] = []) async throws -> URL {
        let movie = AVMutableComposition()
        for (index, file) in files.enumerated() {
            let asset = AVURLAsset(url: file), source = try await asset.loadTracks(withMediaType: .audio)[0], length = try await asset.load(.duration)
            let start = CMTime(seconds: late.isEmpty ? 0 : late[index], preferredTimescale: 48_000)
            try movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: start)
        }
        let url = folder.appendingPathComponent(name)
        try await AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)!.export(to: url, as: .mov)
        return url
    }

    static func near(_ a: Double?, _ b: Double?, _ within: Double = 0.15) -> Bool { a != nil && b != nil && abs(a! - b!) <= within }
    static func text(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "nothing" }
    static func peak(_ samples: Data) -> Double {
        let highest = samples.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
        return LevelMeter.decibels(Double(highest) / 32768)
    }

    // MARK: One track with more than two channels

    /// A recorder with a microphone on each channel of one track. Until 3.4.2 the system was asked to mix such a file into
    /// one channel. It keeps the first channel only, unless the file names a loudspeaker for each, and then it drops the
    /// one for the lowest bass. A voice on any other channel was silence to the balance, the echo command and the captions.
    static func channels() async throws {
        let voice = talk(), quiet = [Double](repeating: 0, count: voice.count)
        // What the voice reads with both sides of a two-channel file to compare with: the meter's figure for one side.
        let oneSide = await LevelMeter.levels(of: try wav("one side.wav", [voice, quiet]), from: 1, duration: 6)
        let alone = try wav("alone.wav", [voice])
        let aloneSamples = try await Transcriber.extract(alone, from: 1, to: 7)
        let aloneBands = await EchoMeter.levels(of: alone, from: 1, duration: 6) ?? []
        for (kind, speakers) in [("no layout", nil), ("a layout of 0", 0), ("front, centre and bass", 0xF), ("four corners", 0x33)] as [(String, UInt32?)] {
            for place in 0..<4 {
                let file = try wav("four \(kind) \(place).wav", (0..<4).map { $0 == place ? voice : quiet }, speakers: speakers)
                for url in [file, try await movie("four \(kind) \(place).mov", [file])] {
                    let what = "\(url.pathExtension), \(kind), voice on channel \(place + 1) of 4"
                    let levels = await LevelMeter.levels(of: url, from: 1, duration: 6)
                    expect(near(levels?.loud, oneSide?.loud) && near(levels?.peak, oneSide?.peak) && near(levels?.floor, oneSide?.floor), "\(what): the meter reads \(text(levels?.loud)), not \(text(oneSide?.loud))")
                    let bands = await EchoMeter.levels(of: url, from: 1, duration: 6) ?? []
                    expect(bands.count == aloneBands.count && near(bands.max(), aloneBands.max(), 0.3), "\(what): the echo meter reads \(text(bands.max())), not \(text(aloneBands.max()))")
                    let samples = (try? await Transcriber.extract(url, from: 1, to: 7)) ?? Data()
                    expect(abs(samples.count - aloneSamples.count) <= 64 && near(peak(samples), peak(aloneSamples), 0.3), "\(what): the captions hear \(text(peak(samples))), not \(text(peak(aloneSamples)))")
                }
            }
        }
        // Two people on two of the channels are both heard, and channels that are out of phase do not cancel.
        let guest = talk(0.05, pitch: 700)
        let two = try wav("two people.wav", [voice, guest, quiet, quiet]), pair = try wav("the same two.wav", [voice, guest])
        let both = await LevelMeter.levels(of: two, from: 1, duration: 6), same = await LevelMeter.levels(of: pair, from: 1, duration: 6)
        expect(near(both?.loud, same?.loud) && near(both?.peak, same?.peak), "both people in a four-channel file are measured: \(text(both?.loud)), not \(text(same?.loud))")
        let turned = try wav("turned over.wav", [quiet, voice, voice.map { -$0 }, quiet])
        let straight = try await Transcriber.extract(turned, from: 1, to: 7)
        expect(near(peak(straight), peak(aloneSamples), 0.3), "the captions hear a voice whose second channel is turned over: \(text(peak(straight)))")
        // So does the echo meter. Until 3.4.2 two channels out of phase were silence to it, and a room could not be measured.
        for (name, sides, speakers, more) in [("in phase", [voice, voice], nil, 3.01), ("out of phase", [voice, voice.map { -$0 }], nil, 3.01), ("on the left", [voice, quiet], nil, -3.01), ("on the right", [quiet, voice], nil, -3.01),
                                              ("on the first of two without a name", [voice, quiet], 0, -3.01), ("on the second of two without a name", [quiet, voice], 0, -3.01)] as [(String, [[Double]], UInt32?, Double)] {
            let bands = await EchoMeter.levels(of: try wav("a voice \(name).wav", sides, speakers: speakers), from: 1, duration: 6) ?? []
            expect(bands.count == aloneBands.count && zip(bands, aloneBands).allSatisfy { $1 < -60 || near($0, $1 + more, 0.05) }, "a voice \(name): the echo meter reads \(text(bands.max())), not \(text((aloneBands.max() ?? 0) + more))")
        }
        // Files with one and two channels are read as they always were: the one-channel rule, and a side for each channel.
        let mono = await LevelMeter.levels(of: alone, from: 1, duration: 6)
        expect(mono?.oneChannel == true && near(mono?.loud, (oneSide?.loud ?? 0) - 3.01) && near(mono?.peak, (oneSide?.peak ?? 0) - 6.02), "one channel counts as Final Cut plays it: \(text(mono?.loud)), \(text(mono?.peak))")
        expect(oneSide?.side == .left && oneSide?.oneChannel == false, "a two-channel file with one silent side says so")
    }

    // MARK: Files with several tracks

    /// One microphone in a camera that writes a track for each input. Until 3.4.2 the voice was turned down by the number of
    /// tracks, silent ones too, and read 3 to 9 dB too quiet.
    static func tracks() async throws {
        let voice = talk(), silence = [Double](repeating: 0, count: voice.count)
        // The faint hiss of an input with nothing plugged in.
        var seed: UInt64 = 7
        let hiss = voice.map { _ -> Double in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(Int64(bitPattern: seed) >> 40) / 8_388_608 * 0.0003 }
        let one = try wav("microphone.wav", [voice]), none = try wav("nothing.wav", [silence]), input = try wav("input.wav", [hiss])
        let wide = try wav("stereo.wav", [voice, voice]), wideNone = try wav("stereo nothing.wav", [silence, silence])
        let single = await LevelMeter.levels(of: one, from: 1, duration: 6), stereo = await LevelMeter.levels(of: wide, from: 1, duration: 6)
        for (name, files) in [("second silent", [one, none]), ("first silent", [none, one]), ("three silent", [none, none, one, none]), ("three with hiss", [one, input, input, input])] {
            let levels = await LevelMeter.levels(of: try await movie("\(name).mov", files), from: 1, duration: 6)
            expect(levels?.oneChannel == true && levels?.loud == single?.loud && levels?.peak == single?.peak && levels?.floor == single?.floor, "\(name): reads \(text(levels?.loud)), not \(text(single?.loud)), one channel \(levels?.oneChannel == true)")
        }
        let beside = await LevelMeter.levels(of: try await movie("stereo beside.mov", [wide, wideNone]), from: 1, duration: 6)
        expect(beside?.loud == stereo?.loud && beside?.peak == stereo?.peak && beside?.oneChannel == false, "a stereo track beside a silent one: \(text(beside?.loud)), not \(text(stereo?.loud))")
        // Two microphones that both carry sound are mixed as before: each turned down by the number of tracks.
        let both = await LevelMeter.levels(of: try await movie("both.mov", [one, one]), from: 1, duration: 6)
        expect(near(both?.loud, (single?.loud ?? 0) + 3.01) && both?.oneChannel == false, "the same voice on two tracks reads as in the file: \(text(both?.loud))")
        let three = await LevelMeter.levels(of: try await movie("both and silence.mov", [one, one, none]), from: 1, duration: 6)
        expect(near(three?.loud, (single?.loud ?? 0) + 3.01 + 20 * log10(2.0 / 3)), "two with sound and one without: the mix of all three, as before: \(text(three?.loud))")
        // Nothing on any track is silence, not an error.
        let empty = await LevelMeter.levels(of: try await movie("nothing at all.mov", [none, none]), from: 1, duration: 6)
        expect(empty?.loud == -120, "two silent tracks are silence: \(text(empty?.loud))")
    }

    /// Until 3.4.2 the system's mixer added the tracks of a file up, and brought one track down to one channel. In macOS 27.2 it can
    /// end the whole program, so the helper does that itself now. What it measures has to be what the file holds, to the hundredth
    /// of a decibel, whatever the tracks are like.
    static func added() async throws {
        typealias Track = (channels: [[Double]], late: Double)
        let voice = talk(seconds: 3), guest = talk(0.05, seconds: 3, pitch: 700), third = talk(0.07, seconds: 3, pitch: 300)
        let from = 0.4, length = 2.1
        /// The stretch as one channel, added up in memory: each track turned down first, two channels joined the way the system does.
        /// Several tracks come in `steps` of 16 bits again. The echo meter adds the two channels of one track up by itself, without them.
        func sum(_ tracks: [Track], volume: Double, steps: Bool = true) -> [Float] {
            var total = [Double](repeating: 0, count: rate * 3)
            for track in tracks {
                let sound = track.channels.map { $0.map { Double(Int16(max(-1, min(1, $0)) * 32767)) } }, first = Int(track.late * Double(rate))
                for place in 0..<min(sound[0].count, total.count - first) { total[first + place] += (sound.count == 1 ? sound[0][place] : (sound[0][place] + sound[1][place]) * 0.5.squareRoot()) * volume }
            }
            return total[Int(from * Double(rate))..<Int((from + length) * Double(rate))].map { Float((steps ? max(-32768, min(32767, $0.rounded(.toNearestOrAwayFromZero))) : $0) / 32768) }
        }
        func part(_ channel: [Double]) -> [Float] { sum([([channel], 0)], volume: 1) }
        /// The largest difference between two measurements of the same thing.
        func apart(_ one: [Double], _ other: [Double]) -> Double { one.count == other.count ? zip(one, other).map { abs($0 - $1) }.max() ?? .infinity : .infinity }
        func figures(_ levels: ClipLevels?) -> [Double] { levels.map { [$0.peak, $0.trimmedPeak, $0.sustainedPeak ?? 0, $0.loud, $0.floor, $0.voice ?? 0] + $0.windows.map(Double.init) } ?? [] }
        /// Loudness by the hundredth of a second, of what can be heard.
        func heard(_ samples: [Float]) -> [Float] { stride(from: 0, to: samples.count, by: rate / 100).map { start in 10 * log10(max(samples[start..<(start + rate / 100)].reduce(0) { $0 + $1 * $1 } / Float(rate / 100), 1e-10)) } }

        for (name, tracks) in [
            ("one channel", [([voice], 0)]), ("two channels", [([voice, guest], 0)]),
            ("two people", [([voice], 0), ([guest], 0)]), ("one who comes late", [([voice], 0), ([guest], 1.25)]), ("the first comes late", [([voice], 1.25), ([guest], 0)]),
            ("one who goes early", [([voice], 0), ([talk(0.05, seconds: 1, pitch: 700)], 0)]), ("the first goes early", [([talk(seconds: 1)], 0), ([guest], 0)]),
            ("three", [([voice], 0), ([guest], 0.75), ([third], 0)]), ("one channel beside two", [([voice], 0), ([guest, third], 0)]), ("two channels beside two", [([voice, third], 0), ([third, guest], 0)]),
            ("more than there is room for", [([talk(0.9, seconds: 3)], 0), ([talk(0.8, seconds: 3)], 0)]),
        ] as [(String, [Track])] {
            var files = [URL]()
            for (index, track) in tracks.enumerated() { files.append(try wav("\(name) \(index).wav", track.channels)) }
            let file = tracks.count == 1 ? files[0] : try await movie("\(name).mov", files, late: tracks.map(\.late))
            let wanted = tracks.count > 1 ? LevelMeter.measure([sum(tracks, volume: 1 / Double(tracks.count))], rate: Double(rate))
                : tracks[0].channels.count == 1 ? LevelMeter.measure([part(voice)], rate: Double(rate))?.playedFromOneChannel : LevelMeter.measure([part(voice), part(guest)], rate: Double(rate))
            let levels = await LevelMeter.levels(of: file, from: from, duration: length)
            expect(apart(figures(levels), figures(wanted)) < 0.01, "\(name): measured \(text(levels?.loud)) with peaks at \(text(levels?.peak)), not \(text(wanted?.loud)) and \(text(wanted?.peak)), \(apart(figures(levels), figures(wanted))) apart")
            let whole = sum(tracks, volume: 1), echo = await EchoMeter.levels(of: file, from: from, duration: length) ?? []
            let difference = apart(echo, EchoMeter.levels(sum(tracks, volume: 1, steps: tracks.count > 1), rate: Double(rate)))
            expect(difference < 0.01, "\(name): the echo meter is \(difference) dB off")
            // Captions get one track of two channels in another way, half of both.
            guard name != "two channels" else { continue }
            let captions = Transcriber.envelope(of: try await Transcriber.extract(file, from: from, to: from + length)), sound = heard(whole)
            let off = zip(captions, sound).map { $1 > -40 ? abs($0 - $1) : 0 }.max() ?? .infinity
            expect(abs(captions.count - sound.count) <= 1 && off < 0.2, "\(name): the captions hear something else, \(off) dB off")
        }

        // The same voice on two tracks, one of them recorded at another rate. The mixer put that one 0.3 ms late, and the two
        // partly took each other out: this voice read 0.8 dB too quiet.
        let wide = try wav("at 48.wav", [voice]), once = LevelMeter.measure([part(voice)], rate: Double(rate))
        for other in [44_100, 32_000, 96_000] {
            let file = try await movie("48 and \(other).mov", [wide, try wav("at \(other).wav", [talk(seconds: 3, rate: other)], rate: other)]), levels = await LevelMeter.levels(of: file, from: from, duration: length)
            expect(near(levels?.loud, once?.loud, 0.05) && near(levels?.trimmedPeak, once?.trimmedPeak, 0.05) && near(levels?.floor, once?.floor, 0.05), "48 kHz beside \(other): \(text(levels?.loud)), not \(text(once?.loud))")
        }
    }

    // MARK: Sound that is not compressed

    /// Taken as it lies in the file, because the system's decoder now and then ends the program. It has to be what the decoder makes of
    /// it, for every way the samples can lie there and wherever a stretch begins and ends.
    static func plain() async throws {
        /// The stretch as the system decodes it.
        func decoded<Sample>(_ track: AVAssetTrack, _ asset: AVAsset, _ range: CMTimeRange?, channels: Int?, as type: Sample.Type) throws -> [Sample] {
            var settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: MemoryLayout<Sample>.size * 8, AVLinearPCMIsFloatKey: type == Float.self, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
            settings[AVNumberOfChannelsKey] = channels
            let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            reader.add(output)
            if let range { reader.timeRange = range }
            reader.startReading()
            var samples = [Sample]()
            while let buffer = output.copyNextSampleBuffer() { try buffer.dataBuffer?.withUnsafeMutableBytes { samples += $0.bindMemory(to: Sample.self) } }
            return samples
        }
        let voice = talk(seconds: 3), guest = talk(0.05, seconds: 3, pitch: 700)
        var files = [(name: String, url: URL, isPlain: Bool)]()
        for (name, kind, rate, channels, bits, isFloat) in [("16 bits", "wav", 48_000, 1, 16, false), ("24 bits", "wav", 44_100, 2, 24, false), ("32 bits", "wav", 96_000, 2, 32, false), ("floats", "wav", 48_000, 2, 32, true),
                                                            ("16 bits, the last first", "aiff", 48_000, 2, 16, false), ("24 bits, the last first", "aiff", 44_100, 1, 24, false), ("four channels", "caf", 48_000, 4, 24, false)] as [(String, String, Int, Int, Int, Bool)] {
            let url = folder.appendingPathComponent("plain \(name).\(kind)")
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: bits, AVLinearPCMIsFloatKey: isFloat, AVLinearPCMIsBigEndianKey: kind == "aiff"])
            let sounds = (0..<channels).map { talk(0.1 / Double($0 + 1), seconds: 3, pitch: 440 + 130 * Double($0), rate: rate) }, buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate * 3))!
            buffer.frameLength = buffer.frameCapacity
            for (channel, sound) in sounds.enumerated() { for (place, sample) in sound.enumerated() { buffer.floatChannelData![channel][place] = Float(sample) } }
            try file.write(from: buffer)
            file.close()
            files.append((name, url, true))
        }
        // Films: the whole sound, sound that begins late, a film that was trimmed, one put together from two pieces, and one that plays faster.
        let one = try wav("plain one.wav", [voice, guest]), asset = AVURLAsset(url: one), source = try await asset.loadTracks(withMediaType: .audio)[0]
        func film(_ name: String, isPlain: Bool, _ pieces: [(from: Double, to: Double, at: Double)], faster: Bool = false) async throws {
            let movie = AVMutableComposition(), track = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 48_000) }
            for piece in pieces { try track.insertTimeRange(CMTimeRange(start: time(piece.from), end: time(piece.to)), of: source, at: time(piece.at)) }
            if faster { track.scaleTimeRange(track.timeRange, toDuration: time(track.timeRange.duration.seconds / 2)) }
            let url = folder.appendingPathComponent("plain \(name).mov")
            try await AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)!.export(to: url, as: .mov)
            files.append((name, url, isPlain))
        }
        try await film("film", isPlain: true, [(0, 3, 0)])
        try await film("sound that begins late", isPlain: true, [(0, 1.8, 1.21)])
        try await film("trimmed film", isPlain: true, [(1.303, 2.9, 0)])
        try await film("two pieces", isPlain: false, [(0, 1, 0), (1.5, 2.5, 1.7)])
        // Not longer than 2 s: the system writes a sound at another speed in pieces of that length.
        try await film("sped up", isPlain: false, [(0, 1.8, 0)], faster: true)
        // One that counts time in other steps than samples, as a camera's .mts does.
        var film = try Data(contentsOf: files[7].url)
        if let head = film.range(of: Data("mdhd".utf8)), let steps = film.range(of: Data([0, 0, 0xBB, 0x80]), in: head.upperBound..<head.upperBound + 32) { film.replaceSubrange(steps, with: [0, 1, 0x77, 0]) }
        files.append(("counted in 96,000 steps", folder.appendingPathComponent("plain steps.mov"), false))
        try film.write(to: files.last!.url)

        let usual = SoundReader.next, taken = OSAllocatedUnfairLock(initialState: Set<Bool>())
        SoundReader.next = { output in taken.withLock { _ = $0.insert(output.outputSettings == nil) }; return usual(output) }
        defer { SoundReader.next = usual }
        for (name, url, isPlain) in files {
            let asset = SoundReader.open(url), track = try await asset.loadTracks(withMediaType: .audio)[0], channels = await SoundReader.channels(of: [track]) ?? 1
            // Everything, the beginning, a stretch between two samples, one before the late sound, one past the end, and one behind it.
            // Then two for 44.1 kHz, which begin a hair before a sample and end as much behind another: 1/160 of one, and 1/16,000. And one
            // with half a sample too much before the late sound.
            func stretch(_ from: Int64, _ length: Int64, _ steps: Int32) -> CMTimeRange { CMTimeRange(start: CMTime(value: from, timescale: steps), duration: CMTime(value: length, timescale: steps)) }
            for range in [nil, stretch(0, 900, 1000), stretch(30_297, 190_000, 100_000), stretch(100, 400, 1000), stretch(1900, 3000, 1000), stretch(5, 1, 1),
                          stretch(36_997, 10_006, 48_000), stretch(487_567_999, 23_552_002, 705_600_000), stretch(13, 150_000, 96_000)] as [CMTimeRange?] {
                let place = range.map { "\($0.start.seconds) s" } ?? "the beginning"
                func all<Sample>(_ sound: SoundTrack<Sample>?) -> [Sample] { var samples = [Sample](); while let piece = sound?.next() { samples += piece }; return samples }
                taken.withLock { $0 = [] }
                let whole = all(try? SoundTrack<Int16>(track, of: asset, in: range)), wanted = try decoded(track, asset, range, channels: nil, as: Int16.self)
                expect(taken.withLock { $0 } == [isPlain], "\(name): \(isPlain ? "is decoded" : "is taken as it lies")")
                // The system's decoder does not make the same of a film at another speed each time.
                guard isPlain else { continue }
                let off = whole.count == wanted.count ? zip(whole, wanted).map { abs(Int($0) - Int($1)) }.max() ?? 0 : -1
                expect(off == 0 || off == 1, "\(name), from \(place): \(whole.count) samples, not \(wanted.count), up to \(off) steps apart")
                guard channels < 3 else { continue }
                let joined = all(try? SoundTrack<Float>(track, of: asset, in: range, channels: 1)), mix = try decoded(track, asset, range, channels: 1, as: Float.self)
                let apart = joined.count == mix.count ? zip(joined, mix).map { abs($0 - $1) }.max() ?? 0 : 1
                expect(apart < 1e-6, "\(name) as one channel, from \(place): \(joined.count) samples, not \(mix.count), up to \(apart) apart")
            }
        }
        // A piece that is marked as longer than it is, as in films written in fragments, is taken whole. The decoder does that.
        var held = 0
        SoundReader.next = { output in
            guard held == 0, let buffer = usual(output) else { return nil }
            held = CMSampleBufferGetNumSamples(buffer)
            CMSetAttachment(buffer, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd, value: CMTimeCopyAsDictionary(CMTime(value: 60, timescale: 1), allocator: nil), attachmentMode: kCMAttachmentMode_ShouldPropagate)
            return buffer
        }
        let odd = SoundReader.open(files[0].url), track = try await odd.loadTracks(withMediaType: .audio)[0], samples = try SoundTrack<Int16>(track, of: odd, in: nil).next() ?? []
        expect(held > 0 && samples.count == held, "of \(held) samples that are marked as fewer \(samples.count) came")
    }

    // MARK: Sound that is missing

    /// A film whose copying broke off can still say how long it was to be, and a drive can go in the middle of a read. Taken as it lies
    /// in the file, the sound then simply ends, as if all were well. What is missing must not pass for silence: an edit would remember
    /// that for a month. A film that only says too much about its length is read like any other.
    static func missing() async throws {
        let voice = talk(seconds: 6), one = try wav("missing one.wav", [voice]), source = AVURLAsset(url: one), sound = try await source.loadTracks(withMediaType: .audio)[0]
        func film(_ name: String, tracks: Int) async throws -> URL {
            let movie = AVMutableComposition(), url = folder.appendingPathComponent(name)
            for _ in 0..<tracks { try movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 6, timescale: 1)), of: sound, at: .zero) }
            // With what the film says about itself at its beginning, as on the web: half of the file can be opened then.
            let export = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)!
            export.shouldOptimizeForNetworkUse = true
            try await export.export(to: url, as: .mov)
            return url
        }
        let whole = try await film("missing nothing.mov", tracks: 1), four = folder.appendingPathComponent("missing four.aiff")
        do {
            let out = try AVAudioFile(forWriting: four, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 4, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: true])
            let buffer = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: AVAudioFrameCount(voice.count))!
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<4 { for (place, sample) in voice.enumerated() { buffer.floatChannelData![channel][place] = Float(sample) } }
            try out.write(from: buffer)
        }
        func reads(_ file: URL, _ start: Double, _ length: Double) async -> [String] {
            var said = [String]()
            switch await LevelMeter.read(file, from: start, duration: length) { case .measured: said.append("levels"); case .nothing: said.append("silence"); case .unreadable: said.append("no") }
            said.append(await EchoMeter.levels(of: file, from: start, duration: length) == nil ? "no" : "levels")
            do { said.append(try await Transcriber.extract(file, from: start, to: start + length, exact: true).isEmpty ? "silence" : "levels") } catch { said.append(error.localizedDescription.contains(file.lastPathComponent) ? "no" : "\(error)") }
            return said
        }
        /// A copy of which only the first half arrived.
        func half(of file: URL) throws -> URL {
            let half = folder.appendingPathComponent("half of \(file.lastPathComponent)"), data = try Data(contentsOf: file)
            try data.prefix(data.count / 2).write(to: half)
            return half
        }
        for file in [whole, try await film("missing nothing, two tracks.mov", tracks: 2), four] {
            // Before the break, over it, and behind it.
            let half = try half(of: file)
            for (start, length, wanted) in [(0.5, 2.0, "levels"), (2.0, 2.0, "no"), (4.0, 1.5, "no")] {
                let here = await reads(file, start, length), there = await reads(half, start, length)
                expect(here == ["levels", "levels", "levels"], "\(file.lastPathComponent) from \(start) s: \(here)")
                expect(there == [wanted, wanted, wanted], "\(half.lastPathComponent) from \(start) s: \(there)")
            }
        }
        // The same film with other words about which part of its sound it plays: so many seconds, from this one on.
        let film = try Data(contentsOf: whole)
        guard let list = film.range(of: Data("elst".utf8)), film[list.upperBound] == 0 else { expect(false, "the film has no list of its pieces"); return }
        func playing(_ seconds: Double, from start: Int, _ name: String) throws -> URL {
            var film = film
            let place = list.upperBound + 8, all = film[place..<place + 4].reduce(0) { $0 << 8 | UInt32($1) }, url = folder.appendingPathComponent(name)
            film.replaceSubrange(place..<place + 8, with: [UInt32(Double(all) * seconds / 6), UInt32(start * rate)].flatMap { withUnsafeBytes(of: $0.bigEndian) { Array($0) } })
            try film.write(to: url)
            return url
        }
        // One that begins two seconds into its sound. What is there of it when the copying broke off ends after one second then, not after three.
        let later = try playing(4, from: 2, "begins later.mov"), part = try half(of: later)
        for (start, length, wanted) in [(0.1, 0.7, "levels"), (0.5, 1.5, "no"), (2.0, 1.5, "no")] {
            let here = await reads(later, start, length), there = await reads(part, start, length)
            expect(here == ["levels", "levels", "levels"], "\(later.lastPathComponent) from \(start) s: \(here)")
            expect(there == [wanted, wanted, wanted], "\(part.lastPathComponent) from \(start) s: \(there)")
        }
        let long = try playing(9, from: 0, "says too much.mov")
        let said = try await SoundReader.open(long).loadTracks(withMediaType: .audio)[0].load(.timeRange).duration.seconds
        let read = await LevelMeter.levels(of: long, from: 4, duration: 4), usual = await LevelMeter.levels(of: whole, from: 4, duration: 4)
        expect(near(said, 9, 0.01) && read != nil && read?.windows == usual?.windows && read?.peak == usual?.peak, "one that says it is \(said) s long reads \(text(read?.peak)), not \(text(usual?.peak))")

        // Where the direct way ends early although there is more, the decoder goes on to the sample, with as many channels.
        let gone = try wav("gone.wav", [talk(seconds: 40)]), next = SoundReader.next
        defer { SoundReader.next = next }
        func taken(_ asset: AVURLAsset, _ after: () -> Void = {}) async throws -> (sound: SoundTrack<Int16>, samples: [Int16]) {
            let sound = try SoundTrack<Int16>(try await asset.loadTracks(withMediaType: .audio)[0], of: asset, in: nil)
            var samples = sound.next() ?? []
            after()
            while let piece = sound.next() { samples += piece }
            return (sound, samples)
        }
        for file in [gone, four] {
            let all = try await taken(SoundReader.open(file))
            var pieces = 0
            SoundReader.next = { output in
                if output.outputSettings == nil { pieces += 1 }
                guard output.outputSettings == nil, pieces > 1 else { return next(output) }
                while next(output) != nil {}
                return nil
            }
            let two = try await taken(SoundReader.open(file))
            SoundReader.next = next
            expect(all.sound.isComplete && two.sound.isComplete && pieces > 1 && two.samples == all.samples, "\(file.lastPathComponent): the decoder goes on: \(two.samples.count) samples of \(all.samples.count), \(two.sound.isComplete ? "all, it says" : "not all: \(two.sound.fault?.localizedDescription ?? "")")")
        }
        // The drive goes while a file is read.
        let less = try await taken(SoundReader.open(gone)) { truncate(gone.path, 100_000) }
        expect(!less.samples.isEmpty && less.samples.count < 40 * rate && !less.sound.isComplete && less.sound.fault != nil, "of a file that is gone \(less.samples.count) samples came, and that counts as \(less.sound.isComplete ? "all" : "not all, without a reason")")
    }

    // MARK: Sound files without a table

    /// An MP3, a raw AAC file and a FLAC do not say where in them each moment lies, and until 3.4.2 the system guessed it from their
    /// size. This one is quiet for two minutes and loud for two, so the guess is over a second off three minutes in.
    static func places() async throws {
        let file = folder.appendingPathComponent("no table.aac")
        do {
            let out = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1])
            let buffer = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: 1_440_000)!, samples = buffer.floatChannelData![0]
            buffer.frameLength = buffer.frameCapacity
            var seed: UInt64 = 5
            for minute in 0..<4 {
                if minute % 2 == 0 { for place in 0..<1_440_000 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; samples[place] = (Float((seed >> 33) % 2000) / 1000 - 1) * (minute == 0 ? 0.0003 : 0.05) } }
                for place in 24_000..<36_000 { samples[place] = 0.5 * Float(sin(2 * .pi * 440 * Double(place) / 24_000)) }
                try out.write(from: buffer)
            }
        }
        // The tone is from 181 to 181.5 s.
        let on = await LevelMeter.levels(of: file, from: 181.1, duration: 0.3), before = await LevelMeter.levels(of: file, from: 180.2, duration: 0.7)
        expect(near(on?.peak, -12, 0.5) && (before?.peak ?? 0) < -25, "the meter reads \(text(on?.peak)) where the tone is and \(text(before?.peak)) before it")
        let bands = await EchoMeter.levels(of: file, from: 180, duration: 3) ?? []
        let sounds = bands.indices.filter { bands[$0] > -15 }
        expect(near(sounds.first.map(Double.init), 100, 2) && near(sounds.last.map(Double.init), 150, 2), "the echo meter finds the tone at \(sounds.first ?? 0) to \(sounds.last ?? 0), not at 100 to 150")
        // To find it the system looks through the file. A film is only looked through for an edit: the .mts of a camera has gigabytes, and
        // that would come before every clip.
        let film = folder.appendingPathComponent("camera.mts")
        try FileManager.default.copyItem(at: file, to: film)
        let isLookedThrough = try await SoundReader.open(film).load(.providesPreciseDurationAndTiming)
        expect(!isLookedThrough, "a film is looked through for every clip")
        for (url, exact) in [(file, false), (film, true)] {
            let heard = Transcriber.envelope(of: try await Transcriber.extract(url, from: 180, to: 183, exact: exact)), tones = heard.indices.filter { heard[$0] > -15 }
            expect(near(tones.first.map(Double.init), 100, 2) && near(tones.last.map(Double.init), 150, 2), "\(exact ? "an edit hears" : "the captions hear") the tone at \(tones.first ?? 0) to \(tones.last ?? 0), not at 100 to 150")
        }
    }

    // MARK: Files that cannot be read

    @MainActor static func unreadable() async throws {
        let good = try wav("good.wav", [talk()]), closed = try wav("closed.wav", [talk()]), odd = folder.appendingPathComponent("camera.mxf")
        try Data(repeating: 0x5A, count: 300_000).write(to: odd)
        func clip(_ name: String, _ url: URL?, from start: Double = 1) throws -> MixClip {
            var clip = MixClip(id: name, name: name, row: .main, start: 0, frames: 150)
            clip.media = MediaReference(relativePath: name, fileSize: 1, bookmark: try url?.bookmarkData())
            clip.sourceStart = start
            return clip
        }
        let readable = try clip("Good", good), shut = try clip("Shut", closed), strange = try clip("Strange", odd), gone = try clip("Gone", nil)
        let past = try clip("Past the end", good, from: 60), silent = try clip("Silent", try wav("silent.wav", [[Double](repeating: 0, count: rate * 8)]))
        // The bookmark is made first: a file that may not be read cannot be given one.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: closed.path) }
        func timeline(_ clips: [MixClip]) -> MixTimeline { var timeline = MixTimeline(frame: RationalTime(1, 25)); timeline.clips = clips; return timeline }
        let balance = AudioBalance()

        // None of the clips could be read: the run stops and says what to look at. It used to end with "Audio already
        // balanced. Nothing changed."
        for clips in [[shut, strange], [gone], [shut, gone]] {
            do {
                _ = try await balance.measure(timeline(clips), editor: 0)
                expect(false, "a project none of whose sound can be read is taken for silent: \(clips.map(\.name))")
            } catch {
                let message = error.localizedDescription
                expect(message.contains("drive") && message.contains("Files & Folders"), "the message says what to check: \(message)")
            }
        }
        // A file that is there and holds no sound, or none at that place, is no error.
        for clips in [[silent], [past], [silent, past, shut]] {
            do { _ = try await balance.measure(timeline(clips), editor: 0) } catch { expect(false, "\(clips.map(\.name)) should not stop the run: \(error.localizedDescription)") }
        }

        // With some clips readable the run goes on. The others are named in the report, each for what is wrong with it, and
        // are not counted as clips without speech.
        let project = timeline([readable, shut, strange, gone, past, silent])
        let measured = try await balance.measure(project, editor: 0)
        expect(Set(measured.levels.keys) == ["Good", "Silent"], "what could be read is measured: \(measured.levels.keys.sorted())")
        expect(measured.offline == ["Gone"] && measured.unreadable == ["Shut", "Strange"], "the others are told apart: not found \(measured.offline), not readable \(measured.unreadable)")
        for scope in [BalanceScope.voices, .music] {
            let report = MixReport.text(project: "Test", timeline: project, decisions: plan(project, measured.levels), gains: [:], offline: measured.offline, unreadable: measured.unreadable, notes: [], targets: MixTargets(), scope: scope)
            expect(report.contains("Could not read the sound of: Shut, Strange."), "the \(scope.rawValue) report names the clips that could not be read")
            if scope == .voices { expect(report.contains("Left alone: 2 clips with no speech"), "and counts only the silent ones as silent") }
        }
        let nothing = MixReport.text(project: "Test", timeline: project, decisions: plan(project, [:]), gains: [:], offline: [], unreadable: ["Shut"], notes: [], targets: MixTargets())
        expect(nothing.contains("Could not read the sound of: Shut."), "a report without any dialogue names them too")
        expect(!MixReport.text(project: "Test", timeline: project, decisions: plan(project, measured.levels), gains: [:], offline: [], notes: [], targets: MixTargets()).contains("Could not read"), "and nothing is said when everything could be read")

        // A film whose header says that its sound has no channels. Asked for 0 of them, the system ends the program, and this one too.
        let empty = folder.appendingPathComponent("no channels.mov")
        var film = try Data(contentsOf: try await movie("film.mov", [good]))
        let count = film.range(of: Data("stsd".utf8))!.upperBound + 59
        expect(film[count] == 1, "the number of channels is where it is looked for")
        film[count] = 0
        try film.write(to: empty)
        var isUnreadable = false
        if case .unreadable = await LevelMeter.read(empty, from: 1, duration: 4) { isUnreadable = true }
        expect(isUnreadable, "a film whose sound has no channels cannot be read")
        for exact in [false, true] {
            do {
                _ = try await Transcriber.extract(empty, from: 1, to: 5, exact: exact)
                expect(false, "the captions hear something in it")
            } catch { expect(error.localizedDescription.hasPrefix("Could not read audio from no channels.mov."), "the captions say so: \(error.localizedDescription)") }
        }
    }

    // MARK: Timelines

    /// A speed change as Final Cut stores it: an effect with a map of moments, each the clip's own time and the moment of
    /// the media that plays then, in seconds.
    static func speedChange(_ copy: inout ClipFixture, _ moments: [(own: Double, plays: Double)]) -> Plist {
        let points = moments.map { "<keypoint interpolation=\"18\" flags=\"128\"><time>\(Int64(($0.own * 600).rounded())) 600 1 0</time><value>\($0.plays)</value><inputTangentTime>0</inputTangentTime><inputTangentValue>-1</inputTangentValue><outputTangentTime>0</outputTangentTime><outputTangentValue>-1</outputTangentValue></keypoint>" }
        let xml = "<ozml version=\"5.15\"><parameter name=\"Retiming\" id=\"817009658\" factoryID=\"3\"><flags>4198416</flags><parameter name=\"Time Map\" id=\"1002\" factoryID=\"6\"><flags>4194320</flags>"
            + "<curve type=\"1\" default=\"0\" value=\"0\" round=\"0\"><numberOfKeypoints>\(moments.count)</numberOfKeypoints>\(points.joined())</curve></parameter>"
            + "<parameter name=\"Speed\" id=\"1007\" factoryID=\"6\"><flags>16</flags><curve type=\"0\" default=\"100\" value=\"100\" round=\"0\"><min>0</min></curve></parameter></parameter></ozml>"
        let data = copy.add(.data(Data(xml.utf8)))
        let effect = copy.object("FFRetimingVideoEffect", ["displayName": .string("Retiming"), "channelData": data])
        return copy.object("FFEffectStack", ["intrinsicEffects": copy.list([effect])])
    }

    /// The levels of an ordinary clip of talk, given to every clip named.
    static func talking(_ clips: [MixClip]) -> [String: ClipLevels] {
        let voice = ClipLevels(peak: -15, trimmedPeak: -17, loud: -26, floor: -47, count: 100, spread: 0, voice: nil)
        return Dictionary(clips.map { ($0.id, voice) }, uniquingKeysWith: { first, _ in first })
    }

    static func plan(_ timeline: MixTimeline, _ levels: [String: ClipLevels]) -> [MixDecision] {
        let targets = MixTargets(defaults: UserDefaults(suiteName: "fcp-audio-master-tests-\(UUID().uuidString)")!)
        let decisions = MixPlanner.decideAll(timeline.clips, levels: levels, frameSeconds: timeline.frameSeconds, targets: targets)
        return MixPlanner.limit(LoudnessPlanner.plan(decisions, frameSeconds: timeline.frameSeconds, wanted: BalanceLevels()), to: .voices)
    }

    /// Final Cut keeps a clip with a picture and no sound, a still image for one, as a bare media component that says it has
    /// no sound. Until 3.4.2 the reader did not look: with a speed change such a clip was planned as dialogue.
    static func pictures() throws {
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov"), photo = copy.media("Original Media/photo.png")
        let change = speedChange(&copy, [(0, 0), (20, 40)])
        func bare(_ name: String, sound: Bool, _ extra: [String: Plist] = [:]) -> Plist {
            copy.object("FFAnchoredMediaComponent", ["displayName": .string(name), "persistentID": .string("id-" + name), "hasVideo": .bool(true), "hasAudio": .bool(sound), "media": sound ? camera : photo,
                                                     "clippedRange": ClipFixture.range(2, 4)].merging(extra) { _, new in new })
        }
        let talk = copy.clip("Talk", media: camera, from: 12, seconds: 6)
        let still = bare("Photo", sound: false), slow = bare("Slow photo", sound: false, ["effectStack": change]), film = bare("Film", sound: true)
        let timeline = try MixTimeline(clipboard: copy.timeline([talk, still, slow, film], seconds: 18))
        expect(timeline.clips.map(\.name) == ["Talk", "Photo", "Slow photo", "Film"], "every clip is still read: \(timeline.clips.map(\.name))")
        expect(timeline.clips.map(\.hasAudio) == [true, false, false, true], "only the clips with sound have sound: \(timeline.clips.map(\.hasAudio))")
        expect(timeline.clips.allSatisfy { $0.media != nil } && timeline.clips[2].retimed, "a picture keeps its file and its speed change")
        let planned = plan(timeline, talking([timeline.clips[0], timeline.clips[3]]))
        expect(planned.map { $0.loudness != nil } == [true, false, false, true], "Loudness goes to the clips with sound: \(planned.map { $0.loudness != nil })")
    }

    /// An audition stands for the clip it is showing, also when it hangs on another clip: a few tracks of music being tried
    /// out. Until 3.4.2 only one in the main storyline was read. The shape is that of real copies.
    static func auditions() throws {
        // Final Cut 13.0.1 keeps one without a range of its own, and its place goes by the clock of the clip it shows. One with a range
        // of its own is read too, in case another version writes that.
        for own in [true, false] {
            var copy = ClipFixture()
            let camera = copy.media("Original Media/talk.mov"), song = copy.media("Original Media/song.mp3"), other = copy.media("Original Media/other.mp3")
            let shown = copy.clip("Song", media: song, from: 20, seconds: 9, video: false), hidden = copy.clip("Other song", media: other, from: 0, seconds: 9, video: false)
            // It starts two seconds into the clip it hangs from, which itself starts twelve seconds into its media.
            var fields: [String: Plist] = ["displayName": .string(""), "activeVariant": shown, "stackItems": copy.list([shown, hidden]), "anchoredLane": .int(-1), "anchorPair": .string(own ? "{(0/1),(14/1)}" : "{(20/1),(14/1)}")]
            if own { fields["clippedRange"] = ClipFixture.range(0, 9) }
            let audition = copy.object("FFAnchoredStack", fields)
            let first = copy.clip("Talk", media: camera, from: 12, seconds: 10, hung: [audition]), second = copy.clip("More talk", media: camera, from: 30, seconds: 5)
            let timeline = try MixTimeline(clipboard: copy.timeline([first, second], seconds: 15))
            expect(timeline.clips.map(\.name) == ["Talk", "Song", "More talk"], "the clip an audition shows is read, the others are not: \(timeline.clips.map(\.name))")
            if let clip = timeline.clips.first(where: { $0.name == "Song" }) {
                expect(clip.audition && clip.row == .connected && clip.start == 50 && clip.frames == 225 && clip.sourceStart == 20, "it stands where the audition does: \(clip.start), \(clip.frames) frames, from \(clip.sourceStart)")
                expect(MixPlanner.decide(clip, levels: ClipLevels(peak: -1, trimmedPeak: -2, loud: -10, floor: -14, count: 180, spread: 0), seconds: 9, targets: MixTargets()).kind == .music, "and its music is set like any other")
            }
            let report = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, talking(timeline.clips)), gains: [:], offline: [], notes: [], targets: MixTargets())
            expect(report.contains("1 audition not finalized: 00:00:02:00"), "the report counts it with the auditions not finalized")
        }
    }

    /// A compound, multicam or synchronized clip, in the main storyline and connected to a clip. It is named with its place, and what
    /// is inside it is not taken for clips of this timeline. 3.4.2 knew the synchronized ones in the main storyline only: it counted the
    /// others there as clips without speech, passed over the connected ones, and planned what is in a connected synchronized one.
    static func holding() throws {
        for kind in ClipFixture.Holding.allCases {
            var copy = ClipFixture()
            let camera = copy.media("Original Media/talk.mov")
            let (one, two, three, four) = (copy.clip("Inside 1", media: camera, from: 0, seconds: 4), copy.clip("Inside 2", media: camera, from: 9, seconds: 4), copy.clip("Row 1", media: camera, from: 20, seconds: 2), copy.clip("Row 2", media: camera, from: 30, seconds: 2))
            let main = copy.holding(kind, "Main", [one], seconds: 5), hung = copy.holding(kind, "Hung", [two], seconds: 3, at: (0, 52)), row = copy.storyline([three, four], at: (0, 53))
            let talk = copy.clip("Talk", media: camera, from: 50, seconds: 8, hung: [hung, row])
            let timeline = try MixTimeline(clipboard: copy.timeline([main, talk], seconds: 13))
            let found = timeline.clips.map { "\($0.name) \($0.row) \($0.start) \($0.frames)\($0.nested ? " holds clips" : "")" }
            expect(found == ["Main main 0 125 holds clips", "Talk main 125 200", "Hung connected 175 75 holds clips", "Row 1 storyline 200 50", "Row 2 storyline 250 50"], "\(kind): \(found)")
            expect(timeline.clips.filter(\.nested).allSatisfy { !$0.hasAudio && $0.media == nil }, "\(kind): and nothing in it is measured for the whole")
            let report = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, talking(timeline.clips.filter { !$0.nested })), gains: [:], offline: [], notes: [], targets: MixTargets())
            expect(report.contains("2 clips hold other clips") && report.contains("00:00:00:00  Main") && report.contains("00:00:07:00  Hung") && !report.contains("Inside"), "\(kind): the report names both: \(report)")
            try quiet(kind)
        }
    }

    /// Final Cut makes compound clips of titles, logos and pictures as well, and in those there is nothing to balance. Looked at on
    /// 2026-12-23 in a real copy of eleven such clips. One of them holds a second, as in a real project with grouped lower thirds.
    static func quiet(_ kind: ClipFixture.Holding) throws {
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov"), photo = copy.media("Original Media/photo.png", hasAudio: false)
        func still(_ name: String, _ hung: [Plist] = []) -> Plist {
            copy.object("FFAnchoredMediaComponent", ["displayName": .string(name), "persistentID": .string("id-" + name), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": photo, "clippedRange": ClipFixture.range(0, 6), "anchoredItems": copy.list(hung)])
        }
        let title = copy.object("FFAnchoredGeneratorComponent", ["displayName": .string("Name"), "persistentID": .string("id-Name"), "clippedRange": ClipFixture.range(0, 6)])
        let voice = copy.voiceOver("Voice", media: camera, from: 0, seconds: 2, at: (0, 1)), words = copy.clip("Words", media: camera, from: 0, seconds: 4)
        let logo = copy.holding(kind, "Logo", [still("Picture", [title])], seconds: 3), group = copy.holding(.compound, "Group", [logo], seconds: 3), take = copy.audition([still("Take 1"), words])
        let inside: [(String, [Plist], Bool)] = [("Title", [title], false), ("Picture with a title", [still("Picture 2", [title])], false), ("Logo in a clip", [logo], false), ("Group in a clip", [group], false), ("Nothing", [], false),
                                                 ("Picture with a voice", [still("Picture 3", [voice])], true), ("Second is talk", [title, words], true), ("Talk in a clip", [copy.holding(.compound, "Talk", [words], seconds: 3)], true), ("Audition", [take], true)]
        let held = inside.map { copy.holding(kind, $0.0, $0.1, seconds: 3) }, off = copy.holding(kind, "Switched off", [words], seconds: 3)
        // A voice that hangs on a title is in the timeline itself.
        let under = copy.holding(kind, "Title under a voice", [title], seconds: 3, hung: [copy.voiceOver("Voice on a title", media: camera, from: 0, seconds: 2, at: (0, 1))])
        let talk = copy.clip("Talk", media: camera, from: 50, seconds: 8, hung: [copy.holding(kind, "Hung title", [title], seconds: 2, at: (0, 51)), copy.holding(kind, "Hung talk", [words], seconds: 2, at: (0, 54))])
        guard var outer = try BinaryPlist.read(copy.timeline(held + [off, under, talk], seconds: 41)).dict, var archive = try outer["ffpasteboardobject"]?.data.map({ try KeyedArchive(data: $0) }) else { return expect(false, "the copy can be opened") }
        if let index = off.uid, case .dict(var fields) = archive.objects[index] {
            fields["playEnable"] = .bool(false)
            archive.objects[index] = .dict(fields)
        }
        outer["ffpasteboardobject"] = .data(archive.data())
        let timeline = try MixTimeline(clipboard: BinaryPlist.write(.dict(outer))), wanted = inside.filter(\.2).map(\.0) + ["Hung talk"]
        expect(timeline.clips.filter(\.nested).map(\.name) == wanted && timeline.clips.filter { $0.holdsClips }.count == inside.count + 4 && timeline.clips.filter(\.hasAudio).map(\.name) == ["Voice on a title", "Talk"], "\(kind): with sound inside: \(timeline.clips.filter(\.nested).map(\.name)) of \(timeline.clips.map(\.name))")
        let report = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, talking(timeline.clips.filter(\.hasAudio))), gains: [:], offline: [], notes: [], targets: MixTargets())
        expect(report.contains("\(wanted.count) clips hold other clips") && !report.contains("Hung title") && !report.contains("Title under") && !report.contains("Logo"), "\(kind): only those are in the report: \(report)")
        // Without the timeline that belongs to it nobody can say, and the clip is named. A synchronized clip needs none.
        archive.setMembers(archive.top["media"]!.uid!, archive.members(archive.top["media"]!.uid).filter { archive.className($0) != "FFAnchoredSequence" })
        outer["ffpasteboardobject"] = .data(archive.data())
        let bare = try MixTimeline(clipboard: BinaryPlist.write(.dict(outer))).clips.filter(\.nested).map(\.name)
        expect(bare == (kind == .synchronized ? inside.filter { $0.2 || ["Group in a clip"].contains($0.0) }.map(\.0) + ["Hung talk"] : inside.map(\.0) + ["Title under a voice", "Hung title", "Hung talk"]), "\(kind): without the timelines: \(bare)")
    }

    /// The other two signs of a clip that holds clips, for what an older library may have: a clip inside it without any mark, and
    /// sound that comes from something that is no media file.
    static func nested() throws {
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov"), photo = copy.media("Original Media/photo.png")
        let talk = copy.clip("Talk", media: camera, from: 12, seconds: 6), inner = copy.clip("Inside", media: camera, from: 40, seconds: 6)
        let compound = copy.object("FFAnchoredCollection", ["displayName": .string("Compound"), "persistentID": .string("id-Compound"), "clippedRange": ClipFixture.range(0, 6), "unclippedStart": .string("0/1"), "containedItems": copy.list([inner])])
        let sequence = copy.object("FFMediaRef", ["mediaIdentifier": .string("sequence-1"), "library": .string("library-1")])
        let multicam = copy.clip("Multicam", media: sequence, from: 0, seconds: 6)
        // None of these holds clips: a still, a picture without sound in an ordinary clip, a title and a sound file.
        let still = copy.object("FFAnchoredMediaComponent", ["displayName": .string("Still"), "persistentID": .string("id-Still"), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": photo, "clippedRange": ClipFixture.range(0, 6)])
        let picture = copy.object("FFAnchoredMediaComponent", ["displayName": .string("Mute - v1"), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": photo, "clippedRange": ClipFixture.range(0, 600)])
        let mute = copy.object("FFAnchoredCollection", ["displayName": .string("Mute"), "persistentID": .string("id-Mute"), "clippedRange": ClipFixture.range(0, 6), "unclippedStart": .string("0/1"), "containedItems": copy.list([picture])])
        let title = copy.object("FFAnchoredGeneratorComponent", ["displayName": .string("Title"), "persistentID": .string("id-Title"), "clippedRange": ClipFixture.range(0, 6)])
        let sound = copy.clip("Sound", media: camera, from: 3, seconds: 6, video: false)
        let plain = copy.timeline([talk, compound, multicam, still, mute, title, sound], seconds: 42)
        // The same with the sequence among the files that come with the copy, holding a clip with a file of its own.
        guard var outer = try BinaryPlist.read(plain).dict, var archive = try outer["ffpasteboardobject"]?.data.map({ try KeyedArchive(data: $0) }), let event = archive.top["media"]?.uid else { return expect(false, "the copy can be opened") }
        let kind = archive.add(.dict(["$classname": .string("FFAnchoredSequence"), "$classes": .array([.string("FFAnchoredSequence"), .string("NSObject")])]))
        let file = archive.add(.dict(["NS.keys": .array([.string("bookmark")]), "NS.objects": .array([archive.add(.data(Data([1, 2, 3])))])]))
        let entry = archive.add(.dict(["$class": kind, "mediaIdentifier": .string("sequence-1"), "primaryObject": file]))
        archive.setMembers(event, archive.members(event) + [entry.uid!])
        outer["ffpasteboardobject"] = .data(archive.data())
        for clipboard in [plain, BinaryPlist.write(.dict(outer))] {
            let timeline = try MixTimeline(clipboard: clipboard)
            expect(timeline.clips.map(\.name) == ["Talk", "Compound", "Multicam", "Still", "Mute", "Title", "Sound"], "every clip is read: \(timeline.clips.map(\.name))")
            expect(timeline.clips.filter(\.nested).map(\.name) == ["Compound", "Multicam"], "only the clips that hold clips are called that: \(timeline.clips.filter(\.nested).map(\.name))")
            expect(timeline.clips.filter(\.nested).allSatisfy { !$0.hasAudio && $0.media == nil }, "and they are not measured")
            let heard = timeline.clips.filter { $0.name == "Talk" }
            for scope in [BalanceScope.voices, .music] {
                let report = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, talking(heard)), gains: [:], offline: [], notes: [], targets: MixTargets(), scope: scope)
                expect(report.contains("2 clips hold other clips") && report.contains("00:00:06:00  Compound") && report.contains("00:00:12:00  Multicam"), "the \(scope.rawValue) report names them and says where they are")
                if scope == .voices { expect(report.contains("Left alone: 4 clips with no speech"), "and does not count them as silent") }
            }
            let nothing = MixReport.text(project: "Test", timeline: timeline, decisions: plan(timeline, [:]), gains: [:], offline: [], notes: [], targets: MixTargets())
            expect(nothing.contains("2 clips hold other clips"), "a project with no other dialogue names them too")
        }
    }

    /// Footage of nearly the project's frame rate, which Final Cut fits to it. The clip's clock goes at that pace from timecode zero
    /// on, so by a phone's timecode it is up to a minute and a half off. The file is read where the clip plays, and the records for
    /// Undo keep the clip's clock, as the ones written before 3.5 have it.
    static func fitted() throws {
        // Real clips of a project of 29.97 frames: one from the beginning of its recording, one at 18:06, and one at half speed.
        let slow = [(own: 0.0, plays: 5653.6813666666667), (own: 35.7106666, plays: 5725.1027166666663)], slower = [(own: 0.0, plays: 3723.0667), (own: 20, plays: 3733.0667)]
        let cases: [(name: String, first: Double, own: Double, seconds: Double, box: String?, speed: [(own: Double, plays: Double)]?, clock: Double, place: (Double, Double))] = [
            ("Morning", 1960.05, 1977, 10.01, "60 converted to 59.94", nil, 16.95, (14.975, 10)), ("Evening", 65166.0333, 65231.4, 1.8018, "60 converted to 59.94", nil, 65.3667, (0.2, 1.8)),
            ("Slowed down", 5648.0333, 0, 10.01, "60 converted to 59.94", slow, 5.648, (0, 20)), ("Slowed down in 60", 3726.7897, 0, 10, "59.94 converted to 60", slower, -3.723, (0, 5.005)), ("Film", 36000, 37501.0417, 8, "25 converted to 24", nil, 1501.0417, (1, 7.68)),
            ("Faster", 12789.902, 12267, 8, "23.98 converted to 25", nil, -522.902, (1.001, 8.342)), ("Untouched", 1960.05, 1977, 10.01, nil, nil, 16.95, (16.95, 10.01)),
        ]
        for one in cases {
            var copy = ClipFixture(frame: RationalTime(1001, 30000))
            let media = copy.media("Original Media/talk.mov", origin: one.first)
            var extra: [String: Plist] = ["unclippedStart": .string("\(Int64((one.first * 6000).rounded()))/6000")]
            if let box = one.box { extra["audioEffects"] = copy.converted(box) }
            if let speed = one.speed { extra["effectStack"] = speedChange(&copy, speed) }
            let clip = copy.clip(one.name, media: media, from: one.own, seconds: one.seconds, origin: one.first, extra: extra)
            guard let read = try MixTimeline(clipboard: copy.timeline([clip], seconds: one.seconds)).clips.first else { expect(false, "\(one.name) is read"); continue }
            let found = read.recorded(1001.0 / 30000), told = found.map { String(format: "%.3f s, %.3f s long", $0.start, $0.seconds) } ?? "nowhere"
            expect(found.map { abs($0.start - one.place.0) < 0.02 && abs($0.seconds - one.place.1) < 0.02 } == true, "\(one.name) plays from \(one.place.0), \(one.place.1) s long: \(told)")
            expect(abs((read.stretch(1001.0 / 30000)?.start ?? 0) - one.clock) < 0.01, "\(one.name): by its own clock \(read.stretch(1001.0 / 30000)?.start ?? 0)")
        }
        // A picture alone, for the edits: in the file's seconds as well.
        var copy = ClipFixture()
        let film = copy.media("Original Media/film.mov", origin: 1960.05)
        let picture = copy.object("FFAnchoredMediaComponent", ["displayName": .string("B-roll - v1"), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": film, "clippedRange": ClipFixture.range(1960.05, 48)])
        let roll = copy.object("FFAnchoredCollection", ["displayName": .string("B-roll"), "persistentID": .string("id-B-roll"), "clippedRange": ClipFixture.range(1977, 4), "unclippedStart": .string("1176030/600"), "containedItems": copy.list([picture]),
                                                        "videoEffects": copy.converted("60 converted to 59.94")])
        let shown = try MixTimeline(clipboard: copy.timeline([roll], seconds: 4)).clips.first
        expect(abs((shown?.picture?.start ?? 0) - 14.975) < 0.001 && shown?.fitted.pace == 60000.0 / 1001 / 60, "a picture alone begins at \(shown?.picture?.start ?? 0) of its file")
    }

    /// A speed change that was taken back leaves its effect on the clip, with a map that gives every moment as itself (one
    /// clip of a real project carries one). Such a clip plays at its own speed and is set by its own sound. Any other map
    /// is a speed change, and so is one that does not cover the clip.
    static func speed() throws {
        let maps: [(name: String, moments: [(own: Double, plays: Double)], retimed: Bool)] = [
            ("As it was", [(10, 10), (20, 20)], false), ("In three parts", [(10, 10), (14, 14), (20, 20)], false),
            ("Twice as fast", [(10, 10), (20, 30)], true), ("A little slow", [(10, 10), (20, 19.9)], true), ("Backwards", [(10, 20), (20, 10)], true),
            ("Held in the middle", [(10, 10), (13, 13), (15, 13), (20, 18)], true), ("Shifted", [(10, 12), (20, 22)], true),
            ("Too short a map", [(10, 10), (15, 15)], true), ("One moment", [(12, 12)], true), ("No map", [], true),
        ]
        var copy = ClipFixture()
        let camera = copy.media("Original Media/talk.mov")
        let clips = maps.map { map in copy.clip(map.name, media: camera, from: 12, seconds: 6, extra: ["effectStack": speedChange(&copy, map.moments)]) }
        let timeline = try MixTimeline(clipboard: copy.timeline(clips, seconds: Double(maps.count) * 6))
        for map in maps {
            let clip = timeline.clips.first { $0.name == map.name }
            expect(clip?.retimed == map.retimed, "\(map.name): \(clip?.retimed == true ? "a" : "no") speed change")
        }

        // Where in its file such a clip plays. Final Cut stretches the clip's whole clock, the recording's first timecode with
        // it, so the clip's own start names some other place: until 3.4.2 talk with a speed change was measured past the end of
        // its file, or in its first seconds, and left out. The first two are real clips, with their numbers.
        let places: [(name: String, first: Double, own: Double, seconds: Double, moments: [(own: Double, plays: Double)], place: ClosedRange<Double>?)] = [
            ("Half speed", 68670.0333, 137354.0667, 2.3333, [(137340.0667, 68670.0333), (137381.9667, 68690.9833)], 7.0...8.1667),
            ("Very slow", 65014.0333, 433573.1117, 0.9, [(433426.89, 65014.0333), (433575.445, 65036.3167)], 21.933...22.068),
            ("Fast", 3600, 1810, 5, [(1800, 3600), (2100, 4200)], 20...30), ("Fast, no timecode", 0, 10, 5, [(0, 0), (300, 600)], 20...30),
            ("Played backwards", 3600, 3610, 10, [(3600, 3700), (3700, 3600)], 80...90), ("Slow, then fast", 0, 8, 5, [(0, 0), (10, 10), (15, 20)], 8...16),
            ("There and back", 0, 5, 7, [(0, 0), (10, 10), (20, 0)], 5...10), ("After the fast part", 0, 14, 2, [(0, 0), (5, 10), (30, 35)], 19...21),
            ("Off the map", 0, 12, 6, [(10, 10), (15, 20)], nil), ("One point", 0, 12, 6, [(12, 13)], nil),
        ]
        for place in places {
            var copy = ClipFixture()
            let media = copy.media("Original Media/talk.mov", origin: place.first)
            let clip = copy.clip(place.name, media: media, from: place.own, seconds: place.seconds, extra: ["effectStack": speedChange(&copy, place.moments)])
            let read = try MixTimeline(clipboard: copy.timeline([clip], seconds: place.seconds)).clips.first
            let found = read?.stretch(0.04), told = found.map { String(format: "%.3f s, %.3f s long", $0.start, $0.seconds) } ?? "nowhere"
            if let wanted = place.place {
                expect(read?.retimed == true && found.map { abs($0.start - wanted.lowerBound) < 0.02 && abs($0.start + $0.seconds - wanted.upperBound) < 0.02 } == true, "\(place.name) plays from \(wanted.lowerBound) to \(wanted.upperBound) of its file, not \(told)")
            } else { expect(read?.retimed == true && found == nil, "\(place.name): the place cannot be told, and is not made up: \(told)") }
        }
        // Sped up further on, and cut before that: the clip plays as it was recorded, from where its clock says.
        var cut = ClipFixture()
        let whole = cut.media("Original Media/talk.mov", origin: 100)
        let piece = cut.clip("Before the fast part", media: whole, from: 102, seconds: 6, extra: ["effectStack": speedChange(&cut, [(100, 100), (110, 110), (115, 120)])])
        let before = try MixTimeline(clipboard: cut.timeline([piece], seconds: 6)).clips.first
        expect(before?.retimed == false && before?.stretch(0.04)?.start == 2, "a speed change after the clip's end is not its own: \(String(describing: before?.stretch(0.04)))")
    }

    // MARK: What is measured of a file

    /// Every clip of a recording is measured with the same tracks. A microphone that is silent in one part of it made that
    /// part a one-channel recording, 3 dB louder and set to another volume than the clip before the cut.
    @MainActor static func alike() async throws {
        let voice = talk(), half = voice.enumerated().map { $0.offset < rate * 4 ? $0.element : 0 }, never = [Double](repeating: 0, count: voice.count)
        let one = try wav("first microphone.wav", [voice]), stops = try wav("second microphone.wav", [half]), none = try wav("no microphone.wav", [never])
        func clip(_ name: String, _ url: URL, from start: Double, frames: Int = 75) throws -> MixClip {
            var clip = MixClip(id: name, name: name, row: .main, start: 0, frames: frames)
            clip.media = MediaReference(relativePath: url.lastPathComponent, fileSize: 1, bookmark: try url.bookmarkData())
            clip.sourceStart = start
            return clip
        }
        func timeline(_ clips: [MixClip]) -> MixTimeline { var timeline = MixTimeline(frame: RationalTime(1, 25)); timeline.clips = clips; return timeline }
        let two = try await movie("two microphones.mov", [one, stops]), lone = try await movie("one microphone.mov", [one, none])
        var found = try await AudioBalance().measure(timeline([try clip("Both", two, from: 0), try clip("One", two, from: 5), try clip("Alone", lone, from: 0), try clip("Alone too", lone, from: 5)]), editor: 0).levels
        expect(found["Both"]?.oneChannel == false && found["One"]?.oneChannel == false && near(found["One"]?.loud, (found["Both"]?.loud ?? 0) - 6.02), "both clips are measured on both tracks: \(text(found["Both"]?.loud)) and \(text(found["One"]?.loud))")
        expect(found["Alone"]?.oneChannel == true && found["Alone too"]?.oneChannel == true && found["Alone"]?.loud == found["Alone too"]?.loud, "and with a track that is silent throughout, both on the other one")
        // Only the parts a timeline uses decide.
        found = try await AudioBalance().measure(timeline([try clip("One", two, from: 5), try clip("One more", two, from: 4.5)]), editor: 0).levels
        expect(found["One"]?.oneChannel == true && found["One more"]?.oneChannel == true, "a track that is silent wherever the file is used does not count")

        // A clip with a speed change is measured where it plays. One whose place cannot be told is not measured, and is named.
        let loudThenQuiet = try wav("loud then quiet.wav", [talk(0.2, seconds: 4) + talk(0.02, seconds: 4)])
        var slow = try clip("Slow", loudThenQuiet, from: 0), lost = try clip("Lost", loudThenQuiet, from: 0)
        slow.retimed = true; slow.played = 4.5...7.5
        lost.retimed = true
        // And footage that Final Cut fitted from 60 frames to 59.94, whose clock is 4 seconds ahead by an hour of timecode.
        var fitted = try clip("Fitted", loudThenQuiet, from: 4.5045)
        fitted.fitted = (1 / 1.001, 4000 * (1 / 1.001 - 1))
        let project = timeline([try clip("Loud", loudThenQuiet, from: 0.5), try clip("Quiet", loudThenQuiet, from: 4.5), slow, lost, fitted])
        let measured = try await AudioBalance().measure(project, editor: 0)
        found = measured.levels
        expect(found["Slow"]?.loud == found["Quiet"]?.loud && near(found["Slow"]?.loud, (found["Loud"]?.loud ?? 0) - 20), "a slowed clip is measured where it plays: \(text(found["Slow"]?.loud)), not \(text(found["Quiet"]?.loud))")
        expect(near(found["Fitted"]?.loud, found["Loud"]?.loud ?? 0), "one with a clock of its own is measured where it plays: \(text(found["Fitted"]?.loud)), not \(text(found["Loud"]?.loud))")
        expect(found["Lost"] == nil && measured.offline.isEmpty && measured.unreadable.isEmpty, "one that cannot be followed is not measured, and its file is not to blame")
    }

    // MARK: A system that stops handing out sound

    /// Takes the place of the system's reader. After so many pieces it does not come back any more, until it is let go.
    final class Stopping: @unchecked Sendable {
        private let gate = NSCondition(), pieces: Int
        private var count = 0, isOpen = false, held = 0
        init(after pieces: Int) { self.pieces = pieces }

        func next(_ output: AVAssetReaderTrackOutput) -> CMSampleBuffer? {
            gate.lock()
            count += 1
            if count > pieces {
                held += 1
                while !isOpen { gate.wait() }
                held -= 1
            }
            gate.unlock()
            return output.copyNextSampleBuffer()
        }
        /// How many reads wait in here, and how many pieces were asked for so far.
        var waiting: Int { gate.withLock { held } }
        var asked: Int { gate.withLock { count } }
        func letGo() { gate.withLock { isOpen = true; gate.broadcast() } }
    }

    /// On macOS 27.2 the system now and then stops handing out sound, and never begins again in the same program. Until 3.4.2 a
    /// balance waited for it for good. Now every read is answered, and a run ends by that before it has changed anything.
    @MainActor static func standstill() async throws {
        let usual = SoundReader.next, patience = SoundReader.patience
        guard !SoundReader.isStuck else { expect(false, "the system stopped handing out sound on the way. That happens on macOS 27.2: run these checks again."); return }
        expect(patience == 60, "a read may go for a minute without being given anything, not for \(patience) s")
        // Without an answer these checks would wait for good too.
        let limit = Task.detached {
            try await Task.sleep(for: .seconds(90))
            print("FAILED: a read that does not come back is waited for")
            try? FileManager.default.removeItem(at: folder)
            exit(1)
        }
        defer { limit.cancel() }
        func seconds(_ work: () async throws -> Void) async rethrows -> Double { let began = Date(); try await work(); return Date().timeIntervalSince(began) }
        func waits(_ condition: () -> Bool) async throws { while !condition() { try await Task.sleep(for: .milliseconds(5)) } }
        /// Everything as it was, with the reads of before gone. One that is still under way keeps the clock at the pace it began with.
        func anew(_ reader: Stopping) async throws {
            reader.letGo()
            try await waits { reader.waiting == 0 && SoundReader.underWay == 0 }
            (SoundReader.next, SoundReader.patience, SoundReader.isStuck) = (usual, patience, false)
        }

        let voice = talk(), other = talk(0.05, pitch: 700)
        let one = try wav("lone voice.wav", [voice]), pair = try wav("pair.wav", [voice, other]), four = try wav("four.wav", [voice, other, other, voice])
        let two = try await movie("two tracks.mov", [one, try wav("guest.wav", [other])]), files = [one, pair, four, two]
        var clip = MixClip(id: "Clip", name: "Clip", row: .main, start: 0, frames: 150), timeline = MixTimeline(frame: RationalTime(1, 25))
        clip.media = MediaReference(relativePath: "two tracks.mov", fileSize: 1, bookmark: try two.bookmarkData())
        clip.sourceStart = 1
        timeline.clips = [clip]
        let project = timeline, said = "macOS stopped handing out sound, so nothing was changed. Choose the command again."
        /// What each of them says when it has nothing to go by.
        let readers: [(name: String, answer: () async -> String)] = [
            ("the meter", { if case .unreadable = await LevelMeter.read(two, from: 1, duration: 6) { return "nothing" }; return "levels" }),
            ("the echo meter", { await EchoMeter.levels(of: two, from: 1, duration: 6) == nil ? "nothing" : "levels" }),
            ("captions", { do { return "\(try await Transcriber.extract(one, from: 1, to: 7).count) bytes" } catch { return error.localizedDescription } }),
            ("captions of two tracks", { do { return "\(try await Transcriber.extract(two, from: 1, to: 7).count) bytes" } catch { return error.localizedDescription } }),
            ("the balance", { do { return "\(try await AudioBalance().measure(project, editor: 0).levels.count) clips" } catch { return error.localizedDescription } }),
        ]
        func isSaid(_ name: String, _ answer: String) -> Bool { answer == (name.hasSuffix("meter") ? "nothing" : said) }

        // Everything is read through the place that is watched. Whatever was read past it could stand still without being noticed.
        SoundReader.next = { _ in nil }
        for file in files {
            if case .measured = await LevelMeter.read(file, from: 1, duration: 6) { expect(false, "\(file.lastPathComponent) is measured past the watch") }
            let echo = await EchoMeter.levels(of: file, from: 1, duration: 6), sound = try? await Transcriber.extract(file, from: 1, to: 7)
            expect(echo == nil, "\(file.lastPathComponent): the echo meter reads past the watch")
            expect(sound == nil, "\(file.lastPathComponent): the captions read past the watch")
        }
        // A read that breaks off is no shorter sound: what is missing would count as silence. Of several tracks one is enough.
        for file in files {
            let last = try await AVURLAsset(url: file).loadTracks(withMediaType: .audio).last!.trackID, pieces = OSAllocatedUnfairLock(initialState: 0)
            SoundReader.next = { output in output.track.trackID == last && pieces.withLock { $0 += 1; return $0 > 2 } ? nil : usual(output) }
            var isUnreadable = false
            if case .unreadable = await LevelMeter.read(file, from: 1, duration: 6) { isUnreadable = true }
            pieces.withLock { $0 = 0 }
            let echo = await EchoMeter.levels(of: file, from: 1, duration: 6)
            pieces.withLock { $0 = 0 }
            var captions = "sound"
            do { _ = try await Transcriber.extract(file, from: 1, to: 7) } catch { captions = error.localizedDescription }
            expect(isUnreadable && echo == nil && captions.hasPrefix("Could not read audio from \(file.lastPathComponent)."), "\(file.lastPathComponent) breaks off: unreadable \(isUnreadable), echo \(echo?.count ?? 0) levels, captions \(captions)")
        }
        SoundReader.next = usual

        // Eight reads at a time, as in a balance. All of them stand still, and all are answered.
        let before = await LevelMeter.levels(of: two, from: 1, duration: 6)
        var reader = Stopping(after: 10)
        (SoundReader.next, SoundReader.patience) = (reader.next, 1.5)
        var answers = 0
        let given = await seconds {
            answers = await withTaskGroup(of: Bool.self) { group in
                for number in 0..<8 { group.addTask { if case .unreadable = await LevelMeter.read(files[number % 4], from: 1, duration: 6) { return true }; return false } }
                return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
        }
        expect(answers == 8 && SoundReader.isStuck && reader.waiting > 0, "eight reads that stand still: \(answers) answered, \(reader.waiting) still wait")
        expect(given > 1.3 && given < 4, "they are given up on after \(given) s, not after 1.5")
        // Nothing more is asked of the system in this program. It would not come back either.
        let waiting = reader.waiting
        let took = try await seconds {
            for (name, answer) in readers { let answer = await answer(); expect(isSaid(name, answer), "\(name), when nothing comes any more: \(answer)") }
            _ = try await LevelMeter.tracks(in: [(two, 1, 6)])
        }
        expect(took < 2 && reader.waiting == waiting, "a stuck program begins more reads: \(took) s, \(reader.waiting) wait instead of \(waiting)")
        // The reads come back after all, long after they were given up on. That does no harm.
        try await anew(reader)
        let after = await LevelMeter.levels(of: two, from: 1, duration: 6)
        expect(before != nil && after?.loud == before?.loud && after?.windows == before?.windows, "and afterwards everything is read as before")

        // Each of them alone, standing still at its beginning and in the middle.
        for (name, answer) in readers {
            for pieces in [0, 3] {
                reader = Stopping(after: pieces)
                (SoundReader.next, SoundReader.patience) = (reader.next, 0.3)
                let answer = await answer()
                expect(isSaid(name, answer) && SoundReader.isStuck, "\(name) stands still after \(pieces) pieces: \(answer)")
                try await anew(reader)
            }
        }

        // A slow drive is not a standstill. This read takes longer than a piece may, and no piece does.
        SoundReader.patience = 1.6
        SoundReader.next = { Thread.sleep(forTimeInterval: 0.5); return usual($0) }
        var slow: ClipLevels?
        let long = await seconds { slow = await LevelMeter.levels(of: one, from: 1, duration: 6) }
        expect(slow != nil && long > 2 && !SoundReader.isStuck, "a slow read is given up on after \(long) s")

        // A run that is stopped does not wait for the minute to be over.
        for (name, answer) in readers {
            reader = Stopping(after: 2)
            (SoundReader.next, SoundReader.patience) = (reader.next, patience)
            let run = Task { await answer() }
            try await waits { reader.waiting > 0 }
            run.cancel()
            var answer = ""
            let took = await seconds { answer = await run.value }
            expect(took < 5 && !SoundReader.isStuck && answer != said, "\(name) ends \(took) s after it was stopped, with: \(answer)")
            // The read it left behind does not go on to the end of the sound: an hour of it would be under way beside the next command.
            let asked = reader.asked
            try await anew(reader)
            expect(reader.asked <= asked + 2, "\(name) reads \(reader.asked - asked) more pieces after it was stopped")
        }
        // The read it left behind stays under the clock, so that the next command finds out.
        reader = Stopping(after: 2)
        (SoundReader.next, SoundReader.patience) = (reader.next, 1.5)
        let run = Task { await LevelMeter.levels(of: one, from: 1, duration: 6) }
        try await waits { reader.waiting > 0 }
        run.cancel()
        _ = await run.value
        expect(!SoundReader.isStuck, "a stop alone is no standstill")
        let late = try await seconds { try await waits { SoundReader.isStuck } }
        expect(late < 10, "nobody hears of a read that a stopped run left behind, only after \(late) s")
        try await anew(reader)
    }

    // MARK: Films with many tracks

    /// Takes the place of reads: each is under way until it is let go.
    final class Held: @unchecked Sendable {
        private let gate = NSCondition()
        private var begun = [String](), over = Set<String>()

        func read(_ name: String, _ goesOn: () -> Bool, standsStill: Bool) -> String {
            gate.withLock {
                begun.append(name)
                while !over.contains(name), standsStill || goesOn() { gate.wait(until: Date() + 0.02) }
            }
            return name
        }
        var order: [String] { gate.withLock { begun } }
        func letGo(_ names: String...) { gate.withLock { over.formUnion(names); gate.broadcast() } }
    }

    /// Every read takes one of the 64 threads the system gives a program, and so does every track it opens. There are places for 48,
    /// and a read that does not find enough of them waits for its turn.
    @MainActor static func turns() async throws {
        let patience = SoundReader.patience
        let limit = Task.detached {
            try await Task.sleep(for: .seconds(60))
            print("FAILED: a read that waits for its places never gets them")
            try? FileManager.default.removeItem(at: folder)
            exit(1)
        }
        defer { limit.cancel() }
        func waits(_ condition: () -> Bool) async throws { while !condition() { try await Task.sleep(for: .milliseconds(5)) } }
        /// Reads that come one after the other, each with so many tracks.
        func come(_ held: Held, _ reads: [(String, Int)], standsStill: Bool = false) async throws -> [String: Task<String?, Never>] {
            var runs = [String: Task<String?, Never>]()
            for (name, tracks) in reads {
                let before = SoundReader.underWay
                runs[name] = Task.detached { await SoundReader.apart(tracks: tracks) { held.read(name, $0, standsStill: standsStill) } }
                try await waits { SoundReader.underWay > before }
            }
            try await Task.sleep(for: .milliseconds(100))
            return runs
        }

        // First come, first served. The lone track would fit in beside the first film, but the second was there before it.
        var held = Held(), runs = try await come(held, [("a", 27), ("b", 19), ("c", 1), ("d", 1), ("many", 50), ("e", 1)])
        expect(held.order.sorted() == ["a", "b"], "two reads and 46 tracks are open and no more: \(held.order)")
        held.letGo("b")
        try await waits { held.order.count > 3 }
        expect(Set(held.order) == ["a", "b", "c", "d"], "those that fit in begin as soon as there are places, and nobody passes another: \(held.order)")
        held.letGo("a", "c")
        try await Task.sleep(for: .milliseconds(100))
        expect(!held.order.contains("many"), "a film with more tracks than there are places waits until nothing else is read: \(held.order)")
        held.letGo("d")
        try await waits { held.order.contains("many") }
        try await Task.sleep(for: .milliseconds(100))
        expect(held.order.last == "many", "and is then read by itself: \(held.order)")
        held.letGo("many", "e")
        for (name, run) in runs { let answer = await run.value; expect(answer == name, "\(name) is answered with \(answer ?? "nothing")") }

        // A stop does not wait for a place, and lets those go on who came after.
        held = Held()
        runs = try await come(held, [("a", 27), ("b", 27), ("c", 1)])
        expect(held.order == ["a"], "the second film waits, and what came after it too: \(held.order)")
        runs["b"]!.cancel()
        let stopped = await runs["b"]!.value
        try await waits { held.order.count > 1 }
        expect(stopped == nil && held.order == ["a", "c"], "a read that was stopped while it waited never begins: \(held.order)")
        held.letGo("a", "b", "c")
        for name in ["a", "c"] { let answer = await runs[name]!.value; expect(answer == name, "\(name) is answered with \(answer ?? "nothing") after a stop") }
        try await waits { SoundReader.underWay == 0 }

        // Waiting is no standstill, however long it takes.
        SoundReader.patience = 0.3
        held = Held()
        runs = try await come(held, [("a", 47), ("b", 1)])
        try await Task.sleep(for: .seconds(1))
        expect(!SoundReader.isStuck && held.order == ["a"], "a read that waits for its place for longer than a piece may take is given up on")
        held.letGo("a", "b")
        for (name, run) in runs { let answer = await run.value; expect(answer == name, "\(name) is answered with \(answer ?? "nothing") after a long wait") }
        try await waits { SoundReader.underWay == 0 }
        // Behind one that stands still nobody waits for good.
        held = Held()
        runs = try await come(held, [("a", 47), ("b", 1)], standsStill: true)
        for (name, run) in runs { let answer = await run.value; expect(answer == nil, "\(name) is answered with \(answer ?? "nothing") when nothing comes any more") }
        expect(SoundReader.isStuck && held.order == ["a"], "the one that waits is told too, and does not begin: \(held.order)")
        held.letGo("a", "b")
        try await Task.sleep(for: .milliseconds(100))
        SoundReader.isStuck = false

        // A hundred reads of one track at once. Each works without a break for longer than a piece may take, and there are fewer
        // processor cores than reads that may begin: some wait for a thread, and that is no standstill either.
        SoundReader.patience = 0.6
        let busy = OSAllocatedUnfairLock(initialState: (now: 0, most: 0)), done = await withTaskGroup(of: Bool?.self) { group in
            for number in 0..<100 {
                group.addTask {
                    await SoundReader.apart { goesOn in
                        busy.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                        defer { busy.withLock { $0.now -= 1 } }
                        let end = Date() + (number < 24 ? 0.9 : 0.01)
                        while Date() < end { guard goesOn() else { return false } }
                        return true
                    }
                }
            }
            return await group.reduce(0) { $0 + ($1 == true ? 1 : 0) }
        }
        expect(done == 100 && !SoundReader.isStuck, "\(done) of 100 reads are answered while every core is at work")
        expect(busy.withLock { $0.most } <= 24, "\(busy.withLock { $0.most }) reads of one track at once")
        (SoundReader.isStuck, SoundReader.patience) = (false, patience)
    }

    /// A film with many tracks, a small piece of each in turn, as cameras write them.
    static func camera(_ name: String, _ sound: [Double], tracks: Int) async throws -> URL {
        let url = folder.appendingPathComponent(name), writer = try AVAssetWriter(outputURL: url, fileType: .mov), piece = rate / 25
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true)!
        let inputs = (0..<tracks).map { _ in AVAssetWriterInput(mediaType: .audio, outputSettings: format.settings) }
        for input in inputs { input.preferredMediaChunkDuration = CMTime(value: 1, timescale: 25); writer.add(input) }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for start in stride(from: 0, through: sound.count - piece, by: piece) {
            let block = try CMBlockBuffer(length: piece * 2)
            try sound[start..<(start + piece)].map { Int16($0 * 32767) }.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
            let buffer = try CMSampleBuffer(dataBuffer: block, formatDescription: format.formatDescription, numSamples: piece, presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(rate)), packetDescriptions: [])
            for input in inputs {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
                input.append(buffer)
            }
        }
        for input in inputs { input.markAsFinished() }
        await writer.finishWriting()
        return url
    }

    /// Eight clips at once of a film with seven tracks or more took every thread there is, and the balance ended with "macOS stopped
    /// handing out sound" each time it was chosen.
    static func crowded() async throws {
        guard !SoundReader.isStuck else { expect(false, "the system stopped handing out sound on the way. That happens on macOS 27.2: run these checks again."); return }
        let patience = SoundReader.patience
        SoundReader.patience = 5
        defer { SoundReader.patience = patience }
        let voice = talk(seconds: 10), film = try await camera("sixteen tracks.mov", voice, tracks: 16)
        let single = await LevelMeter.levels(of: try wav("one track.wav", [voice]), from: 1, duration: 8)
        var timeline = MixTimeline(frame: RationalTime(1, 25))
        timeline.clips = try (0..<24).map { number in
            var clip = MixClip(id: "\(number)", name: "Clip \(number)", row: .main, start: 0, frames: 200)
            clip.media = MediaReference(relativePath: film.lastPathComponent, fileSize: 1, bookmark: try film.bookmarkData())
            clip.sourceStart = 1
            return clip
        }
        do {
            let found = try await AudioBalance().measure(timeline, editor: 0).levels
            expect(found.count == 24 && found.values.allSatisfy { near($0.loud, (single?.loud ?? 0) + 3.01) }, "24 clips of a film with sixteen tracks: \(found.count) measured, at \(text(found.values.map(\.loud).min())), not \(text((single?.loud ?? 0) + 3.01))")
        } catch { expect(false, "24 clips of a film with sixteen tracks: \(error.localizedDescription)"); return }
        // The echo meter beside it, and a film with as many tracks as may be.
        let most = try await camera("most tracks.mov", talk(seconds: 4), tracks: 48)
        let read = await withTaskGroup(of: Bool.self) { group in
            for number in 0..<12 { group.addTask { number % 3 == 0 ? await LevelMeter.levels(of: most, from: 0.5, duration: 3) != nil : await EchoMeter.levels(of: film, from: 1, duration: 8)?.count == 800 } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        expect(read == 12 && !SoundReader.isStuck, "films with sixteen and with 48 tracks side by side: \(read) of 12 read")
        // One track each of a film with sixteen, a hundred at once: the threads of the reads count too.
        let asset = SoundReader.open(film), tracks = try await asset.loadTracks(withMediaType: .audio)
        _ = try await tracks[0].load(.formatDescriptions, .segments)
        let singles = await withTaskGroup(of: Int?.self) { group in
            for number in 0..<100 {
                nonisolated(unsafe) let track = tracks[number % 16]
                group.addTask { await SoundReader.apart { goesOn in
                    guard let sound = try? SoundTrack<Int16>(track, of: asset, in: nil) else { return 0 }
                    var count = 0
                    while goesOn(), let piece = sound.next() { count += piece.count }
                    return count
                } }
            }
            return await group.reduce(0) { $0 + ($1 == 10 * rate ? 1 : 0) }
        }
        expect(singles == 100 && !SoundReader.isStuck, "a track each of a film with sixteen: \(singles) of 100 read")
        // Nothing could be written any more either, and the next step would wait for good.
        guard !SoundReader.isStuck else { return }
        // From some 60 tracks on the system stands still over a single read. Such a film is one that cannot be read, and the rest goes on.
        let fifty = try await camera("fifty tracks.mov", talk(seconds: 1), tracks: 50)
        guard case .unreadable = await LevelMeter.read(fifty, from: 0, duration: 1), !SoundReader.isStuck else { expect(false, "a film with fifty tracks is opened"); return }
    }
}
