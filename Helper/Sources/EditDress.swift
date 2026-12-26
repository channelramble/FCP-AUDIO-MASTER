import AVFoundation
import Foundation
import ImageIO

/// What the author lays over a cut by hand: the card "Coming up" on the teaser, and the tone on a word.
///
/// Both can be files of the editor's own. They are looked for in the library by name, so that the new project uses the very
/// file the older ones use: `teaserCard` and `bleepSound` in the settings name them, `teaserCardPosition` says where the card
/// goes. Without a card the teaser gets a title, and without a sound a plain tone is made.
enum EditDress {
    /// The original of a library link, or the file itself. That is the path Final Cut has to be given: given another one, it
    /// would connect the clip in the library to that.
    static func real(_ file: URL) -> URL {
        let path = file.path
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return file }
        return URL(fileURLWithPath: target, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
    }

    /// Endings Final Cut knows for a picture and for a sound. With a file of any other in it, it refuses a whole project file.
    private static let pictures: Set = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "psd", "webp", "avif"]
    private static let sounds: Set = ["wav", "aif", "aiff", "aifc", "caf", "mp3", "m4a", "aac", "flac"]

    /// The media files of a library that have a name, with or without the ending, and one of these endings. There can be several:
    /// a picture and a film called "Coming up", or the same one in two events.
    static func files(_ name: String, _ endings: Set<String>, in library: URL) -> [URL] {
        let wanted = EditLibrary.plain(name).lowercased()
        return EditLibrary.events(in: library).sorted { $0.path < $1.path }.flatMap { event in
            let folder = event.appendingPathComponent("Original Media", isDirectory: true)
            return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).sorted { $0.path < $1.path }.filter { file in
                let own = file.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
                return own == wanted || (own as NSString).deletingPathExtension == wanted
            }.map(real).filter { endings.contains($0.pathExtension.lowercased()) && FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    static func card(in library: URL, defaults: UserDefaults = .standard) -> EditProject.Card? {
        let own = defaults.string(forKey: "teaserCard")
        for file in (own.map { [$0] } ?? ["coming up", "comingup", "coming-up", "coming_up"]).flatMap({ files($0, pictures, in: library) }) {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int else { continue }
            // It lies over the whole teaser. A photo that only happens to have the name would hide all of it.
            guard own != nil || isSeeThrough(source) else { continue }
            var card = EditProject.Card(name: file.deletingPathExtension().lastPathComponent, file: file, width: width, height: height)
            if let position = defaults.string(forKey: "teaserCardPosition"), position.split(separator: " ").compactMap({ Double($0) }).count == 2 { card.position = position }
            return card
        }
        return nil
    }

    /// Whether a picture has places one can see through, a twentieth of it at least. Looked at in small: the file alone cannot tell,
    /// because a screenshot is saved as one that could have them.
    private static func isSeeThrough(_ source: CGImageSource) -> Bool {
        let side = 64, small = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side * 4] as [CFString: Any]
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, small as CFDictionary),
              let room = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        room.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = room.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        return (0..<side * side).filter { pixels[$0 * 4 + 3] < 128 }.count * 20 >= side * side
    }

    /// The editor's own bleep, or a tone that is made once and kept.
    static func tone(in library: URL, defaults: UserDefaults = .standard, folder: URL? = nil) -> EditProject.Tone? {
        for file in defaults.string(forKey: "bleepSound").map({ files($0, sounds, in: library) }) ?? [] { if let tone = tone(at: file) { return tone } }
        let folder = folder ?? Toolkit.support
        let file = folder.appendingPathComponent("Bleep.wav")
        // Repair our own damaged file, but never replace a link to a disconnected drive.
        if let tone = tone(at: file) { return tone }
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? beep().write(to: file, options: .atomic)) != nil else { return nil }
        return tone(at: file)
    }

    private static func tone(at file: URL) -> EditProject.Tone? {
        guard let sound = try? AVAudioFile(forReading: file), sound.fileFormat.sampleRate > 0 else { return nil }
        let seconds = Double(sound.length) / sound.fileFormat.sampleRate
        guard seconds >= 0.2 else { return nil }
        var tone = EditProject.Tone(name: file.deletingPathExtension().lastPathComponent, file: file, seconds: seconds, channels: Int(sound.fileFormat.channelCount), rate: Int(sound.fileFormat.sampleRate), start: seconds >= 1 ? 0.25 : 0)
        if let loud = loudness(of: sound, from: tone.start) { tone.volume = min(12, max(-40, (wanted - loud).rounded())) }
        return tone
    }

    /// How loud a tone is in the finished video, in decibels: the average of the author's own in two vlogs, 6 to 7 under the voices.
    /// Every file is brought there, whatever its own level is.
    private static let wanted = -26.5

    /// How loud Final Cut plays a sound with its volume at 0, over one second of it. Nil when nothing is to be heard there.
    private static func loudness(of sound: AVAudioFile, from start: Double) -> Double? {
        let format = sound.processingFormat, frames = AVAudioFrameCount(format.sampleRate)
        sound.framePosition = min(sound.length, AVAudioFramePosition(start * format.sampleRate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), (try? sound.read(into: buffer, frameCount: frames)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { return nil }
        let channels = Int(format.channelCount), count = Int(buffer.frameLength)
        let power = (0..<channels).reduce(0.0) { sum, channel in sum + (0..<count).reduce(0.0) { $0 + Double(data[channel][$1]) * Double(data[channel][$1]) } } / Double(channels * count)
        // One channel is played on both sides, each at half its strength.
        return power > 1e-8 ? 10 * log10(power) - (channels == 1 ? 6.02 : 0) : nil
    }

    /// Ten seconds of 1,000 Hz as a sound file, half as loud as can be.
    static func beep(seconds: Int = 10, rate: Int = 48000) -> Data {
        var data = Data("RIFF".utf8)
        func add<Number: FixedWidthInteger>(_ number: Number) { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = seconds * rate * 2
        add(UInt32(36 + bytes))
        data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: "data".utf8)
        add(UInt32(bytes))
        for index in 0..<seconds * rate { add(Int16((sin(2 * .pi * 1000 * Double(index) / Double(rate)) * 16000).rounded())) }
        return data
    }
}
