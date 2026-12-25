import AppKit

/// Stands in for Final Cut Pro, so that whole runs of the balance, the echo command and Undo can be checked without it.
///
/// It takes the place of three of the helper's files: FinalCut.swift, MixDriver.swift and Clipboard.swift. Everything
/// else in a run is the helper's own code. The timeline is a list of clips kept here. It is handed over the way Final Cut
/// does it, as clipboard data that the real reader reads, and a clip is picked out the way the real driver does it: by its
/// name and the place where it is drawn, never by its identifier. No window, no clipboard and no permission is needed.
enum StandIn {
    nonisolated(unsafe) static var project = "Stand-in"
    nonisolated(unsafe) static var clips = [MixClip]()
    /// Clips that cannot be selected.
    nonisolated(unsafe) static var unreachable = Set<String>()
    /// Changes made in the current run, and the one at which the editor stops it. A `late` stop comes with that change
    /// already made, or for volume, which goes a decibel at a time, half made.
    nonisolated(unsafe) static var changes = 0
    nonisolated(unsafe) static var stop: (at: Int, late: Bool)?
    /// How many decibels a late stop lets through. Nil for half of them.
    nonisolated(unsafe) static var part: Int?
    /// The sweep steps all clips with the same change together, as the real one does with those it sees at one time. Each such
    /// group is one change then, and stopped on the way all of them are in hand. Without it they go one by one.
    nonisolated(unsafe) static var grouped = false
    /// The editor stops the run while the view is lined up with the clips for this time, the first being 1.
    nonisolated(unsafe) static var stopLiningUp: Int?
    /// What the editor does during a run: right after the timeline was read the given number of times, or just before
    /// the first reading that follows the given number of changes.
    nonisolated(unsafe) static var afterReading: (count: Int, edit: () -> Void)?
    nonisolated(unsafe) static var afterChanges: (count: Int, edit: () -> Void)?
    /// What the editor does between two changes, after the given number of them. The driver goes by the reading before that.
    nonisolated(unsafe) static var betweenChanges: (count: Int, edit: () -> Void)?
    /// The run is stopped while it takes this reading, the first being 1.
    nonisolated(unsafe) static var stopReading: Int?
    /// The editor clicks a clip between Select All and Copy of the given reading, which then holds that clip alone. With no
    /// clip of that name the copy is no timeline at all.
    nonisolated(unsafe) static var clicked: (reading: Int, id: String)?
    /// Something that happens as soon as a menu command has been chosen.
    nonisolated(unsafe) static var afterMenu: (() -> Void)?
    /// How many menu commands it refuses from now on, as while it is only just getting the keyboard back, and the window that is in the way.
    nonisolated(unsafe) static var refuses = 0
    nonisolated(unsafe) static var blocking: String?
    /// How many times from now on it seems to have no window, as while macOS slides back to it.
    nonisolated(unsafe) static var hides = 0
    nonisolated(unsafe) static var readings = 0
    nonisolated(unsafe) static var log = [String]()
    /// The clips that are selected in the timeline, and the clipboard a copy of them lands on. Nil when none is.
    nonisolated(unsafe) static var selection: (ids: Set<String>, board: NSPasteboard)?
    /// What the display below the viewer shows.
    nonisolated(unsafe) static var playhead: String?

    static let rate = 30

    /// Puts the clips of the main storyline end to end, as Final Cut does after every edit.
    static func layOut() {
        var frame = 0
        for index in clips.indices where clips[index].row == .main {
            clips[index].start = frame
            frame += clips[index].frames
        }
    }

    static func index(_ id: String) -> Int? { clips.firstIndex { $0.id == id } }
    static subscript(_ id: String) -> MixClip? { clips.first { $0.id == id } }

    static func edit(_ id: String, _ change: (inout MixClip) -> Void) {
        guard let index = index(id) else { return }
        keepingPace(&clips[index], change)
        layOut()
    }

    /// Changes a clip. When it plays at another speed it goes on at that: its own clock is the recording's, stretched.
    static func keepingPace(_ clip: inout MixClip, _ change: (inout MixClip) -> Void) {
        let before = clip.played, pace = before.map { ($0.upperBound - $0.lowerBound) * Double(rate) / Double(clip.frames) }
        change(&clip)
        if let pace, clip.played == before { clip.played = clip.sourceStart * pace ... (clip.sourceStart + Double(clip.frames) / Double(rate)) * pace }
    }

    /// Gives a clip another speed: at a `clock` of 2 it takes twice as long. `hidden` leaves out the map that says what it
    /// plays then.
    static func speed(_ id: String, clock: Double, hidden: Bool = false) {
        edit(id) { clip in
            let from = clip.sourceStart
            (clip.retimed, clip.sourceStart, clip.curveOrigin, clip.frames) = (true, from * clock, clip.curveOrigin * clock, Int(Double(clip.frames) * clock))
            clip.played = hidden ? nil : from ... from + Double(clip.frames) / Double(rate) / clock
        }
    }

    /// Blades a clip. Both pieces keep everything the clip had, every volume keyframe included. One keeps the clip's
    /// identifier: the first, or with `keepSecond` the second.
    static func cut(_ id: String, at frames: Int, new: String, keepSecond: Bool = false) {
        guard let index = index(id), frames > 0, frames < clips[index].frames else { return }
        var first = clips[index], second = clips[index]
        let seconds = Double(frames) / Double(rate)
        keepingPace(&first) { $0.frames = frames }
        keepingPace(&second) { $0.start += frames; $0.frames -= frames; $0.sourceStart += seconds; $0.curveOrigin += seconds }
        if keepSecond { first.id = new } else { second.id = new }
        clips[index] = first
        clips.insert(second, at: index + 1)
        layOut()
    }

    /// Deletes a clip. What follows closes the gap.
    static func delete(_ id: String) {
        clips.removeAll { $0.id == id }
        layOut()
    }

    // MARK: The clipboard

    /// The timeline as Final Cut puts it on the clipboard.
    static func copied() -> Data {
        var copy = ClipFixture(frame: RationalTime(1, Int64(rate)))
        var sources = [String: Plist]()
        func item(_ clip: MixClip, hung: [Plist] = [], anchor: Int? = nil, on parent: MixClip? = nil) -> Plist {
            let key = clip.mediaKey ?? ""
            let source = sources[key] ?? copy.media(clip.media?.relativePath ?? "", size: clip.media?.fileSize ?? 0, called: clip.media?.identifier)
            sources[key] = source
            func data(_ xml: String) -> Plist { copy.add(.data(Data(xml.utf8))) }
            func effect(_ name: String, _ on: Bool, _ values: [(String, Double)]) -> Plist {
                let inner = values.enumerated().map { "<parameter name=\"\($1.0)\" id=\"\($0 + 2)\"><curve type=\"1\" default=\"0\" value=\"\($1.1)\"/></parameter>" }.joined()
                return copy.object("FFEffect", ["displayName": .string(name), "channelData": data("<parameter name=\"\(name)\" id=\"1\"><flags>\(on ? 0 : 0x8000)</flags>\(inner)</parameter>")])
            }
            var extra: [String: Plist] = ["persistentID": .string(clip.id)]
            if !clip.enabled { extra["playEnable"] = .bool(false) }
            // Volume, with its keyframes, and a Gain effect.
            let line = clip.keyframed ? clip.curve ?? VolumeCurve(level: clip.volume) : VolumeCurve(level: clip.volume)
            var stack = ["audioChannelsData": copy.table([("audioLevelChannelData", data("<ozml><parameter name=\"Volume\" id=\"1\">\(line.element)</parameter></ozml>"))])]
            if let gain = clip.gain {
                stack["effects"] = copy.list([copy.object("FFEffect", ["displayName": .string("Gain"), "channelData": data("<parameter name=\"Gain [dB]\" id=\"1\"><curve type=\"1\" default=\"0\" value=\"\((gain + 96) * 10)\"/></parameter>")])])
            }
            extra["audioEffects"] = copy.object("FFEffectStack", stack)
            // The enhancements. One that was switched off again stays on the clip with its box unticked.
            var enhancements = [Plist]()
            if clip.loudness || clip.loudnessAmount != nil {
                let even = clip.loudnessUniformity ?? 0
                enhancements.append(effect("Compressor", clip.loudness, [("Threshold [dB]", 100 - (clip.loudnessAmount ?? 0)), ("Ratio", even <= 50 ? even / 50 * 68.5 : 68.5 + (even - 50) / 50 * 16.5)]))
            }
            if clip.voiceIsolation || clip.isolationAmount != nil {
                enhancements.append(effect("AUSoundIsolation", clip.voiceIsolation, [("Wet/Dry Mix", MixTimeline.isolationMix(amount: clip.isolationAmount ?? 0))]))
            }
            if clip.retimed {
                // The map says which moment of the recording goes by at which time of the clip's own clock.
                let points = clip.played.map { [(clip.sourceStart, $0.lowerBound), (clip.sourceStart + Double(clip.frames) / Double(rate), $0.upperBound)] } ?? []
                let map = points.map { "<keypoint interpolation=\"18\" flags=\"128\"><time>\(Int64(($0.0 * 6000).rounded())) 6000 1 0</time><value>\($0.1)</value></keypoint>" }.joined()
                enhancements.append(copy.object("FFEffect", ["displayName": .string("Retiming"), "channelData": data("<parameter name=\"Retiming\" id=\"1\"><flags>0</flags><parameter name=\"Time Map\" id=\"2\"><curve type=\"1\" default=\"0\" value=\"0\">\(map)</curve></parameter></parameter>")]))
            }
            if !enhancements.isEmpty { extra["effectStack"] = copy.object("FFEffectStack", ["intrinsicEffects": copy.list(enhancements)]) }
            if let anchor, let parent {
                func time(_ seconds: Double) -> String { "(\(Int64((seconds * 6000).rounded()))/6000)" }
                extra["anchorPair"] = .string("{\(time(clip.sourceStart)),\(time(parent.sourceStart + Double(anchor) / Double(rate)))}")
            }
            return copy.clip(clip.name, media: source, from: clip.sourceStart, seconds: Double(clip.frames) / Double(rate), video: !clip.audioOnly, hung: hung, extra: extra)
        }
        let main = clips.filter { $0.row == .main }
        // Everything connected hangs on the first clip, wherever it stands.
        let hung = main.first.map { first in clips.filter { $0.row != .main }.map { item($0, anchor: $0.start, on: first) } } ?? []
        let items = main.enumerated().map { item($1, hung: $0 == 0 ? hung : []) }
        return copy.timeline(items, seconds: Double(main.reduce(0) { $0 + $1.frames }) / Double(rate))
    }

    /// Copies what is selected. A copy starts at the first clip in it.
    static func copy(_ selection: (ids: Set<String>, board: NSPasteboard)) {
        let all = clips
        clips = all.filter { selection.ids.contains($0.id) }
        layOut()
        selection.board.clearContents()
        selection.board.setData(copied(), forType: NSPasteboard.PasteboardType(finalCutClipboardType))
        clips = all
    }

    /// Hands the timeline over, with what the editor does around that moment.
    static func read() throws -> Data {
        if let planned = afterChanges, changes >= planned.count { afterChanges = nil; planned.edit() }
        readings += 1
        if stopReading == readings { stopReading = nil; throw CancellationError() }
        var data = copied()
        if let click = clicked, click.reading == readings {
            clicked = nil
            let all = clips
            clips = all.filter { $0.id == click.id }
            layOut()
            data = clips.isEmpty ? Data(repeating: 7, count: 2000) : copied()
            clips = all
        }
        if let planned = afterReading, readings >= planned.count { afterReading = nil; planned.edit() }
        return data
    }

    /// Forgets what was planned for the last run.
    static func begin() {
        changes = 0
        readings = 0
        log = []
    }
}

struct FinalCut {
    struct Process { let processIdentifier = getpid() }
    struct Element {
        func element(_ name: String) -> Element? { nil }
        func set(_ name: String, _ value: CFTypeRef) -> Bool { true }
    }
    let process = Process(), application = Element(), area = Element()
    let projectName = StandIn.project
    var selected: [AXUIElement] { StandIn.selection == nil ? [] : [AXUIElementCreateSystemWide()] }
    var playhead: String? { StandIn.playhead }
    static let elsewhere = "Final Cut's window is on another desktop. Bring it onto this one and try again."
    init() throws {
        guard StandIn.hides > 0 else { return }
        StandIn.hides -= 1
        throw CaptionError(Self.elsewhere)
    }
    func choose(_ path: [String]) async throws {
        StandIn.log.append("menu " + path.joined(separator: " > "))
        if StandIn.refuses > 0 { StandIn.refuses -= 1; throw CaptionError("Final Cut would not run “\(path.last ?? "")”. Click in the timeline and try again.") }
        if path == ["Edit", "Copy"], let selection = StandIn.selection { StandIn.copy(selection) }
        if let planned = StandIn.afterMenu { StandIn.afterMenu = nil; planned() }
    }
}

@MainActor
final class ClipboardLoan {
    static let shared = ClipboardLoan()
    func begin() -> Int { 0 }
    func end(_ loan: Int) {}
}

struct ClipTarget {
    var id: String
    var name: String
    var start: Int
    var frames: Int
    var value: Int
}

@MainActor
final class MixDriver {
    struct LoudnessTarget {
        var clip: ClipTarget
        var on = true
        var amount: Double?
        var uniformity: Double?
        var shows: Double?
    }
    struct IsolationTarget {
        var clip: ClipTarget
        var on = true
        var amount: Double?
        var shows: Double?
    }

    var progress: (String) -> Void = { _ in }
    var known = [ClipTarget]()
    var totalFrames: Int
    let origin: Int? = 0
    let dropFrame = false
    private let project: String

    init(fcp: FinalCut, rate: Int, totalFrames: Int) throws { (project, self.totalFrames) = (fcp.projectName, totalFrames) }

    nonisolated static func frame(of timecode: String, rate: Int) -> Int? {
        let fields = timecode.split(whereSeparator: { ":;".contains($0) }).compactMap { Int($0) }
        return fields.count == 4 ? ((fields[0] * 60 + fields[1]) * 60 + fields[2]) * rate + fields[3] : nil
    }

    static func copyTimeline(_ fcp: FinalCut) async throws -> Data {
        guard fcp.projectName == StandIn.project else { throw CaptionError("The open project changed, so the run stopped. Changes made so far are kept.") }
        return try StandIn.read()
    }
    func checkProject() throws { try Task.checkCancellation(); if project != StandIn.project { throw CaptionError("The open project changed, so the run stopped. Changes made so far are kept.") } }
    func zoom(toPointsPerFrame points: Double) async throws {}
    func calibrate(with targets: [ClipTarget]) async throws {
        guard let left = StandIn.stopLiningUp else { return }
        StandIn.stopLiningUp = left > 1 ? left - 1 : nil
        if left == 1 { throw CancellationError() }
    }
    func peekOrigin(with targets: [ClipTarget]) {}
    func closeInspector() async {}
    func restoreView(selecting selection: [AXUIElement] = []) async {}
    func hasGainEffect() async throws -> Bool { true }

    private(set) var begun = Set<String>()
    var lately = Set<String>()
    private(set) var inHand = Set<String>()

    /// The clip drawn where a target says, as `MixDriver.pairing` finds it: of the clips with that name the one drawn
    /// on that start, of several there the one that ends where it should, or else the only one that ends there and that no
    /// other known clip stands on.
    private func find(_ target: ClipTarget) -> Int? {
        let named = StandIn.clips.indices.filter { StandIn.clips[$0].name == target.name }
        let there = named.filter { StandIn.clips[$0].start == target.start }
        if there.count == 1 { return there[0] }
        let taken = Set(known.filter { $0.name == target.name && $0.id != target.id }.map(\.start))
        let free = there.isEmpty ? named.filter { !taken.contains(StandIn.clips[$0].start) } : there
        let ending = free.filter { abs(StandIn.clips[$0].start + StandIn.clips[$0].frames - target.start - target.frames) <= 1 }
        return ending.count == 1 ? ending[0] : nil
    }

    /// Makes one change to the clip a target points at. False when there is none there, or it cannot be selected.
    private func change(_ target: ClipTarget, _ what: String, half: ((inout MixClip) -> Void)? = nil, _ change: (inout MixClip) -> Void) throws -> Bool {
        if let planned = StandIn.betweenChanges, StandIn.changes >= planned.count { StandIn.betweenChanges = nil; planned.edit() }
        guard let index = find(target), !StandIn.unreachable.contains(StandIn.clips[index].id) else { return false }
        begun.insert(target.id)
        lately.insert(target.id)
        inHand = [target.id]
        if let stop = StandIn.stop, StandIn.changes == stop.at {
            if stop.late { if let half { half(&StandIn.clips[index]) } else { change(&StandIn.clips[index]) } }
            StandIn.log.append("\(StandIn.clips[index].id): \(what), stopped")
            throw CancellationError()
        }
        StandIn.changes += 1
        change(&StandIn.clips[index])
        StandIn.log.append("\(StandIn.clips[index].id): \(what)")
        inHand = []
        return true
    }

    private func step(_ targets: [ClipTarget]) throws -> Set<String> {
        var done = Set<String>()
        for target in targets where target.value != 0 {
            func by(_ steps: Int) -> (inout MixClip) -> Void { { $0.volume = max(-96, min(12, $0.volume + Double(steps))) } }
            let part = StandIn.part.map { min($0, abs(target.value)) * target.value.signum() } ?? target.value / 2
            if try change(target, "volume \(target.value)", half: by(part), by(target.value)) { done.insert(target.id) }
        }
        return done
    }
    func sweepVolume(_ targets: [ClipTarget]) async throws -> Set<String> {
        guard StandIn.grouped else { return try step(targets) }
        var done = Set<String>()
        let groups = Dictionary(grouping: targets.filter { $0.value != 0 }, by: \.value)
        for value in groups.keys.sorted() {
            if let planned = StandIn.betweenChanges, StandIn.changes >= planned.count { StandIn.betweenChanges = nil; planned.edit() }
            var found = [Int: String]()
            for target in groups[value]! { if let index = find(target), !StandIn.unreachable.contains(StandIn.clips[index].id) { found[index] = target.id } }
            guard !found.isEmpty else { continue }
            begun.formUnion(found.values)
            lately.formUnion(found.values)
            inHand = Set(found.values)
            func by(_ steps: Int) { for index in found.keys { StandIn.clips[index].volume = max(-96, min(12, StandIn.clips[index].volume + Double(steps))) } }
            func log(_ what: String) { StandIn.log += found.keys.sorted().map { "\(StandIn.clips[$0].id): \(what)" } }
            if let stop = StandIn.stop, StandIn.changes == stop.at {
                if stop.late { by(StandIn.part.map { min($0, abs(value)) * value.signum() } ?? value / 2) }
                log("volume \(value), stopped")
                throw CancellationError()
            }
            StandIn.changes += 1
            by(value)
            log("volume \(value)")
            inHand = []
            done.formUnion(found.values)
        }
        return done
    }
    func visitVolume(_ targets: [ClipTarget]) async throws -> Set<String> { try step(targets) }

    func setVolume(_ targets: [(ClipTarget, Double)]) async throws -> Set<String> {
        var done = Set<String>()
        // The real one homes in on it with the slider, from the middle on.
        for (target, volume) in targets where try change(target, "volume to \(volume)", half: { $0.volume = 6 }, { $0.volume = volume }) { done.insert(target.id) }
        return done
    }

    func switchLoudness(_ targets: [ClipTarget], on: Bool) async throws -> Set<String> {
        try await setLoudness(targets.map { LoudnessTarget(clip: $0, on: on) })
    }

    func setLoudness(_ targets: [LoudnessTarget]) async throws -> Set<String> {
        var done = Set<String>()
        for target in targets {
            let made = try change(target.clip, target.on ? "Loudness \(target.amount ?? -1)/\(target.uniformity ?? -1)" : "Loudness off") { clip in
                clip.loudness = target.on
                guard target.on else { return }
                clip.loudnessAmount = target.amount ?? clip.loudnessAmount ?? 0
                clip.loudnessUniformity = target.uniformity ?? clip.loudnessUniformity ?? 0
            }
            if made { done.insert(target.clip.id) }
        }
        return done
    }

    func setIsolation(_ targets: [IsolationTarget]) async throws -> Set<String> {
        var done = Set<String>()
        for target in targets {
            // Between the box and the Amount it is on at whatever Amount it had, or starts with.
            func ticked(_ clip: inout MixClip) { (clip.voiceIsolation, clip.isolationAmount) = (target.on, clip.isolationAmount ?? (target.on ? 50 : nil)) }
            let made = try change(target.clip, target.on ? "Voice Isolation \(target.amount ?? -1)" : "Voice Isolation off", half: ticked) { clip in
                clip.voiceIsolation = target.on
                if target.on { clip.isolationAmount = target.amount ?? clip.isolationAmount ?? 0 }
            }
            if made { done.insert(target.clip.id) }
        }
        return done
    }

    func applyVolumes(_ items: [(target: ClipTarget, curve: VolumeCurve)]) async throws -> Set<String> {
        var done = Set<String>()
        for item in items {
            let made = try change(item.target, "volume line of \(item.curve.points.count)") { clip in
                clip.curve = item.curve
                clip.keyframed = !item.curve.isFlat
                clip.volume = item.curve.points.first?.level ?? item.curve.level
            }
            if made { done.insert(item.target.id) }
        }
        return done
    }

    func applyGain(_ targets: [ClipTarget], existing: Set<String>) async throws -> Set<String>? {
        var done = Set<String>()
        for target in targets where try change(target, "Gain \(target.value)", { $0.gain = Double(target.value) }) { done.insert(target.id) }
        return done
    }
}
