import AppKit
import AVFoundation

/// A cut as macOS can play it, put together from the recordings' own files. Final Cut has no part in it, and no file is written.
struct ReviewFilm: @unchecked Sendable {
    /// What of a recording's file is played.
    struct Source: @unchecked Sendable {
        let asset: AVURLAsset
        var picture: AVAssetTrack?
        var sounds = [AVAssetTrack]()
        /// The picture as the file holds it, and how it is to be turned: a phone held upright records it lying on its side.
        var look = Look()
        var pictureRange = CMTimeRange.zero

        struct Look: Hashable {
            var width = 0.0, height = 0.0
            /// The turn, without where it moves the picture to.
            var turn = [1.0, 0, 0, 1]

            var transform: CGAffineTransform { CGAffineTransform(a: turn[0], b: turn[1], c: turn[2], d: turn[3], tx: 0, ty: 0) }
            /// Its size as it is seen.
            var size: CGSize { let seen = CGRect(x: 0, y: 0, width: width, height: height).applying(transform); return CGSize(width: abs(seen.width), height: abs(seen.height)) }

            /// Puts the picture into the middle of a frame, as large as it fits, or as the clip is set: filling the frame, at its own size,
            /// moved and scaled. `scale` is how large a pixel of the project is in this frame. Final Cut measures a position in hundredths of
            /// the frame's height, from the middle, upwards.
            func fitted(into frame: CGSize, as stand: Stand = Stand(), scale: Double = 1) -> CGAffineTransform {
                let seen = CGRect(x: 0, y: 0, width: width, height: height).applying(transform), across = frame.width / max(1, seen.width), up = frame.height / max(1, seen.height)
                let size = stand.fit == .fill ? max(across, up) : stand.fit == .unscaled ? scale : min(across, up), own = stand.placement ?? MixPlacement()
                return transform.concatenating(CGAffineTransform(translationX: -seen.midX, y: -seen.midY)).concatenating(CGAffineTransform(scaleX: size * own.width, y: size * own.height))
                    .concatenating(CGAffineTransform(translationX: frame.width / 2 + own.x / 100 * frame.height, y: frame.height / 2 - own.y / 100 * frame.height))
            }
        }

        /// What somebody has set about where the picture of a clip stands in the frame. Usually nothing.
        struct Stand: Equatable {
            var fit: MixFit?
            var placement: MixPlacement?
        }

        /// Opens a file. Nil when there is nothing in it that could be played. It can take seconds: a drive may be asleep.
        static func open(_ file: URL) async -> Source? {
            let asset = SoundReader.open(file)
            guard let tracks = try? await asset.load(.tracks) else { return nil }
            var source = Source(asset: asset)
            for track in tracks where track.mediaType == .video || track.mediaType == .audio {
                // A phone's film can hold its sound a second time, for headphones that follow the head. That one is switched off.
                guard let (isOn, canDecode) = try? await track.load(.isEnabled, .isDecodable), isOn, canDecode else { continue }
                if track.mediaType == .audio { source.sounds.append(track); continue }
                guard source.picture == nil, let (size, turn, range) = try? await track.load(.naturalSize, .preferredTransform, .timeRange), size.width > 0, size.height > 0 else { continue }
                (source.picture, source.pictureRange) = (track, range)
                source.look = Look(width: size.width, height: size.height, turn: [turn.a, turn.b, turn.c, turn.d].map { Double($0) })
            }
            return source.picture == nil && source.sounds.isEmpty ? nil : source
        }
    }

    let composition: AVMutableComposition
    var pictures: AVMutableVideoComposition?
    var sounds: AVMutableAudioMix?
    let seconds: Double
    let hasPicture: Bool

    /// The film of a cut. A piece whose file is not there is black and silent for as long as it lasts, so that everything after it stays
    /// in its place.
    static func make(_ pieces: [EditPiece], _ shoot: EditShoot, sources: [Int: Source], heard: [Int: EditSound] = [:]) -> ReviewFilm {
        let film = AVMutableComposition(), on = pieces.filter { $0.isOn && $0.frames > 0 }
        func time(_ frames: Int) -> CMTime { CMTime(value: Int64(frames) * shoot.frame.value, timescale: Int32(shoot.frame.timescale)) }
        // One track for the pictures of each kind. Nearly always there is only one kind, and then macOS needs no composer for it: a
        // film in 4K is decoded and shown as in any player.
        var pictures = [Source.Look: AVMutableCompositionTrack]()
        // The volume of a track takes two tenths of a second to change, whatever it is told: after a quiet clip the first word of the next one
        // would be far too loud. So a piece that is played at another volume than the one before it is on another track. Until that one
        // is needed again, its volume is right.
        var voices = [Int: (track: AVMutableCompositionTrack, pieces: [(range: CMTimeRange, gain: Float)])](), side = 0, before: Float?
        var shown = [(range: CMTimeRange, look: Source.Look?, stand: Source.Stand)](), at = 0
        for piece in on {
            defer { at += piece.frames }
            let whole = CMTimeRange(start: time(at), duration: time(piece.frames)), recording = shoot.recordings[piece.recording], asset = recording.asset
            guard let source = sources[piece.recording] else { shown.append((whole, nil, .init())); continue }
            // From the first timecode of the file on, as Final Cut counts.
            let begin = CMTimeSubtract(time(shoot.origin(of: asset) + piece.first), CMTime(value: asset.start.value, timescale: Int32(clamping: asset.start.timescale)))
            func place(_ track: AVAssetTrack, _ into: AVMutableCompositionTrack, from first: Int = 0, frames: Int, within range: CMTimeRange?) -> Bool {
                let begin = CMTimeAdd(begin, time(first))
                var wanted = CMTimeRange(start: CMTimeMaximum(begin, .zero), duration: time(frames))
                if let range { wanted = wanted.intersection(range) }
                guard wanted.duration > .zero else { return false }
                // What is missing at its beginning stays empty, so that picture and sound stay together.
                let late = CMTimeMaximum(CMTimeSubtract(wanted.start, begin), .zero)
                return (try? into.insertTimeRange(wanted, of: track, at: CMTimeAdd(time(at + first), late))) != nil
            }
            // A piece can go through several clips of the timeline, and each has a picture as it was set there, or none.
            for (first, end, stand) in Self.stands(of: piece, shoot) {
                let range = CMTimeRange(start: time(at + first), duration: time(end - first))
                guard let picture = source.picture, let stand else { shown.append((range, nil, .init())); continue }
                let track = pictures[source.look] ?? film.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                if let track { pictures[source.look] = track }
                shown.append((range, track.map { place(picture, $0, from: first, frames: end - first, within: source.pictureRange) } == true ? source.look : nil, stand))
            }
            guard !recording.isMute || recording.isUnheard else { continue }
            let gain = Self.gain(piece, shoot, heard[piece.recording])
            if let before, before != gain { side = 1 - side }
            before = gain
            for (number, sound) in source.sounds.enumerated() {
                let name = 2 * number + side
                if voices[name] == nil { voices[name] = film.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid).map { ($0, []) } }
                if let track = voices[name]?.track, place(sound, track, frames: piece.frames, within: nil) { voices[name]?.pieces.append((whole, gain)) }
            }
        }
        var out = ReviewFilm(composition: film, seconds: Double(at) / shoot.fps, hasPicture: !pictures.isEmpty)
        if pictures.count == 1, !shown.contains(where: { $0.look != nil && $0.stand != .init() }), let (look, track) = pictures.first { track.preferredTransform = look.fitted(into: look.size) } else if !pictures.isEmpty {
            // Upright and level films in one cut, or clips that somebody has moved or let fill the frame: each is put into the project's frame,
            // half the size, which is more than the window shows.
            let composer = AVMutableVideoComposition(), scale = min(1, 1920 / Double(max(shoot.width, shoot.height, 1)))
            composer.renderSize = CGSize(width: (Double(shoot.width) * scale / 2).rounded() * 2, height: (Double(shoot.height) * scale / 2).rounded() * 2)
            composer.frameDuration = time(1)
            composer.instructions = shown.map { range, look, stand in
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = range
                if let look, let track = pictures[look] {
                    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                    layer.setTransform(look.fitted(into: composer.renderSize, as: stand, scale: scale), at: range.start)
                    instruction.layerInstructions = [layer]
                }
                return instruction
            }
            out.pictures = composer
        }
        if voices.values.contains(where: { $0.pieces.contains { $0.gain != 1 } }) {
            let mix = AVMutableAudioMix()
            mix.inputParameters = voices.values.map { track, pieces in
                let own = AVMutableAudioMixInputParameters(track: track)
                // Steady over each piece, and from the end of the one before it on this track on.
                var end = CMTime.zero
                for piece in pieces {
                    let from = end == piece.range.start ? end : CMTimeAdd(end, CMTime(value: 5, timescale: 1000))
                    own.setVolumeRamp(fromStartVolume: piece.gain, toEndVolume: piece.gain, timeRange: CMTimeRange(start: CMTimeMinimum(from, piece.range.start), end: piece.range.end))
                    end = piece.range.end
                }
                return own
            }
            out.sounds = mix
        }
        return out
    }

    /// How the picture of a piece is set, from one of its frames to another: nil where it was taken off. A silence remover leaves hundreds of
    /// clips that are all set alike. They are one.
    static func stands(of piece: EditPiece, _ shoot: EditShoot) -> [(first: Int, end: Int, stand: Source.Stand?)] {
        var out = [(first: Int, end: Int, stand: Source.Stand?)]()
        for (first, setting) in shoot.settings(of: piece) {
            let stand = setting.isUnseen ? nil : Source.Stand(fit: setting.fit, placement: setting.placement)
            if let last = out.last { if last.stand == stand { continue }; out[out.count - 1].end = first - piece.first }
            out.append((first - piece.first, piece.frames, stand))
        }
        return out
    }

    /// How loud the voices of a piece are played, as a factor: the finished project has them all equally loud, and nobody should have to
    /// reach for the volume from a friend across the street to the next line at the desk. A shot without words stays as it is.
    static func gain(_ piece: EditPiece, _ shoot: EditShoot, _ sound: EditSound?) -> Float {
        guard let sound, !piece.phrases.isEmpty else { return 1 }
        let origin = shoot.place(of: 0, in: piece.recording), step = shoot.fps * EditSound.step
        let first = max(0, Int((Double(piece.first) - origin) / step)), end = min(sound.levels.count, Int((Double(piece.end) - origin) / step))
        guard end - first >= 5 else { return 1 }
        let sorted = sound.levels[first..<end].sorted(), loud = sorted[Int(0.9 * Double(sorted.count - 1))]
        guard loud > -70 else { return 1 }
        return pow(10, min(18, max(-12, -18 - loud)) / 20)
    }

    /// For one player. An item cannot be given to a second one.
    @MainActor func item() -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = pictures
        item.audioMix = sounds
        // Voices stay voices at twice the speed.
        item.audioTimePitchAlgorithm = .timeDomain
        return item
    }
}

/// The picture in the window. It shows a frame of the cut, or plays it.
///
/// Every change of the cut is a new film, and a player that is given one is black for a moment. So there are two of them, one behind the
/// other: the next film gets ready behind the picture that is there, and takes its place when its own is.
@MainActor
final class ReviewScreen: NSView {
    @MainActor
    private final class Deck {
        let player = AVPlayer(), layer: AVPlayerLayer
        var watches = [NSKeyValueObservation](), clock: Any?, end: NSObjectProtocol?

        init() {
            layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            // No brighter than the window around it by much: an HDR film would outshine the text otherwise.
            layer.preferredDynamicRange = .constrainedHigh
            layer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "contents": NSNull(), "opacity": NSNull()]
            player.actionAtItemEnd = .pause
            player.preventsDisplaySleepDuringVideoPlayback = true
            player.allowsExternalPlayback = false
        }

        func clear() {
            watches = []
            if let clock { player.removeTimeObserver(clock) }
            if let end { NotificationCenter.default.removeObserver(end) }
            (clock, end) = (nil, nil)
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    private var decks = [Deck(), Deck()]
    private var front: Deck { decks[0] }
    /// Counts the films, so that one that comes late is not shown over a newer one.
    private var number = 0
    /// Where the film that gets ready is to begin, and how fast it plays then.
    private var coming: (seconds: Double, rate: Float)?
    /// Where to go once the frame that is being looked for is there. With an arrow key held down, looking for each one would take all day.
    private var wanted: Double?, isSeeking = false
    private(set) var rate: Float = 0 { didSet { if (rate != 0) != (oldValue != 0) { watchOver() } } }
    /// Looks after the player while it plays.
    private var watch: Timer?
    /// Up to where it plays, for a single line.
    private(set) var stop: Double?

    /// Told where in the cut it is, ten times a second while it plays, and when it has come to the end, or to where it was to stop.
    var heard: (Double) -> Void = { _ in }
    var ended: () -> Void = {}
    /// Told that something is to come from the drive, and that it is there.
    var waits: (Bool) -> Void = { _ in }
    /// Told when a film cannot be played, with macOS's words.
    var failed: (String) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        for deck in decks.reversed() { layer?.addSublayer(deck.layer) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Picture of the video")
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for deck in decks { deck.layer.frame = bounds }
        CATransaction.commit()
    }

    /// Whether it plays, or is about to.
    var isPlaying: Bool { rate != 0 }
    /// It is to show or to play something, and nothing comes.
    var isWaiting: Bool { coming != nil || (isPlaying && front.player.timeControlStatus == .waitingToPlayAtSpecifiedRate) }
    /// Where in the cut it is, in seconds.
    var seconds: Double { coming?.seconds ?? wanted ?? max(0, front.player.currentTime().seconds.isFinite ? front.player.currentTime().seconds : 0) }

    /// Shows a film from a moment on: a still picture, or playing.
    func show(_ film: ReviewFilm, at seconds: Double, rate: Float = 0, until stop: Double? = nil) {
        number += 1
        let mine = number, next = decks[1], item = film.item()
        front.player.pause()
        next.clear()
        (self.rate, self.stop, coming, wanted, isSeeking) = (rate, stop, (seconds, rate), nil, false)
        waits(true)
        next.watches.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status, why = item.error?.localizedDescription
            Self.onMain {
                guard let self, self.number == mine else { return }
                if status == .failed { self.coming = nil; self.rate = 0; self.failed(why ?? "This film cannot be played."); return }
                guard status == .readyToPlay else { return }
                // Behind the picture the first frame is looked for, and then the two change places.
                next.player.seek(to: Self.time(seconds), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                    Self.onMain { self.settle(next, film, mine) }
                }
            }
        })
        next.player.replaceCurrentItem(with: item)
    }

    /// Waits until the film behind has its picture.
    private func settle(_ next: Deck, _ film: ReviewFilm, _ mine: Int) {
        guard number == mine, coming != nil, decks[1] === next else { return }
        guard film.hasPicture, !next.layer.isReadyForDisplay else { change(to: next, mine); return }
        next.watches.append(next.layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            let isReady = layer.isReadyForDisplay
            Self.onMain { if isReady { self?.change(to: next, mine) } }
        })
        // A film that begins with a gap has no picture there. Nobody waits for it longer than this.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in MainActor.assumeIsolated { self?.change(to: next, mine) } }
    }

    private func change(to next: Deck, _ mine: Int) {
        guard number == mine, let start = coming, decks[1] === next else { return }
        coming = nil
        let before = front
        decks.swapAt(0, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        next.layer.zPosition = 1
        before.layer.zPosition = 0
        CATransaction.commit()
        before.clear()
        next.clock = next.player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.passed(time.seconds, next) }
        }
        next.end = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: next.player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(next) }
        }
        next.watches.append(next.player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let isWaiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Self.onMain { if let self, self.front === next { self.waits(isWaiting) } }
        })
        waits(false)
        if let wanted { self.wanted = nil; seek(to: wanted) }
        if rate != 0 { next.player.rate = rate } else { heard(start.seconds) }
    }

    private func passed(_ seconds: Double, _ deck: Deck) {
        guard deck === front, coming == nil, !isSeeking, rate != 0, seconds.isFinite else { return }
        if let stop, seconds >= stop, rate > 0 { finish(deck); return }
        heard(max(0, seconds))
        if rate < 0, seconds <= 0.05 { finish(deck) }
    }

    /// Now and then macOS's player says that it plays, with everything it needs at hand, and stands still (seen once in a thousand keys, on
    /// macOS 27.2). It is told again then. At either end of the film there is nothing more to come.
    private func watchOver() {
        watch?.invalidate()
        guard rate != 0 else { watch = nil; return }
        var last = -1.0
        watch = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.coming == nil, !self.isSeeking, self.rate != 0, let item = self.front.player.currentItem, self.front.player.timeControlStatus == .playing else { last = -1; return }
                let now = self.front.player.currentTime().seconds
                guard now == last else { last = now; return }
                if self.rate < 0 ? now <= 0.05 : now >= item.duration.seconds - 0.05 { self.finish(self.front); return }
                last = -1
                self.front.player.pause()
                self.seek(to: now)
                self.front.player.rate = self.rate
            }
        }
    }

    private func finish(_ deck: Deck) {
        guard deck === front, coming == nil else { return }
        pause()
        ended()
    }

    /// Goes to a moment of the film that is there. Where it is to stop is for whoever has it play: a second look for the same moment comes
    /// later than that.
    func seek(to seconds: Double) {
        let seconds = max(0, seconds)
        guard coming == nil else { coming?.seconds = seconds; wanted = seconds; return }
        guard front.player.currentItem != nil else { return }
        guard !isSeeking else { wanted = seconds; return }
        isSeeking = true
        let mine = number
        front.player.seek(to: Self.time(seconds), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Self.onMain {
                guard let self, self.number == mine else { return }
                self.isSeeking = false
                if let next = self.wanted { self.wanted = nil; self.seek(to: next) }
            }
        }
    }

    /// Plays from where it is: 1 as it was recorded, 2 twice as fast, -1 backwards.
    func play(_ rate: Float = 1, until stop: Double? = nil) {
        (self.rate, self.stop) = (rate, stop)
        if coming != nil { coming?.rate = rate; return }
        front.player.rate = rate
    }

    /// Goes on at another pace, or the other way. Where it is to stop stays the same.
    func turn(to rate: Float) { play(rate, until: stop) }

    func pause() {
        rate = 0
        coming?.rate = 0
        front.player.pause()
        waits(coming != nil)
    }

    /// Lets go of every file, so that a drive can be ejected.
    func clear() {
        number += 1
        (rate, coming, wanted, isSeeking, stop) = (0, nil, nil, false, nil)
        for deck in decks { deck.clear() }
    }

    /// A moment, counted in steps that hit every frame of every speed there is. Next to one, at 23.976 as often as not, the picture would be
    /// that of the frame before, and at a cut that is another clip.
    static func time(_ seconds: Double) -> CMTime { CMTime(value: Int64((max(0, seconds) * 240000).rounded()), timescale: 240000) }

    /// macOS tells of its films on any thread.
    nonisolated private static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async { MainActor.assumeIsolated(work) } }
    }
}
