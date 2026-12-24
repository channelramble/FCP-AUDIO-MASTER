import AppKit
import AVFoundation
import CoreImage

/// Drives the review window with real footage and writes down how it did: how soon each picture is there and whether it is the right one,
/// how it plays across cuts, faster and backwards, what a change while it plays costs, and whether it lets go of the drive. For test
/// copies only (`build-review-live.zsh`): their sound is off, and they take no focus.
///
///     open -Wngj Live.app --args --live "<folder in …/FCP Audio Master/reviews>" /tmp/live.txt [front] [hurry]
///
/// With `hurry` it only plays faster and faster, five times over, and says how long the film ever stood still.
@MainActor
final class LiveTest {
    private let folder: URL, out: URL, isFront: Bool
    private var window: ReviewWindow!, lines = [String]()
    private let began = ProcessInfo.processInfo.systemUptime
    private init(_ folder: URL, _ out: URL, _ isFront: Bool) { (self.folder, self.out, self.isFront) = (folder, out, isFront) }

    static func runIfAsked() {
        let a = CommandLine.arguments
        guard a.count > 3, a[1] == "--live" else { return }
        let test = LiveTest(URL(fileURLWithPath: a[2], isDirectory: true), URL(fileURLWithPath: a[3]), a.contains("front"))
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in await test.run(); _exit(0) }
        withExtendedLifetime(test) { NSApplication.shared.run() }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private func note(_ text: String) {
        lines.append(String(format: "%7.2f  ", now - began) + text)
        try? lines.joined(separator: "\n").appending("\n").write(to: out, atomically: true, encoding: .utf8)
    }
    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    /// Waits until something is so, and gives how long it took, or nil.
    private func until(_ most: Double, _ isSo: () -> Bool) async -> Double? {
        let from = now
        while now - from < most { if isSo() { return now - from }; await wait(0.004) }
        return nil
    }
    private var memory: Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int(info.phys_footprint / 1_048_576)
    }
    private var screen: ReviewScreen { window.screen }
    private var player: AVPlayer { screen.front.player }
    private func settled() async -> Double? { await until(8) { self.window.due?.isValid != true && self.screen.coming == nil && !self.screen.isSeeking && self.window.shown != nil && self.player.currentItem?.status == .readyToPlay } }

    /// What the picture shows at a moment, small.
    private func shot(_ film: AVAsset, _ composer: AVVideoComposition?, _ seconds: Double) async -> CGImage? {
        let maker = AVAssetImageGenerator(asset: film)
        maker.appliesPreferredTrackTransform = true
        maker.videoComposition = composer
        (maker.requestedTimeToleranceBefore, maker.requestedTimeToleranceAfter) = (.zero, .zero)
        maker.maximumSize = CGSize(width: 480, height: 480)
        return try? await maker.image(at: CMTime(seconds: seconds, preferredTimescale: 60000)).image
    }
    /// How different two pictures are, from 0 to 1.
    private func difference(_ one: CGImage, _ other: CGImage) -> Double {
        func grey(_ image: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 64 * 36)
            out.withUnsafeMutableBytes { let c = CGContext(data: $0.baseAddress, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!; c.interpolationQuality = .medium; c.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36)) }
            return out
        }
        return zip(grey(one), grey(other)).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / 255 / 2304
    }

    private func run() async {
        note("begins, \(memory) MB")
        guard let window = ReviewApp.window(folder) else { note("the picks cannot be opened"); return }
        self.window = window
        note("window made")
        window.window.center()
        if isFront { window.window.orderFrontRegardless() } else { window.window.orderBack(nil) }
        window.window.title = "TEST – this closes by itself"
        let opened = now
        window.open()
        if let first = await until(60, { !window.sources.isEmpty }) { note(String(format: "first clip open after %.2f s", first)) }
        if let settled = await until(20, { self.screen.front.layer.isReadyForDisplay }) { note(String(format: "first picture after %.2f s more", settled)) } else { note("NO FIRST PICTURE") }
        _ = await until(120) { window.isOpen }
        note(String(format: "all %d clips open after %.2f s, %d of them there, %d MB", Set(window.cut.job.files).count, now - opened, Set(window.sources.keys.map { window.cut.job.files[$0] }).count, memory))
        note("rows \(window.review.rows.count), places \(window.review.places.count), pieces \(window.run.pieces.filter(\.isOn).count), kinds of picture \(Set(window.sources.values.map(\.look)).count)")
        if CommandLine.arguments.contains("hurry") { await hurry(); note("done, \(memory) MB"); return }
        await frames()
        await arrows()
        await playing()
        await speeds()
        await changing()
        await places()
        await leaving()
        note("done, \(memory) MB")
    }

    /// Rows here and there: how long until their picture is there, and whether it is the right one.
    private func frames() async {
        let rows = window.items.compactMap { item -> Int? in if case .line(let row) = item, window.review.isOn(row) { return row } else { return nil } }
        guard !rows.isEmpty else { return }
        var times = [Double](), wrong = 0, seen = 0, worst = 0.0
        for number in 0..<min(14, rows.count) {
            let row = rows[number * (rows.count - 1) / max(1, min(14, rows.count) - 1)]
            window.select(.line(row))
            guard let took = await settled() else { note("  row \(row): NO PICTURE in 8 s"); continue }
            times.append(took)
            // The frame at the beginning of the line, from the film and from the file itself.
            guard let at = window.run.begins[row], let film = player.currentItem else { continue }
            let now = player.currentTime().seconds
            if abs(now - at) > 0.03 { note(String(format: "  row %d: stands at %.3f instead of %.3f", row, now, at)) }
            var frame = Int((at * window.review.shoot.fps).rounded(.down)), piece: EditPiece?
            for one in window.run.pieces where one.isOn && one.frames > 0 { if frame < one.frames { piece = one; break }; frame -= one.frames }
            guard let piece, let source = window.sources[piece.recording] else { continue }
            let asset = window.review.shoot.recordings[piece.recording].asset, fps = window.review.shoot.fps
            let inFile = Double(window.review.shoot.origin(of: asset) + piece.first + frame) / fps - asset.start.seconds
            // Half a frame in, so that a rounding does not decide which one it is.
            guard let one = await shot(film.asset, film.videoComposition, at + 0.5 / fps), let other = await shot(source.asset, nil, inFile + 0.5 / fps) else { continue }
            let apart = difference(one, other)
            (seen, worst) = (seen + 1, max(worst, apart))
            if apart > 0.02, window.sources.values.map(\.look).count > 0 { wrong += 1; note(String(format: "  row %d: picture differs by %.3f from %@ at %.2f", row, apart, asset.name, inFile)) }
        }
        times.sort()
        note(String(format: "pictures: %d rows, half of them after %.2f s, the slowest after %.2f s; %d compared with the files, %d different, worst %.4f", times.count, times.isEmpty ? 0 : times[times.count / 2], times.last ?? 0, seen, wrong, worst))
    }

    /// An arrow key that is held down.
    private func arrows() async {
        guard let first = window.items.first(where: { if case .line = $0 { return true } else { return false } }) else { return }
        window.select(first)
        _ = await settled()
        let from = now
        var longest = 0.0
        for _ in 0..<60 { let one = now; window.lineAfter(nil); longest = max(longest, now - one); await wait(0.033) }
        let took = now - from, last = await settled()
        note(String(format: "60 arrow keys in %.2f s, the slowest %.0f ms, the picture of the last one %.2f s later", took, longest * 1000, last ?? -1))
    }

    /// Plays on across cuts, and looks how often it stumbles.
    private func playing() async {
        let on = window.review.rows.indices.filter(window.review.isOn)
        for share in [0.0, 0.3, 0.7] {
            guard let row = on.dropFirst(Int(Double(on.count) * share)).first else { continue }
            if !window.items.contains(.line(row)) { continue }
            window.select(.line(row))
            _ = await settled()
            let at = window.run.begins[row] ?? 0
            window.playOrPause(nil)
            guard let start = await until(6, { self.player.timeControlStatus == .playing && self.screen.seconds > at + 0.05 }) else { note("  from row \(row): DOES NOT PLAY"); window.quiet(); continue }
            var stood = 0.0, last = (time: now, at: player.currentTime().seconds), waits = 0, wasWaiting = false, seen = Set<Int>()
            let from = last
            while now - from.time < 12 {
                await wait(0.02)
                let one = (time: now, at: player.currentTime().seconds)
                if one.at - last.at < (one.time - last.time) * 0.25 { stood += one.time - last.time }
                let isWaiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if isWaiting, !wasWaiting { waits += 1 }
                (last, wasWaiting) = (one, isWaiting)
                if case .line(let row) = window.current { seen.insert(row) }
                if !screen.isPlaying { break }
            }
            let cuts = window.run.pieces.filter(\.isOn).reduce(into: (at: 0, count: 0)) { out, piece in out.at += piece.frames; let s = Double(out.at) / window.review.shoot.fps; if s > from.at, s < last.at { out.count += 1 } }.count
            let should = window.run.row(at: last.at)
            var isRight = false
            if case .line(let row) = window.current { isRight = row == should }
            note(String(format: "played from %.1f s: began after %.2f s, %.2f s of film in %.2f s over %d cuts, stood still %.2f s, waited %d times, %d lines lit up, the last one %@; dropped %d frames", from.at, start, last.at - from.at, last.time - from.time, cuts, stood, waits, seen.count, isRight ? "right" : "WRONG", dropped))
            window.quiet()
        }
    }
    private var dropped: Int { player.currentItem?.accessLog()?.events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) } ?? -1 }

    private func hurry() async {
        let on = window.review.rows.indices.filter(window.review.isOn).filter { window.items.contains(.line($0)) }
        for round in 0..<5 {
            window.quiet()
            window.select(.line(on[on.count * (round + 1) / 7]))
            _ = await settled()
            window.playOrPause(nil)
            _ = await until(5) { self.player.timeControlStatus == .playing }
            var said = [String]()
            for step in 0..<5 {
                if step > 0 { window.faster(nil) }
                let from = (now, player.currentTime().seconds)
                var last = from, still = 0.0
                while now - from.0 < 3 {
                    await wait(0.01)
                    let at = player.currentTime().seconds
                    if at != last.1 { last = (now, at) } else { still = max(still, now - last.0) }
                }
                said.append(String(format: "%.1f×: %.2f×, still %.2f s", player.rate, (last.1 - from.1) / (now - from.0), still))
            }
            note("round \(round + 1): " + said.joined(separator: "; "))
        }
        window.quiet()
    }

    private func speeds() async {
        let on = window.review.rows.indices.filter(window.review.isOn)
        guard let row = on.dropFirst(on.count / 2).first(where: { window.items.contains(.line($0)) }) else { return }
        window.select(.line(row))
        _ = await settled()
        window.playOrPause(nil)
        _ = await until(5) { self.player.timeControlStatus == .playing }
        for wanted in [1.5, 2, 2.5, 3] as [Float] {
            window.faster(nil)
            await wait(0.4)
            let from = (now, player.currentTime().seconds)
            await wait(3)
            note(String(format: "%.1f× wanted: %.2f× played (rate %.1f)", wanted, (player.currentTime().seconds - from.1) / (now - from.0), player.rate))
        }
        for wanted in [-1, -2, -4] as [Float] {
            window.backwards(nil)
            await wait(0.6)
            let from = (now, player.currentTime().seconds)
            await wait(3)
            note(String(format: "%.0f× wanted: %.2f× played (rate %.1f, %@)", wanted, (player.currentTime().seconds - from.1) / (now - from.0), player.rate, player.timeControlStatus == .playing ? "playing" : player.timeControlStatus == .paused ? "PAUSED" : "WAITING"))
        }
        window.quiet()
        window.speed = 1
        window.playing()
    }

    /// Lines that go and come back while it plays.
    private func changing() async {
        let on = window.review.rows.indices.filter(window.review.isOn)
        guard on.count > 12, let row = on.dropFirst(on.count / 3).first(where: { window.items.contains(.line($0)) }) else { return }
        func start() async { window.select(.line(row)); _ = await settled(); window.playOrPause(nil); _ = await until(5) { self.player.timeControlStatus == .playing }; await wait(1) }
        // How long nothing moves after a change.
        func gap(_ name: String, _ work: () -> Void) async {
            let before = player.currentTime().seconds, film = window.shown?.pieces.count ?? 0
            let from = now
            work()
            let blocked = now - from
            var last = (time: now, at: player.currentTime().seconds), stood = 0.0, longest = 0.0
            while now - from < 2.5 {
                await wait(0.01)
                let one = (time: now, at: player.currentTime().seconds)
                if one.at <= last.at { stood += one.time - last.time } else { longest = max(longest, stood); stood = 0 }
                last = one
            }
            longest = max(longest, stood)
            note(String(format: "%@ while it plays: the window was busy for %.0f ms, the film stood still for %.2f s (%@, %.1f → %.1f)", name, blocked * 1000, longest, film == window.shown?.pieces.count ? "same film" : "new film", before, player.currentTime().seconds))
        }
        await start()
        if case .line(let heard) = window.current, let next = on.first(where: { $0 > heard + 2 }) { await gap("a line further on goes") { window.turn([next]) } }
        if case .line(let heard) = window.current, let old = on.last(where: { $0 < heard - 1 }) { await gap("a line that is over goes") { window.turn([old]) } }
        await gap("the line that is heard goes (V)") { window.turnSelected(nil) }
        await gap("it comes back (V)") { window.turnSelected(nil) }
        window.quiet()
        if let several = window.review.rows.indices.first(where: { window.review.rows[$0].usable.count > 1 && window.review.isOn($0) }) {
            window.select(.line(several))
            _ = await settled()
            let from = now
            window.takeAfter(nil)
            let took = await until(6) { self.player.timeControlStatus == .playing && self.screen.coming == nil }
            note(String(format: "another take: heard after %.2f s (%.0f ms for the window)", took ?? -1, (now - from) * 1000 - (took ?? 0) * 1000))
            let stopped = await until(30) { !self.screen.isPlaying }
            note(String(format: "  it stops by itself after %.1f s", stopped ?? -1))
            window.takeBefore(nil)
            await wait(0.5)
            window.quiet()
        }
        while window.review.canUndo { window.undoChange(nil) }
        _ = await settled()
        note("everything taken back: \(window.review.changes) changes left")
    }

    private func places() async {
        guard !window.review.places.isEmpty else { return }
        for _ in 0..<min(4, window.review.places.count) {
            window.nextPlace(nil)
            let took = await until(6) { self.player.timeControlStatus == .playing && self.screen.coming == nil }
            await wait(1)
            note(String(format: "a place worth a look: heard after %.2f s", took ?? -1))
        }
        window.quiet()
    }

    /// Nothing of the footage stays open once the drive is to go.
    private func leaving() async {
        func open() -> Int {
            var count = 0
            for file in 0..<4096 {
                var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                if fcntl(Int32(file), F_GETPATH, &name) == 0 { let path = String(cString: name); if window.cut.job.files.contains(where: { $0.resolvingSymlinksInPath().path == path || $0.path == path }) { count += 1 } }
            }
            return count
        }
        let before = open()
        let volume = window.cut.job.files.first.map { "/" + $0.pathComponents.dropFirst().prefix(2).joined(separator: "/") } ?? "/"
        window.drivesChanged(Notification(name: NSWorkspace.willUnmountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: volume)]))
        await wait(1)
        note("files of the footage open: \(before), after the drive is to go: \(open()) (it says “\(window.veil.stringValue)”)")
        window.drivesChanged(Notification(name: NSWorkspace.didMountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: volume)]))
        let back = await until(60) { self.window.isOpen && self.screen.front.layer.isReadyForDisplay }
        note(String(format: "back again after %.2f s", back ?? -1))
        window.leave(.later)
    }
}
