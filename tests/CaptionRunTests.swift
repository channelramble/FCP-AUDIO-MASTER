import AppKit

/// Checks for a whole caption (`CaptionWorkflow` in Workflow.swift) against a stand-in for Final Cut Pro: what it copies, where its
/// titles land, what it leaves selected and on the clipboard, and what happens when the editor goes on working meanwhile. What the
/// stand-in does was seen in Final Cut 13.0.1 and is written down in AGENTS.md. Nothing touches the Mac's own clipboard, and nothing
/// is heard: the words are given. tests/run.zsh puts it together.
enum Board { static let general = NSPasteboard(name: NSPasteboard.Name("fcp-toolkit-captions-\(ProcessInfo.processInfo.processIdentifier)")) }

enum Kind { case picture, sound, title }

/// Something in the timeline. Places are in the project's frames, and a sound may lie between two of them.
final class Thing {
    var label: String, start: Double, length: Double, kind: Kind, data: Data
    weak var parent: Thing?
    /// Whether Final Cut lets another app select it, and whether it is wide enough to have a timecode.
    var isDrawn = true, hasTimecode = true
    /// How long Final Cut takes to put a copy of it on the clipboard.
    var copyTakes = 0.05
    init(_ label: String, _ start: Double, _ length: Double, _ kind: Kind, _ data: Data = Data(), on parent: Thing? = nil) {
        (self.label, self.start, self.length, self.kind, self.data, self.parent) = (label, start, length, kind, data, parent)
    }
}

/// The timeline. As in Final Cut, another app tells items apart by their place in the list alone.
final class World {
    nonisolated(unsafe) static var now = World()
    var rate = 24, main = [Thing](), hung = [Thing]()
    var selection = [Thing](), playhead = 0, skimming = false, project = "Check"
    /// Where the timeline is scrolled to. What was drawn at `drawnAt` is not at another place.
    var scroll = 0.3, drawnAt: Double?
    /// After a paste nothing that hangs on a clip has a timecode for so long.
    var settles = 0.0, pasted = Date.distantPast
    /// Where a paste goes instead of the playhead, as when Final Cut follows the pointer.
    var strays: Int?
    var afterRange: (() -> Void)?, afterPaste: (() -> Void)?, afterSelect: (() -> Void)?
    var timelineFocused = true, deleteEnabled = true
    var undoTitle = "Undo Paste"
    var deleted = [Thing](), copied = [String]()
    /// On one clip the titles come before the sounds.
    var order: [Thing] {
        main.flatMap { clip in [clip] + hung.filter { $0.parent === clip }.sorted { ($0.kind == .title ? 0 : 1, $0.start) < ($1.kind == .title ? 0 : 1, $1.start) } }
    }
    var titles: [Thing] { hung.filter { $0.kind == .title }.sorted { $0.start < $1.start } }
    func code(_ frame: Double) -> String {
        let all = Int((frame + 0.001).rounded(.down)) + 3600 * rate, second = all / rate
        return String(format: "%02d:%02d:%02d:%02d", second / 3600, second / 60 % 60, second % 60, all % rate)
    }
    func isBlank(_ thing: Thing) -> Bool {
        !thing.hasTimecode || drawnAt.map { abs($0 - scroll) > 0.01 } == true || (thing.parent != nil && Date().timeIntervalSince(pasted) < settles)
    }
}

final class AXUIElement {
    enum What { case area, item(Int), edge(Int, Bool), menu([String]), bar }
    let what: What
    init(_ what: What) { self.what = what }
    private var world: World { World.now }
    var thing: Thing? { if case .item(let slot) = what, slot < world.order.count { return world.order[slot] }; return nil }
    var role: String { switch what { case .area: return "AXLayoutArea"; case .item: return "AXLayoutItem"; case .edge: return "AXHandle"; default: return "" } }
    func string(_ name: String) -> String {
        switch (what, name) {
        case (.item, "AXDescription"): return thing?.label ?? ""
        case (.edge(_, let leading), "AXDescription"): return leading ? "Leading Edge" : "Trailing Edge"
        case (.edge(let slot, let leading), "AXValue"):
            guard slot < world.order.count, !world.isBlank(world.order[slot]) else { return "" }
            return world.code(world.order[slot].start + (leading ? 0 : world.order[slot].length))
        default: return ""
        }
    }
    var children: [AXUIElement] {
        switch what {
        case .area: return world.order.indices.map { AXUIElement(.item($0)) }
        case .item(let slot): return [AXUIElement(.edge(slot, true)), AXUIElement(.edge(slot, false))]
        default: return []
        }
    }
    func attribute(_ name: String) -> CFTypeRef? {
        if case .menu(let path) = what, name == "AXEnabled" { return (path.last != "Delete" || world.deleteEnabled) as CFBoolean }
        if case .area = what, name == "AXFocused" { return world.timelineFocused as CFBoolean }
        if case .bar = what { return world.scroll as CFNumber }
        return nil
    }
    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        if case .bar = what, let value = value as? NSNumber { world.scroll = value.doubleValue }
        return true
    }
    func press() -> Bool { if case .menu(let path) = what { FinalCut.run(path) }; return true }
}

struct FinalCut {
    let process = NSRunningApplication.current, area = AXUIElement(.area), projectName: String
    init() throws { projectName = World.now.project }

    var undoTitle: String { World.now.undoTitle }
    var blockingWindow: String? { nil }
    var bar: AXUIElement? { AXUIElement(.bar) }
    var selected: [AXUIElement] {
        let world = World.now
        return world.order.enumerated().filter { row in world.selection.contains { $0 === row.element } }.map { AXUIElement(.item($0.offset)) }
    }
    /// Final Cut says true for something past the edge of the view as well, and selects nothing.
    func select(_ elements: [AXUIElement]) -> Bool {
        World.now.selection = elements.compactMap(\.thing).filter(\.isDrawn)
        if World.now.pasted != .distantPast { World.now.afterSelect?() }
        return true
    }
    func captions() -> [TimelineItem] { items { $0.hasPrefix("Title: ") && $0.hasSuffix("SF Outline") }.map(TimelineItem.init) }
    func items(_ wanted: (String) -> Bool) -> [AXUIElement] { area.children.filter { wanted($0.string("AXDescription")) } }
    var playhead: String? { World.now.code(Double(World.now.playhead)) }
    func menuItem(_ path: [String]) -> AXUIElement? { AXUIElement(.menu(path)) }
    func isChecked(_ path: [String]) -> Bool { path == ["View", "Skimming"] && World.now.skimming }

    func choose(_ path: [String]) async throws {
        try Task.checkCancellation()
        guard !["Copy", "Delete", "Range Start"].contains(path.last!) || !World.now.selection.isEmpty else { throw CaptionError("Final Cut would not run “\(path.last!)”. Click in the timeline and try again.") }
        Self.run(path)
    }
    static func run(_ path: [String]) {
        let world = World.now, type = NSPasteboard.PasteboardType(finalCutClipboardType)
        switch path.last! {
        case "Copy":
            guard let thing = world.selection.first else { return }
            world.copied.append(thing.label)
            DispatchQueue.main.asyncAfter(deadline: .now() + thing.copyTakes) {
                Board.general.clearContents()
                Board.general.setData(thing.data, forType: type)
            }
        case "Range Start":
            if let thing = world.selection.first { world.playhead = Int((thing.start + 0.001).rounded(.down)) }
            world.afterRange?()
        case "Skimming": world.skimming.toggle()
        case "Delete":
            world.deleted += world.selection
            world.hung.removeAll { thing in world.selection.contains { $0 === thing } }
            world.selection = []
        case "Paste":
            let place = world.strays ?? world.playhead, under = world.main.last { $0.start <= Double(place) }
            for title in Board.general.data(forType: type).flatMap({ try? titles(in: $0) }) ?? [] {
                // Final Cut has frames of its own only. What lies between two of them goes to the nearest.
                let start = (title.start * Double(world.rate)).rounded(), end = ((title.start + title.length) * Double(world.rate)).rounded()
                world.hung.append(Thing("Title: " + title.name, Double(place) + start, max(1, end - start), .title, title.look, on: under))
            }
            world.selection = []
            world.pasted = Date()
            world.afterPaste?()
        default: break
        }
    }
    static func titles(in data: Data) throws -> [(name: String, start: Double, length: Double, look: Data)] {
        guard let inner = try BinaryPlist.read(data).dict?["ffpasteboardobject"]?.data else { return [] }
        let archive = try KeyedArchive(data: inner)
        guard let root = archive.top["root"]?.uid, let container = archive.members(archive.entries(root)["objects"]).first,
              let gap = archive.members(archive.reference(container, "containedItems")).first else { return [] }
        return archive.members(archive.reference(gap, "anchoredItems")).compactMap { title in
            guard let name = archive.string(title, "displayName"), let range = parseTimeRange(archive.string(title, "clippedRange")), let pair = parseTimeRange(archive.string(title, "anchorPair")),
                  let stack = archive.reference(title, "effectStack"), let effect = archive.reference(stack, "customEffect"), let value = archive.members(archive.reference(effect, "effectValues")).first else { return nil }
            return (name, pair.duration.seconds - 3600, range.duration.seconds, archive.field(value, "data")?.data ?? Data())
        }
    }
}

enum CaptionLog { static func note(_ text: String) {} }
enum Transcriber {
    nonisolated(unsafe) static var words = [SpokenWord]()
    /// What the editor does while the clip is heard.
    nonisolated(unsafe) static var meanwhile: @MainActor () -> Void = {}
    @MainActor static func locale(for language: String, waiting: (Bool) -> Void) async throws {}
    static func clipWords(in media: URL, from start: Double, to end: Double, language: String) async throws -> [SpokenWord] {
        try await Task.sleep(nanoseconds: 50_000_000)
        await meanwhile()
        return words
    }
}
@MainActor enum SpeechModel { static let notice = "", fault = "" }
enum SecondOpinion {
    nonisolated(unsafe) static var available = false
    static func hears(_ language: String) -> Bool { true }
    static func needed(_ words: [SpokenWord]) -> Bool { false }
    static func words(beside: [SpokenWord], media: URL, from: Double, to: Double, language: String, until: Date, alternate: Bool = false) async -> [SpokenWord]? {
        alternate ? [SpokenWord(text: "Hallway.", start: 0.5, end: 1.2)] : nil
    }
}
extension CaptionReviewer {
    @MainActor static var passes = 0
    @MainActor static var alternatives = [CaptionTitle]()
    @MainActor static var fail = false
    @MainActor static var meanwhile: () -> Void = {}
    @MainActor func review(_ titles: [CaptionTitle], alternate: [CaptionTitle], frame: Double, within seconds: Double) async throws -> [Int: String] {
        Self.passes += 1
        Self.alternatives = alternate
        Self.meanwhile()
        if Self.fail { throw CaptionError("No quota.") }
        return [0: "Hello, there!", 1: "This is the second time.", 3: "An invented line"]
    }
}

enum CaptionFonts { static func installed(_ name: String) -> Bool { true } }

@main @MainActor struct CaptionRunTests {
    static var failures = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    static let film30 = RationalTime(1, 30), film24 = RationalTime(1, 24), wide = "{{0, 0}, {1920, 1080}}", upright = "{{0, 0}, {1080, 1920}}"
    static let file = FileManager.default.temporaryDirectory.appendingPathComponent("caption-run-\(ProcessInfo.processInfo.processIdentifier).wav")
    /// A clip of the main storyline comes with the timeline, a sound that hangs on one comes bare, with the format of its film.
    static func picture(_ frame: RationalTime, _ bounds: String) -> Data {
        var made = ClipFixture(frame: frame, bounds: bounds)
        let media = made.media(file.path, seconds: 600, known: true)
        return made.timeline([made.clip("Talk", media: media, from: 0, seconds: 60)], seconds: 60)
    }
    static func sound(_ name: String, film: RationalTime, _ bounds: String) -> Data {
        var made = ClipFixture(frame: film, bounds: bounds)
        let media = made.media(file.path, seconds: 600, known: true)
        return made.bare(made.voiceOver(name, media: media, from: 0, seconds: 10, at: (own: 0, parent: 3600)))
    }

    /// A clip of a minute with a picture, and on it a sound of ten seconds that begins after four. The project has 24 frames a second.
    static func scene(film: RationalTime = film30, filmFrame: String = wide, projectFrame: String = wide, from first: Double = 0.5) -> (world: World, clip: Thing, voice: Thing) {
        let world = World(), clip = Thing("AV-Clip: Talk", 0, 60 * 24, .picture, picture(film24, projectFrame))
        let voice = Thing("Audio-Clip: vo1", 96, 240, .sound, sound("vo1", film: film, filmFrame), on: clip)
        (world.main, world.hung, world.selection, World.now) = ([clip], [voice], [voice], world)
        Transcriber.words = [("Hello", first, 0.8), ("there.", 0.8, 1.27), ("This", 2.03, 2.2), ("is", 2.2, 2.4), ("the", 2.4, 2.5), ("second", 2.5, 3.0), ("line.", 3.0, 3.57)].map { SpokenWord(text: $0.0, start: $0.1, end: $0.2) }
        Transcriber.meanwhile = {}
        Board.general.clearContents()
        Board.general.setString("what the editor had copied", forType: .string)
        return (world, clip, voice)
    }
    @discardableResult static func title(_ text: String, _ start: Double, _ length: Double = 24, on clip: Thing, in world: World) -> Thing {
        let made = Thing("Title: \(text) - SF Outline", start, length, .title, clip.data, on: clip)
        world.hung.append(made)
        return made
    }
    /// The titles that were not there before, each with its place in the project and its length.
    static func new(_ world: World, _ before: [Thing] = []) -> [String] {
        world.titles.filter { title in !before.contains { $0 === title } }.map { "\($0.label.dropFirst(7).replacingOccurrences(of: " - SF Outline", with: "")) \(Int($0.start))+\(Int($0.length))" }
    }
    static func run() async -> String {
        do { return try await CaptionWorkflow().run() } catch { return error is CancellationError ? "stopped" : error.localizedDescription }
    }
    static var board: String { Board.general.string(forType: .string) ?? "something else" }
    static func number(_ name: String, in data: Data) -> Double? {
        let xml = String(decoding: data, as: UTF8.self)
        guard let open = xml.range(of: "<parameter name=\"\(name)\""), let start = xml.range(of: " value=\"", range: open.upperBound..<xml.endIndex), let end = xml.range(of: "\"", range: start.upperBound..<xml.endIndex) else { return nil }
        return Double(xml[start.upperBound..<end.lowerBound])
    }

    static func main() async {
        guard NSHomeDirectory().hasPrefix("/tmp") || NSHomeDirectory().hasPrefix("/private/tmp") else { print("Set HOME and CFFIXED_USER_HOME to a folder in /tmp first."); exit(2) }
        // macOS can share a preference domain between concurrent test executables even with
        // separate home folders. Override only this process's review choice, including Off.
        func chooseReview(_ reviewer: CaptionReviewer) {
            UserDefaults.standard.setVolatileDomain(["captionReviewer": reviewer.rawValue], forName: UserDefaults.argumentDomain)
        }
        chooseReview(.off)
        try! Data([0, 1, 2]).write(to: file)
        // The words of the scene, on the sound that begins at frame 96, and on the clip.
        let onVoice = ["\"Hello there.\" 108+25", "\"This is the second line.\" 144+44"], onClip = ["\"Hello there.\" 12+25", "\"This is the second line.\" 48+44"]

        for film in [film24, film30] {
            // The film's own frame rate must not be taken for the project's, and the timeline's is learned from the clip beside it.
            let (world, _, voice) = scene(film: film)
            world.skimming = true
            let said = await run()
            expect(said == "Added 2 captions" && new(world) == onVoice, "a sound from a film at \(film.timescale): \(said) \(new(world))")
            expect(world.selection.first === voice && world.playhead == 96 && world.skimming && board == "what the editor had copied" && world.copied == ["Audio-Clip: vo1", "AV-Clip: Talk"], "what it leaves: \(world.selection.map(\.label)) \(world.playhead) \(board) \(world.copied)")
        }
        do {
            let (world, clip, _) = scene()
            world.selection = [clip]
            let said = await run()
            expect(said == "Added 2 captions" && new(world) == onClip && world.copied == ["AV-Clip: Talk"], "the clip itself: \(said) \(new(world)) \(world.copied)")
        }

        do {
            expect(CaptionReviewer.saved == .off && CaptionReviewer.passes == 0, "review stays off while disabled")
            defer {
                chooseReview(.off)
                CaptionReviewer.meanwhile = {}
                SecondOpinion.available = false
            }
            chooseReview(.chatGPT)
            SecondOpinion.available = true
            let (world, clip, _) = scene()
            world.selection = [clip]
            var workflow = CaptionWorkflow(), waits = [CaptionLimit]()
            workflow.limited = { waits.append($0) }
            let said = try? await workflow.run()
            expect(said?.contains(CaptionReviewer.chatGPT.title) == true && new(world) == ["\"Hello, there!\" 12+25", "\"This is the second time.\" 48+44"], "only the wording changes: \(String(describing: said)) \(new(world))")
            expect(CaptionReviewer.alternatives.map(\.text) == ["\"Hallway.\""], "the other recognizer's words, too")
            expect(waits.contains { $0.patience > 180 && $0.ends != nil }, "a second press waits for the review")
            expect(board == "what the editor had copied", "clipboard restored")
            world.selection = [clip]
            let again = await run()
            expect(again.contains("already has captions") && world.titles.count == 2, "a duplicate after review is stopped: \(again)")
            let (fallback, _, _) = scene()
            CaptionReviewer.fail = true
            let failed = await run()
            CaptionReviewer.fail = false
            expect(failed.contains("local captions used") && new(fallback) == onVoice, "a failed review leaves local words: \(failed)")
            let (trimmed, item, _) = scene(film: film24)
            trimmed.selection = [item]
            CaptionReviewer.meanwhile = { item.length = 60 }
            let after = await run()
            expect(new(trimmed) == ["\"Hello, there!\" 12+25", "\"This is the\" 48+12"], "a review cannot put words back after a trim: \(after) \(new(trimmed))")
            let (changed, _, _) = scene()
            CaptionReviewer.meanwhile = { changed.project = "Other" }
            let moved = await run()
            expect(moved.contains("timeline changed") && new(changed).isEmpty, "a review cannot paste into another project")
            // A review can take minutes. Someone can put a title in or switch off the provider in the meantime.
            for line in ["\"Hello there.\"", "\"Hello, there!\""] {
                let (other, picture, _) = scene()
                other.selection = [picture]
                CaptionReviewer.meanwhile = { title(line, 12, on: picture, in: other) }
                let refused = await run()
                expect(refused.contains("already has captions") && other.titles.count == 1 && other.deleted.isEmpty && other.pasted == .distantPast, "new captions during a review are protected: \(refused)")
            }
            CaptionReviewer.meanwhile = {}
            for change in [CaptionReviewer.off, .claude] {
                chooseReview(.chatGPT)
                let (local, _, _) = scene()
                let sent = CaptionReviewer.passes
                Transcriber.meanwhile = { chooseReview(change) }
                let result = await run()
                expect(CaptionReviewer.passes == sent && new(local) == onVoice, "changed consent before sending keeps text here: \(result)")
            }
            chooseReview(.off)
            let (startedLocal, _, _) = scene()
            var pending = CaptionWorkflow()
            pending.limited = { _ in chooseReview(.chatGPT) }
            let previous = CaptionReviewer.passes
            _ = try? await pending.run()
            expect(CaptionReviewer.saved == .chatGPT && CaptionReviewer.passes == previous && new(startedLocal) == onVoice, "opting in after the shortcut leaves this caption local")
            let (privateRun, _, _) = scene()
            CaptionReviewer.meanwhile = {}
            let passes = CaptionReviewer.passes
            workflow.rehearsal = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("rehearsal")
            let rehearsal = try? await workflow.run()
            expect(rehearsal?.contains("Rehearsed") == true && passes == CaptionReviewer.passes && new(privateRun).isEmpty, "a rehearsal never calls the provider")
        }

        // Captions there already. One past the edge of the view cannot be selected, and one a few points wide has no timecode: then the next is
        // asked, or the clip with the picture.
        for (name, hidden, narrow, film) in [("the first is past the edge", 1, 0, film30), ("the first is past the edge", 1, 0, film24), ("all are past the edge", 4, 0, film30), ("all are too narrow", 0, 4, film30), ("all are too narrow", 0, 4, film24)] {
            let (world, clip, _) = scene(film: film)
            let old = (0..<4).map { title("“Line \($0).”", Double(400 + $0 * 30), on: clip, in: world) }
            for (index, one) in old.enumerated() { (one.isDrawn, one.hasTimecode) = (index >= hidden, index >= narrow) }
            let said = await run()
            expect(said == "Added 2 captions" && new(world, old) == onVoice && board == "what the editor had copied", "captions beside it, \(name), film at \(film.timescale): \(said) \(new(world, old)) \(board)")
        }
        // The clip under the sound and the first five titles are past the edge. The sixth is asked.
        do {
            let (world, clip, _) = scene()
            clip.isDrawn = false
            let old = (0..<6).map { title("“Line \($0).”", Double(400 + $0 * 30), on: clip, in: world) }
            old.prefix(5).forEach { $0.isDrawn = false }
            let said = await run()
            expect(said == "Added 2 captions" && new(world, old) == onVoice && world.copied == ["Audio-Clip: vo1", old[5].label], "only the sixth title is in view: \(said) \(new(world, old)) \(world.copied)")
        }
        // Without an answer the frame would be the film's, and the letters too large or too small for the project's.
        for narrow in [false, true] {
            var sizes = [Double]()
            for (filmFrame, projectFrame) in [(wide, wide), (upright, wide), (upright, upright), (wide, upright)] {
                let (world, clip, _) = scene(film: film24, filmFrame: filmFrame, projectFrame: projectFrame)
                let old = narrow ? [title("“Line.”", 400, on: clip, in: world)] : []
                old.forEach { $0.hasTimecode = false }
                let said = await run(), made = world.titles.filter { title in !old.contains { $0 === title } }
                expect(said == "Added 2 captions" && made.count == 2, "an upright film or project: \(said)")
                sizes.append(made.first.flatMap { number("Font Size", in: $0.data) } ?? -1)
            }
            expect(sizes[0] == sizes[1] && sizes[2] == sizes[3] && sizes[0] != sizes[2] && sizes[0] > 0, "the letters fit the project, whatever the film was\(narrow ? ", with a narrow caption there" : ""): \(sizes)")
        }
        // Other sounds on the same clip are copied without the timeline too. They are asked last.
        do {
            let (world, clip, voice) = scene()
            for number in 2...6 { world.hung.append(Thing("Audio-Clip: vo\(number)", Double(number * 300), 48, .sound, voice.data, on: clip)) }
            clip.hasTimecode = false
            let second = Thing("AV-Clip: More", 1440, 240, .picture, clip.data)
            world.main.append(second)
            let said = await run()
            expect(said == "Added 2 captions" && new(world) == onVoice && world.copied == ["Audio-Clip: vo1", "AV-Clip: More"], "five more sounds beside it: \(said) \(world.copied)")
        }
        // In a talk without a picture the main storyline is a sound itself, and its copy brings the timeline along. All of it may be cut
        // from one recording.
        for name in ["Interview", "vo1"] {
            let (world, clip, voice) = scene()
            clip.label = "Audio-Clip: " + name
            let said = await run()
            expect(said == "Added 2 captions" && new(world) == onVoice && world.selection.first === voice, "a sound that hangs on “\(name)”: \(said) \(new(world))")
        }
        // A large clip takes Final Cut a while to copy. Its copy must not come when the clipboard has been given back.
        do {
            let (world, clip, _) = scene()
            clip.copyTakes = 3.4
            let said = await run()
            try? await Task.sleep(nanoseconds: 500_000_000)
            expect(said == "Added 2 captions" && new(world) == onVoice && board == "what the editor had copied", "a clip beside it that takes 3.4 s to copy: \(said) \(new(world)) \(board)")
        }

        // An older caption with the same words, further on. After a paste nothing that hangs on the clip has a timecode for a moment.
        for (onClipItself, settles) in [(false, 0.35), (true, 0.35), (true, 0), (true, 0.9)] {
            let (world, clip, _) = scene(film: film24)
            if onClipItself { world.selection = [clip] }
            let old = [title("\"Hello there.\"", 1200, on: clip, in: world), title("\"Something else.\"", 1240, on: clip, in: world)]
            world.settles = settles
            let said = await run()
            expect(said == "Added 2 captions" && new(world, old) == (onClipItself ? onClip : onVoice) && world.deleted.isEmpty, "an older caption with the same words, \(settles) s without timecodes: \(said) \(new(world, old)) deleted \(world.deleted.map(\.label))")
        }
        // When it stays like that, nobody knows which are the new ones. Then none is deleted.
        do {
            let (world, clip, _) = scene(film: film24)
            title("\"Hello there.\"", 1200, on: clip, in: world)
            world.settles = 30
            let said = await run()
            expect(said == "Could not verify the captions for “vo1”. Check their placement in the timeline. Nothing was removed." && world.deleted.isEmpty && world.titles.count == 3, "no timecodes for good: \(said) deleted \(world.deleted.map(\.label))")
        }
        // A paste that goes elsewhere is taken back, and only that.
        do {
            let (world, clip, _) = scene()
            let old = title("\"Hello there.\"", 1200, on: clip, in: world)
            world.strays = 600
            let said = await run()
            expect(said == "Final Cut misplaced the captions for “vo1”, so they were removed. Try again." && world.deleted.map(\.start) == [612, 648] && world.titles.count == 1 && world.titles.first === old, "pasted elsewhere: \(said) deleted \(world.deleted.map { "\($0.label) \($0.start)" })")
        }

        // A switch during Go to Range Start, even to an identically laid out project.
        do {
            let (world, _, _) = scene()
            world.afterRange = { [unowned world] in world.project = "Elsewhere" }
            let said = await run()
            expect(said.contains("timeline changed") && world.pasted == .distantPast && world.titles.isEmpty, "changed at the last moment: \(said)")
        }
        // A successful paste must not take the selection back from an editor who moved on.
        do {
            let (world, clip, _) = scene()
            world.afterPaste = { [unowned world] in world.selection = [clip]; world.playhead = 720 }
            let said = await run()
            expect(said == "Added 2 captions" && world.selection.first === clip && world.playhead == 720, "selection after the paste: \(said)")
        }
        // A click can change the selection while Final Cut is drawing the pasted titles. The
        // same number of titles, even the same words at other times, is never enough to delete.
        for same in [false, true] {
            let (world, clip, _) = scene()
            let older = [title(same ? "\"Hello there.\"" : "Old", 1000, 25, on: clip, in: world),
                         title(same ? "\"This is the second line.\"" : "Older", 1036, 44, on: clip, in: world)]
            world.strays = 600
            world.afterSelect = { [unowned world] in
                if world.selection.count == 2 { world.selection = older }
            }
            let said = await run()
            expect(world.deleted.isEmpty && world.titles.count == 4 && !said.contains("were removed"), "the editor selected a different pair: \(said)")
            expect(world.selection.first === older.first, "leave the editor's selection alone")
        }
        // A title with identical words, timing and length is indistinguishable from an old one at that spot.
        do {
            let (world, clip, _) = scene()
            title("\"Hello there.\"", 612, 25, on: clip, in: world)
            world.strays = 600
            let said = await run()
            expect(world.deleted.isEmpty && world.titles.count == 3 && !said.contains("were removed"), "old and new are indistinguishable: \(said)")
        }
        // A partial match, a different duration, a change to the inspector or a project switch.
        for action in ["renamed", "trimmed", "styled", "switched", "inspector", "dimmed"] {
            let (world, _, _) = scene()
            world.strays = 600
            world.afterPaste = { [unowned world] in
                switch action {
                case "renamed": world.titles[1].label = "Title: By hand - SF Outline"
                case "trimmed": world.titles[1].length -= 3
                case "styled": world.undoTitle = "Undo Change Text"
                case "inspector": world.timelineFocused = false
                case "dimmed": world.deleteEnabled = false
                default: world.project = "Another timeline"
                }
            }
            let said = await run()
            expect(world.deleted.isEmpty && world.titles.count == 2 && !said.contains("were removed"), "changed after paste (\(action)): \(said)")
        }
        // A line break in a title is still the same spoken line.
        do {
            let (world, clip, _) = scene()
            title("\"Hello\nthere.\"", 108, 25, on: clip, in: world)
            let said = await run()
            expect(said.contains("already has captions") && world.titles.count == 1 && world.pasted == .distantPast, "a wrapped title is already there: \(said)")
        }
        do {
            let (world, _, _) = scene()
            world.afterPaste = { [unowned world] in
                world.titles[0].label = "Title: \"Hello\nthere.\" - SF Outline"
                world.titles[1].label = "Title: \"This is the\r\nsecond line.\" - SF Outline"
            }
            let said = await run()
            expect(said == "Added 2 captions" && world.deleted.isEmpty, "wrapped labels after the paste: \(said)")
        }

        // The editor goes on working while the clip is heard. First something that has nothing to do with it: a title elsewhere on the
        // same clip, for which Final Cut counts everything there anew, a click on another clip, and the timeline scrolled on.
        for onVoiceItself in [true, false] {
            for (name, change) in [("a title elsewhere", { World.now.hung.append(Thing("Title: Lower third", 1200, 48, .title, on: World.now.main[0])) }), ("a click on another clip", { World.now.selection = World.now.main; World.now.playhead = 700 }),
                                   ("the timeline scrolled on", { World.now.scroll = 0.8 })] as [(String, @MainActor () -> Void)] {
                let (world, clip, voice) = scene(film: film24)
                if !onVoiceItself { world.selection = [clip] }
                world.drawnAt = world.scroll
                Transcriber.meanwhile = change
                let said = await run(), made = new(world).filter { !$0.hasPrefix("Lower") }
                expect(said == "Added 2 captions" && made == (onVoiceItself ? onVoice : onClip) && world.selection.first === (onVoiceItself ? voice : clip), "\(name) meanwhile: \(said) \(made) \(world.selection.map(\.label))")
            }
            // Trimmed, it gets captions for what is still there.
            for (frames, left) in [(60.0, ["\"Hello there.\" 12+25", "\"This is the\" 48+12"]), (40, ["\"Hello there.\" 12+28"]), (300, onClip)] {
                let (world, clip, voice) = scene(film: film24), item = onVoiceItself ? voice : clip
                world.selection = [item]
                Transcriber.meanwhile = { item.length = frames }
                let said = await run(), wanted = left.map { text -> String in
                    let parts = text.components(separatedBy: "\" "), place = parts[1].split(separator: "+").map { Int($0)! }
                    return "\(parts[0])\" \(place[0] + Int(item.start))+\(place[1])"
                }
                expect(said == (left.count == 1 ? "Added \"Hello there.\"" : "Added 2 captions") && new(world) == wanted, "\(item.label) trimmed to \(frames) frames meanwhile: \(said) \(new(world))")
            }
            // Gone, moved, or another project: nothing is pasted anywhere.
            for (name, change) in [("moved", { World.now.order.forEach { $0.start += 5 } }), ("deleted", { World.now.main = []; World.now.hung = [] }), ("trimmed to nothing that was said", { World.now.order.forEach { $0.length = 6 } }),
                                   ("another project", { World.now.project = "Other" })] as [(String, @MainActor () -> Void)] {
                let (world, clip, _) = scene(film: film24)
                if !onVoiceItself { world.selection = [clip] }
                Transcriber.meanwhile = change
                let said = await run()
                expect(said == "The timeline changed while transcribing. Select the clip and press ⇧⌘J again." && world.titles.isEmpty && board == "what the editor had copied", "\(name) meanwhile: \(said) \(new(world)) \(board)")
            }
        }

        try? FileManager.default.removeItem(at: file)
        Board.general.releaseGlobally()
        print(failures == 0 ? "All checks of whole captions passed." : "\(failures) checks of whole captions failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
